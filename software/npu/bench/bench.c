#include <stdint.h>
#include "npu.h"

#define UART_BASE 0x10000000ul
#define UART_DATA (UART_BASE + 0x00)
#define UART_STATUS (UART_BASE + 0x05) // 实际 RTL：REG_STATUS = 0x05，bit5 = ~txd_busy
#define UART_TX_READY (1u << 5)

#define CLINT_BASE 0x02000000ul
#define MTIME_LO (CLINT_BASE + 0xBFF8)

// 在线实验平台没有调试器，用一块固定的 BaseRAM 区域做「32 位输入」：
// 平台先往 0x8010_0000 写 8 字节（magic + data），再装入本程序并复位。
// magic == 0x54484950（"THIP"）时 data 解释为一次评测的参数；
// magic 不匹配（例如 SRAM 未初始化 / 旧内容）时跑完整扫描。
#ifndef CFG_MAGIC_ADDR
#define CFG_MAGIC_ADDR 0x80100000ul
#endif
#ifndef CFG_DATA_ADDR
#define CFG_DATA_ADDR 0x80100004ul
#endif
#define CFG_MAGIC 0x54484950ul
#define CFG_FULL 0xFFFFFFFFul

#define MAXN 64

// 输入/输出矩阵都放在 BaseRAM
static int8_t  A[MAXN * MAXN] __attribute__((aligned(4)));
static int8_t  B[MAXN * MAXN] __attribute__((aligned(4)));
static int32_t C[MAXN * MAXN];
static int32_t Cref[MAXN * MAXN];

// 1. 串口与计时功能
static void uart_putc(char c) {
    while ((*(volatile signed char *)(uintptr_t)UART_STATUS & UART_TX_READY) == 0) {}
    *(volatile uint8_t *)(uintptr_t)UART_DATA = (uint8_t)c;
}

static void uart_puts(const char *s) {
  while (*s) uart_putc(*s++);
}

static void uart_put_u32(uint32_t v) {
    char buf[10];
    int n = 0;
    if (v == 0) {
        uart_putc('0');
        return;
    }
    while (v) {
        buf[n++] = (char)('0' + (v % 10));
        v /= 10;
    }
    while (n) {
        uart_putc(buf[--n]);
    }
}

static inline uint32_t mtime_lo(void) {
    return *(volatile uint32_t *)(uintptr_t)MTIME_LO;
}

// 2. 随机输入
static uint32_t rng_state = 0x1234abcd;

static uint32_t xorshift32(void) {
    uint32_t x = rng_state;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    rng_state = x;
    return x;
}

static void matrix_randomize(int8_t *p, int n) {
    for (int i = 0; i < n; i++) {
        p[i] = (int8_t)(xorshift32() >> 24);
    }
}

// 3. 校验
// M <= 16 全量比较; 更大时按行抽样 (每 M/8 行取一行), 控制仿真时间。
static int check_result(int M, int N, int K) {
    if (M <= 16) {
        npu_matmul_sw(A, B, Cref, M, N, K);
        for (int i = 0; i < M * N; i++) {
            if (C[i] != Cref[i]) {
                return 0;
            }
        }
        return 1;
    }

    int step = M / 8;
    if (step < 1) {
        step = 1;
    }
    for (int i = 0; i < M; i += step) {
        for (int j = 0; j < N; j++) {
            int32_t sum = 0;
            for (int k = 0; k < K; k++) {
                sum += (int32_t)A[i * K + k] * (int32_t)B[k * N + j];
            }
            if (C[i * N + j] != sum) {
                return 0;
            }
        }
    }
    return 1;
}

// 4. 评测
typedef npu_counts_t (*matmul_fn)(const int8_t *, const int8_t *, int32_t *, int, int, int);

