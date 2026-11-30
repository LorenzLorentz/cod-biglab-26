#include <stdint.h>
#include "npu.h"

#define UART_BASE 0x10000000ul
#define UART_DATA (UART_BASE + 0x00)
#define UART_STATUS (UART_BASE + 0x05) // 实际 RTL: REG_STATUS = 0x05, bit5 = ~txd_busy
#define UART_TX_READY (1u << 5)

#define CLINT_BASE 0x02000000ul
#define MTIME_LO (CLINT_BASE + 0xBFF8)

// 在线实验平台没有调试器, 用 BaseRAM 的固定区域传参:
// 平台先写 8 字节(magic + data), 再装入本程序并复位.
// magic == "THIP" 时 data 是评测参数; 否则跑完整扫描.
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
static int8_t A[MAXN * MAXN] __attribute__((aligned(4)));
static int8_t B[MAXN * MAXN] __attribute__((aligned(4)));
static int32_t C[MAXN * MAXN];
static int32_t Cref[MAXN * MAXN];

// 串口与计时
static void uart_putc(char c) {
    while ((*(volatile signed char*)(uintptr_t)UART_STATUS & UART_TX_READY) == 0) {
    }
    *(volatile uint8_t*)(uintptr_t)UART_DATA = (uint8_t)c;
}

static void uart_puts(const char* s) {
    while (*s) {
        uart_putc(*s++);
    }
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
    return *(volatile uint32_t*)(uintptr_t)MTIME_LO;
}

#ifdef NPU_PROFILE
extern uint32_t npu_prof[3];
uint32_t npu_profile_now(void) {
    return mtime_lo();
}
#endif

// 随机输入
static uint32_t rng_state = 0x1234abcd;

static uint32_t xorshift32(void) {
    uint32_t x = rng_state;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    rng_state = x;
    return x;
}

static void matrix_randomize(int8_t* p, int n) {
    for (int i = 0; i < n; i++) {
        p[i] = (int8_t)(xorshift32() >> 24);
    }
}

// 校验
// M <= 16 全量比较; 更大时按行抽样(每 M/8 行取一行), 控制仿真时间.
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

// 评测
typedef npu_counts_t (*matmul_fn)(const int8_t*, const int8_t*, int32_t*, int, int, int);

static npu_counts_t mm_v3a(const int8_t* A, const int8_t* B, int32_t* C,
                           int M, int N, int K) {
    return npu_matmul_tiled(A, B, C, M, N, K, 32, 2, 2);
}
static npu_counts_t mm_v3b(const int8_t* A, const int8_t* B, int32_t* C,
                           int M, int N, int K) {
    return npu_matmul_tiled(A, B, C, M, N, K, 16, 4, 4);
}
static npu_counts_t mm_v3c(const int8_t* A, const int8_t* B, int32_t* C,
                           int M, int N, int K) {
    return npu_matmul_tiled(A, B, C, M, N, K, 64, 1, 1);
}
static npu_counts_t mm_v3d(const int8_t* A, const int8_t* B, int32_t* C,
                           int M, int N, int K) {
    return npu_matmul_tiled(A, B, C, M, N, K, 8, 8, 8);
}
static npu_counts_t mm_v3e(const int8_t* A, const int8_t* B, int32_t* C,
                           int M, int N, int K) {
    return npu_matmul_tiled(A, B, C, M, N, K, 20, 3, 3);
}
static npu_counts_t mm_best(const int8_t* A, const int8_t* B, int32_t* C,
                            int M, int N, int K) {
    return npu_matmul_best(A, B, C, M, N, K);
}

static void bench_one(const char* ver, matmul_fn fn, int M, int N, int K, int reps) {
    uint32_t total_ticks = 0;
    npu_counts_t cnt = {0, 0, 0};

    for (int i = 0; i < reps; i++) {
        matrix_randomize(A, M * K);
        matrix_randomize(B, K * N);
        uint32_t t0 = mtime_lo();
#ifdef NPU_PROFILE
        npu_prof[0] = npu_prof[1] = npu_prof[2] = 0;
#endif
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
    uart_putc(' ');
    uart_put_u32((uint32_t)cnt.ldtile);
    uart_putc(' ');
    uart_put_u32((uint32_t)cnt.tmul);
    uart_puts(pass ? " PASS" : " FAIL");
    uart_puts(" npu_busy=");
    uart_put_u32((uint32_t)cnt.busy);
#ifdef NPU_PROFILE
    uart_puts(" prof_a=");
    uart_put_u32(npu_prof[0] * 5);
    uart_puts(" prof_g=");
    uart_put_u32(npu_prof[1] * 5);
    uart_puts(" prof_c=");
    uart_put_u32(npu_prof[2] * 5);
#endif
    uart_puts("\r\n");
}

// CFG_DATA 位域: [2:0] size_idx, [5:3] ver, [8:6] reps-1
typedef struct {
    int full; // 1 = 完整扫描; 0 = 只跑一组
    int micro; // 1 = 只跑微基准
    int size_idx; // sizes[] 下标: 4/8/16/32/64
    int ver; // 版本下标, 见 vers[]
    int reps; // 连续评测次数(>=3)
    uint32_t raw; // 原始 32 位输入
} bench_cfg_t;

// bit31 = 只跑 micro; 其余位仍按 [2:0] idx / [5:3] ver / [8:6] reps 解释
#define CFG_MICRO_BIT 0x80000000u

#define CFG_VER_NUM 8

static bench_cfg_t read_cfg(void) {
    bench_cfg_t c = {1, 0, 0, 0, 5, 0};

    uint32_t magic = *(volatile uint32_t*)(uintptr_t)CFG_MAGIC_ADDR;
    uint32_t data = *(volatile uint32_t*)(uintptr_t)CFG_DATA_ADDR;

    if (magic != CFG_MAGIC || data == CFG_FULL || data == 0) {
        return c;
    }

    int idx = (int)(data & 0x7u);
    int ver = (int)((data >> 3) & 0x7u);
    int reps = (int)((data >> 6) & 0x7u) + 1;
    if (idx > 4) {
        return c;
    }

    if (data & CFG_MICRO_BIT) {
        c.full = 0;
        c.micro = 1;
        c.raw = data;
        return c;
    }
    if (ver >= CFG_VER_NUM) {
        return c;
    }
    if (ver == 1 && idx == 0) {
        idx = 1; // v2 不支持 4x4, 最小 8x8
    }

    c.full = 0;
    c.size_idx = idx;
    c.ver = ver;
    c.reps = reps;
    c.raw = data;

    return c;
}

typedef struct {
    const char* name;
    matmul_fn fn;
    int min_idx; // 最小 size 下标(v2 不支持 4x4)
} ver_entry_t;

static const ver_entry_t vers[CFG_VER_NUM] = {
    {"v1", npu_matmul_v1, 0},
    {"v2", npu_matmul_v2, 1},
    {"v3a", mm_v3a, 0},
    {"v3b", mm_v3b, 0},
    {"v3c", mm_v3c, 0},
    {"v3d", mm_v3d, 0},
    {"v3e", mm_v3e, 0},
    {"best", mm_best, 0},
};

// 微基准: 分解 MMIO / 访存单价
static volatile uint32_t micro_sink;

static inline uint32_t micro_read(uint32_t addr) {
    return *(volatile uint32_t*)(uintptr_t)addr;
}
static inline void micro_write(uint32_t addr, uint32_t val) {
    *(volatile uint32_t*)(uintptr_t)addr = val;
}
static inline uint32_t micro_load4(const int8_t* p) {
    return *(const uint32_t*)p;
}

static void micro_report(const char* name, int n, uint32_t ticks) {
    uart_puts("MICRO ");
    uart_puts(name);
    uart_putc(' ');
    uart_put_u32((uint32_t)n);
    uart_putc(' ');
    uart_put_u32(ticks * 5); // 10 MHz mtime -> 50 MHz 系统周期
    uart_puts("\r\n");
}

static void micro_empty(int n) {
    uint32_t t0 = mtime_lo();
    for (int i = 0; i < n; i++) {
        micro_sink += (uint32_t)i;
    }
    micro_report("empty", n, mtime_lo() - t0);
}

static void micro_npu_store(int n) {
    uint32_t t0 = mtime_lo();
    for (int i = 0; i < n; i++) {
        micro_write(NPU_L0A_DATA(i & 63), (uint32_t)i);
    }
    micro_report("npu_store", n, mtime_lo() - t0);
}

static void micro_npu_read_status(int n) {
    uint32_t t0 = mtime_lo();
    for (int i = 0; i < n; i++) {
        micro_sink += micro_read(NPU_REG_STATUS);
    }
    micro_report("npu_read_status", n, mtime_lo() - t0);
}

static void micro_npu_read_l0c(int n) {
    uint32_t t0 = mtime_lo();
    for (int i = 0; i < n; i++) {
        micro_sink += micro_read(NPU_L0C_DATA(i & 255));
    }
    micro_report("npu_read_l0c", n, mtime_lo() - t0);
}

static void micro_sram_load(int n) {
    volatile int8_t* a = A;
    uint32_t t0 = mtime_lo();
    for (int i = 0; i < n; i++) {
        micro_sink += (uint32_t)(uint8_t)a[i & 4095];
    }
    micro_report("sram_load8", n, mtime_lo() - t0);
}

static void micro_sram_store(int n) {
    volatile int32_t* c = C;
    uint32_t t0 = mtime_lo();
    for (int i = 0; i < n; i++) {
        c[i & 1023] = (int32_t)i;
    }
    micro_report("sram_store32", n, mtime_lo() - t0);
}

// 64 个 fill group x 64 行 L0A 写入, 模拟 v3b 的 A 搬运
static void micro_afill(int n) {
    uint32_t t0 = mtime_lo();
    for (int g = 0; g < n / 64; g++) {
        const int8_t* p = A;
        volatile uint32_t* l0w = (volatile uint32_t*)(uintptr_t)NPU_L0A_DATA(0);
        for (int r = 0; r < 64; r++) {
            *l0w++ = micro_load4(p);
            p += 64;
        }
    }
    micro_report("afill64x64", n, mtime_lo() - t0);
}

// n 次 LDTILE+TMUL 组(不填 A), 模拟 v3b 的 group 循环
static void micro_group(int n) {
    uint32_t t0 = mtime_lo();
    for (int i = 0; i < n; i++) {
        const int8_t* bp = B + ((i & 15) * 4 * 64);
        micro_write(NPU_L0B_DATA(0), micro_load4(bp));
        micro_write(NPU_L0B_DATA(1), micro_load4(bp + 64));
        micro_write(NPU_L0B_DATA(2), micro_load4(bp + 128));
        micro_write(NPU_L0B_DATA(3), micro_load4(bp + 192));
        micro_write(NPU_REG_CMD, NPU_CMD_LDTILE);
        while (micro_read(NPU_REG_STATUS) & NPU_STATUS_BUSY) {
        }
        micro_write(NPU_REG_C_BASE, (uint32_t)((i & 3) * 16));
        micro_write(NPU_REG_CMD, NPU_CMD_TMUL | ((i & 1) ? NPU_CMD_ACC : 0));
        while (micro_read(NPU_REG_STATUS) & NPU_STATUS_BUSY) {
        }
    }
    micro_report("group", n, mtime_lo() - t0);
}

// 与 v3 相同的流水 group 循环(不填 A), n 次 LDTILE + TMUL
static void micro_group_pipe(int n) {
    const int8_t* bp = B;
    uint32_t t0 = mtime_lo();
    micro_write(NPU_L0B_DATA(0), micro_load4(bp));
    micro_write(NPU_L0B_DATA(1), micro_load4(bp + 64));
    micro_write(NPU_L0B_DATA(2), micro_load4(bp + 128));
    micro_write(NPU_L0B_DATA(3), micro_load4(bp + 192));
    micro_write(NPU_REG_CMD, NPU_CMD_LDTILE);
    for (int i = 0; i < n; i++) {
        micro_write(NPU_REG_C_BASE, (uint32_t)((i & 3) * 16));
        while (micro_read(NPU_REG_STATUS) & NPU_STATUS_BUSY) {
        }
        micro_write(NPU_REG_CMD, NPU_CMD_TMUL | ((i & 1) ? NPU_CMD_ACC : 0));
        bp += 4;
        if (bp >= B + 4096) {
            bp = B;
        }
        micro_write(NPU_L0B_DATA(0), micro_load4(bp));
        micro_write(NPU_L0B_DATA(1), micro_load4(bp + 64));
        micro_write(NPU_L0B_DATA(2), micro_load4(bp + 128));
        micro_write(NPU_L0B_DATA(3), micro_load4(bp + 192));
        while (micro_read(NPU_REG_STATUS) & NPU_STATUS_BUSY) {
        }
        micro_write(NPU_REG_CMD, NPU_CMD_LDTILE);
    }
    micro_report("group_pipe", n, mtime_lo() - t0);
}

// 4096 次 L0C 读回 + C 写入
static void micro_cread(int n) {
    volatile int32_t* c = C;
    uint32_t t0 = mtime_lo();
    for (int i = 0; i < n; i++) {
        c[i & 1023] = (int32_t)micro_read(NPU_L0C_DATA(i & 255));
    }
    micro_report("cread", n, mtime_lo() - t0);
}

static void run_micro(void) {
    micro_empty(4096);
    micro_npu_store(4096);
    micro_npu_read_status(4096);
    micro_npu_read_l0c(4096);
    micro_sram_load(4096);
    micro_sram_store(4096);
    micro_afill(4096);
    micro_group(1024);
    micro_group_pipe(1024);
    micro_cread(4096);
}

int main(void) {
    uart_puts("CFG freq=50000000 pe_n=4\r\n");

    const int sizes[] = {4, 8, 16, 32, 64};
    bench_cfg_t c = read_cfg();

    uart_puts("CFG input=");
    uart_put_u32(c.raw);
    if (c.micro) {
        uart_puts(" mode=micro\r\n");
        run_micro();
        uart_puts("BENCH-DONE\r\n");
        return 0;
    }
    if (c.full) {
        uart_puts(" mode=full reps=5\r\n");
    } else {
        uart_puts(" mode=single size=");
        uart_put_u32((uint32_t)sizes[c.size_idx]);
        uart_puts(" ver=");
        uart_puts(vers[c.ver].name);
        uart_puts(" reps=");
        uart_put_u32((uint32_t)c.reps);
        uart_puts("\r\n");
    }

    if (c.full) {
        for (int v = 0; v < CFG_VER_NUM; v++) {
            for (int i = vers[v].min_idx; i < 5; i++) {
                int n = sizes[i];
                bench_one(vers[v].name, vers[v].fn, n, n, n, 5);
            }
        }
    } else {
        int n = sizes[c.size_idx];
        bench_one(vers[c.ver].name, vers[c.ver].fn, n, n, n, c.reps);
    }

    uart_puts("BENCH-DONE\r\n");
    return 0;
}