static void bench_one(const char *ver, matmul_fn fn, int M, int N, int K, int reps) {
    uint32_t total_ticks = 0;
    npu_counts_t cnt = {0, 0};

    for (int i = 0; i < reps; i++) {
        matrix_randomize(A, M * K);
        matrix_randomize(B, K * N);
        uint32_t t0 = mtime_lo();
        cnt = fn(A, B, C, M, N, K);
        uint32_t t1 = mtime_lo();
        uint32_t ticks = t1 - t0;

        uart_puts("REP ");
        uart_puts(ver);
        uart_putc(' ');
        uart_put_u32(M);
        uart_putc(' ');
        uart_put_u32(N);
        uart_putc(' ');
        uart_put_u32(K);
        uart_putc(' ');
        uart_put_u32(i);
        uart_putc(' ');
        uart_put_u32(ticks * 5); // 换算成系统时钟周期
        uart_puts("\r\n");

        if (i >= 2) {
            total_ticks += ticks;
        }
    }

    // 去掉前 2 次, 取其余的平均
    uint32_t avg_cycles = (total_ticks * 5) / (uint32_t)(reps - 2);
    int pass = check_result(M, N, K);

    uart_puts("BENCH ");
    uart_puts(ver);
    uart_putc(' ');
    uart_put_u32(M);
    uart_putc(' ');
    uart_put_u32(N);
    uart_putc(' ');
    uart_put_u32(K);
    uart_putc(' ');
    uart_put_u32(avg_cycles);
    uart_putc(' '); uart_put_u32((uint32_t)cnt.ldtile);
    uart_putc(' '); uart_put_u32((uint32_t)cnt.tmul);
    uart_puts(pass ? " PASS" : " FAIL");
    uart_puts("\r\n");
}

typedef struct {
  int full; // 1 = 完整扫描; 0 = 只跑一组
  int size_idx; // sizes[] 下标: 4/8/16/32/64
  int ver; // 0 = v1; 1 = v2
  int reps; // 连续评测次数（>=3）
  uint32_t raw; // 原始 32 位输入
} bench_cfg_t;

static bench_cfg_t read_cfg(void) {
    bench_cfg_t c = {1, 0, 0, 5, 0};
    
    uint32_t magic = *(volatile uint32_t *)(uintptr_t)CFG_MAGIC_ADDR;
    uint32_t data = *(volatile uint32_t *)(uintptr_t)CFG_DATA_ADDR;

    if (magic != CFG_MAGIC || data == CFG_FULL || data == 0) {
        return c;
    }

    int idx = (int)(data & 0x7u);
    int ver = (int)((data >> 3) & 0x1u);
    int reps = (int)((data >> 4) & 0x7u) + 1;
    if (idx > 4) return c;
    if (ver && idx == 0) idx = 1;  // v2 不支持 4x4，最小 8x8

    c.full = 0;
    c.size_idx = idx;
    c.ver = ver;
    c.reps = reps;
    c.raw = data;

    return c;
}

int main(void) {
    uart_puts("CFG freq=50000000 pe_n=4\r\n");

    const int sizes[] = {4, 8, 16, 32, 64};
    bench_cfg_t c = read_cfg();

    uart_puts("CFG input=");
    uart_put_u32(c.raw);
    if (c.full) {
        uart_puts(" mode=full reps=5\r\n");
    } else {
        uart_puts(" mode=single size=");
        uart_put_u32((uint32_t)sizes[c.size_idx]);
        uart_puts(" ver=v");
        uart_put_u32((uint32_t)(c.ver + 1));
        uart_puts(" reps=");
        uart_put_u32((uint32_t)c.reps);
        uart_puts("\r\n");
    }

    if (c.full) {
        for (int i = 0; i < 5; i++) {
        int n = sizes[i];
        bench_one("v1", npu_matmul_v1, n, n, n, 5);
        }
        for (int i = 1; i < 5; i++) {
        int n = sizes[i];
        bench_one("v2", npu_matmul_v2, n, n, n, 5);
        }
    } else {
        int n = sizes[c.size_idx];
        if (c.ver)
        bench_one("v2", npu_matmul_v2, n, n, n, c.reps);
        else
        bench_one("v1", npu_matmul_v1, n, n, n, c.reps);
    }

    uart_puts("BENCH-DONE\r\n");
    return 0;
}
