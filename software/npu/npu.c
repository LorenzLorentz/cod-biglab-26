#include "npu.h"
#include <stdint.h>

// MMIO 访问
static inline uint32_t npu_read(uint32_t addr) {
    return *(volatile uint32_t*)(uintptr_t)addr;
}

static inline void npu_write(uint32_t addr, uint32_t val) {
    *(volatile uint32_t*)(uintptr_t)addr = val;
}

static inline uint32_t load4(const int8_t* p) {
    return *(const uint32_t*)p;
}

// 可选 profiling: 由使用方提供 10 MHz 时钟源, 默认不编译
#ifdef NPU_PROFILE
extern uint32_t npu_profile_now(void);
uint32_t npu_prof[3]; // [0] A 搬运, [1] LDTILE+TMUL, [2] C 回读(10 MHz tick)
#define PROF_NOW() npu_profile_now()
#else
#define PROF_NOW() 0u
#endif

// 把一个 4x4 A 子块写入 L0A
void npu_fill_l0a(const int8_t* A, int stride, int a_base) {
    for (int r = 0; r < 4; r++) {
        npu_write(NPU_L0A_DATA(a_base + r), load4(A + r * stride));
    }
}

// 把一个 4x4 B 子块写入 L0B
// 固定写到 L0B 字 0..3
void npu_fill_l0b(const int8_t* B, int stride) {
    for (int r = 0; r < 4; r++) {
        npu_write(NPU_L0B_DATA(r), load4(B + r * stride));
    }
}

// 从 L0C 读回一个 4x4 C 子块
void npu_read_l0c(int32_t* C, int stride, int c_base) {
    for (int r = 0; r < 4; r++) {
        for (int j = 0; j < 4; j++) {
            C[r * stride + j] = (int32_t)npu_read(NPU_L0C_DATA((c_base + r) * 4 + j));
        }
    }
}

// 指令级接口
void npu_ldtile(void) {
    npu_write(NPU_REG_CMD, NPU_CMD_LDTILE);
}

void npu_tmul(int a_base, int c_base, int m_rows, int acc) {
    npu_write(NPU_REG_A_BASE, a_base);
    npu_write(NPU_REG_C_BASE, c_base);
    npu_write(NPU_REG_M_ROWS, m_rows - 1);
    npu_write(NPU_REG_CMD, NPU_CMD_TMUL | (acc ? NPU_CMD_ACC : 0));
}

int npu_busy(void) {
    return npu_read(NPU_REG_STATUS) & NPU_STATUS_BUSY;
}

int npu_done(void) {
    return npu_read(NPU_REG_STATUS) & NPU_STATUS_DONE;
}

void npu_clear_done(void) {
    npu_write(NPU_REG_STATUS, NPU_STATUS_DONE);
}

static void npu_wait(void) {
    while (npu_busy()) {}
}

// v1: 三层循环, 每个 C 子块独立计算
npu_counts_t npu_matmul_v1(const int8_t* A, const int8_t* B, int32_t* C, int M, int N, int K) {
    npu_write(NPU_REG_B_BASE, 0);
    int ld_cnt = 0;
    int tmul_cnt = 0;

    for (int i = 0; i < M / 4; i++) {
        for (int j = 0; j < N / 4; j++) {
            for (int k = 0; k < K / 4; k++) {
                // B 子块
                npu_fill_l0b(B + (k * N + j) * 4, N);
                npu_ldtile();
                npu_wait();
                ld_cnt++;

                // A 子块 + TMUL
                npu_fill_l0a(A + (i * K + k) * 4, K, 0);
                npu_tmul(0, 0, 4, k > 0);
                npu_wait();
                tmul_cnt++;
            }

            // 读回 C 子块
            npu_read_l0c(C + (i * N + j) * 4, N, 0);
        }
    }

    npu_clear_done();
    npu_counts_t ret = {ld_cnt, tmul_cnt, ld_cnt * 5 + tmul_cnt * 12};
    return ret;
}

// v2: 一次 LDTILE, 复用到两个 C 行子块(要求 M/4 是偶数)
npu_counts_t npu_matmul_v2(const int8_t* A, const int8_t* B, int32_t* C,
                           int M, int N, int K) {
    npu_write(NPU_REG_B_BASE, 0);
    int ld_cnt = 0, tmul_cnt = 0;

    for (int i = 0; i < M / 4; i += 2) {
        for (int j = 0; j < N / 4; j++) {
            for (int k = 0; k < K / 4; k++) {
                // 一次 LDTILE 加载 B 子块
                npu_fill_l0b(B + (k * N + j) * 4, N);
                npu_ldtile();
                npu_wait();
                ld_cnt++;

                int acc = k > 0;

                // Cij = Aik * Bkj
                npu_fill_l0a(A + (i * K + k) * 4, K, 0);
                npu_tmul(0, 0, 4, acc);
                npu_wait();

                // C(i+1)j += A(i+1)k * Bkj
                npu_fill_l0a(A + ((i + 1) * K + k) * 4, K, 4);
                npu_tmul(4, 4, 4, acc);
                npu_wait();
                tmul_cnt += 2;
            }

            // 读回两个 C 子块
            npu_read_l0c(C + (i * N + j) * 4, N, 0);
            npu_read_l0c(C + ((i + 1) * N + j) * 4, N, 4);
        }
    }

    npu_clear_done();
    npu_counts_t ret = {ld_cnt, tmul_cnt, ld_cnt * 5 + tmul_cnt * 12};
    return ret;
}

// v3: 参数化分块. 每个输出 C 面板(mr x 4*jts)分 k 组累加:
// 1. tiling
// 2. cpu 适应
// 1. 把 kt 个 A 子块(每个 mt 行 x 4 列)写入 L0A;
// 2. 对每个 kk、每个 jj: 填 L0B、LDTILE、TMUL(c_base = jj*mt);
// 3. 读回 C 面板.
static npu_counts_t matmul_tiled_impl(const int8_t* A, const int8_t* B, int32_t* C, int M, int N, int K, int mt, int jt, int kt) {
    int ld_cnt = 0, tmul_cnt = 0, busy = 0;

    npu_write(NPU_REG_B_BASE, 0);

    const int nstep = 4 * jt;
    const int kstep = 4 * kt;
    const int bstep = 4 * kt * N;

    // 用指针递增代替下标乘法: RISC-V 无 M 扩展时 __mulsi3 很贵
    const int8_t* a_i = A;
    int32_t* c_i = C;

    for (int i0 = 0; i0 < M; i0 += mt) {
        int mr = M - i0;
        if (mr > mt) {
            mr = mt;
        }
        npu_write(NPU_REG_M_ROWS, (uint32_t)(mr - 1));

        int32_t* c_panel = c_i;

        for (int j0 = 0; j0 < N; j0 += nstep) {
            int jts = (N - j0) >> 2;
            if (jts > jt) {
                jts = jt;
            }

            const int8_t* a_k = a_i;
            const int8_t* b_k = B + j0;

            for (int k0 = 0; k0 < K; k0 += kstep) {
                int kts = (K - k0) >> 2;
                if (kts > kt) {
                    kts = kt;
                }
#ifdef NPU_PROFILE
                uint32_t t0_ = PROF_NOW();
#endif

                // 1. 填 L0A: kts 个 k-tile, 每个 mr 行
                const int8_t* ap = a_k;
                // 第 kk 个 k-tile 写到 L0A 的 kk*mt 处, 与 TMUL 的 a_base 一致;
                // 尾块 mr < mt 时也不能连续写, 否则下一个 k-tile 会错位.
                volatile uint32_t* l0base =
                    (volatile uint32_t*)(uintptr_t)NPU_L0A_DATA(0);
                for (int kk = 0; kk < kts; kk++) {
                    const int8_t* p = ap;
                    volatile uint32_t* l0w = l0base;
                    for (int r = 0; r < mr; r++) {
                        *l0w++ = load4(p);
                        p += K;
                    }
                    ap += 4;
                    l0base += mt;
                }

#ifdef NPU_PROFILE
                uint32_t t1_ = PROF_NOW();
                npu_prof[0] += t1_ - t0_;
                t0_ = t1_;
#endif

                // 2. 逐 (kk, jj) 发射 LDTILE + TMUL
                // 软件流水: TMUL 执行期间填下一个 L0B; C_BASE 写在等 LDTILE 之前.
                int a_base = 0;
                const int8_t* bk = b_k;
                for (int kk = 0; kk < kts; kk++) {
                    npu_write(NPU_REG_A_BASE, (uint32_t)a_base);
                    int acc = (k0 | kk) != 0;
                    const int8_t* bp = bk;
                    int c_base = 0;

                    // 预填 L0B(jj=0) 并启动 LDTILE
                    npu_write(NPU_L0B_DATA(0), load4(bp));
                    npu_write(NPU_L0B_DATA(1), load4(bp + N));
                    npu_write(NPU_L0B_DATA(2), load4(bp + 2 * N));
                    npu_write(NPU_L0B_DATA(3), load4(bp + 3 * N));
                    npu_write(NPU_REG_CMD, NPU_CMD_LDTILE);
                    ld_cnt++;
                    busy += 5;

                    for (int jj = 0; jj < jts; jj++) {
                        npu_write(NPU_REG_C_BASE, (uint32_t)c_base);
                        npu_wait(); // 等 LDTILE 完成
                        npu_write(NPU_REG_CMD, NPU_CMD_TMUL | (acc ? NPU_CMD_ACC : 0));
                        tmul_cnt++;
                        busy += mr + 8;

                        if (jj + 1 < jts) {
                            // TMUL 执行期间准备下一组 B
                            bp += 4;
                            c_base += mt;
                            npu_write(NPU_L0B_DATA(0), load4(bp));
                            npu_write(NPU_L0B_DATA(1), load4(bp + N));
                            npu_write(NPU_L0B_DATA(2), load4(bp + 2 * N));
                            npu_write(NPU_L0B_DATA(3), load4(bp + 3 * N));
                        }
                        npu_wait(); // 等 TMUL 完成
                        if (jj + 1 < jts) {
                            npu_write(NPU_REG_CMD, NPU_CMD_LDTILE);
                            ld_cnt++;
                            busy += 5;
                        }
                    }
                    bk += 4 * N;
                    a_base += mt;
                }
#ifdef NPU_PROFILE
                npu_prof[1] += PROF_NOW() - t0_;
#endif

                a_k += kstep;
                b_k += bstep;
            }

            // 3. 读回 C 面板: mr 行 x 4*jts 列
#ifdef NPU_PROFILE
            uint32_t t2_ = PROF_NOW();
#endif
            int32_t* cp = c_panel;
            int w0 = 0;
            for (int r = 0; r < mr; r++) {
                int w = w0;
                for (int jj = 0; jj < jts; jj++) {
                    cp[0] = (int32_t)npu_read(NPU_L0C_DATA(w + 0));
                    cp[1] = (int32_t)npu_read(NPU_L0C_DATA(w + 1));
                    cp[2] = (int32_t)npu_read(NPU_L0C_DATA(w + 2));
                    cp[3] = (int32_t)npu_read(NPU_L0C_DATA(w + 3));
                    cp += 4;
                    w += mt << 2;
                }
                w0 += 4;
                cp += N - 4 * jts;
            }
#ifdef NPU_PROFILE
            npu_prof[2] += PROF_NOW() - t2_;
#endif

            c_panel += nstep;
        }

        a_i += mt * K;
        c_i += mt * N;
    }

    npu_clear_done();
    npu_counts_t ret = {ld_cnt, tmul_cnt, busy};
    return ret;
}

npu_counts_t npu_matmul_tiled(const int8_t* A, const int8_t* B, int32_t* C, int M, int N, int K, int mt, int jt, int kt) {
    // 约束检查: 不满足时退回最小合法分块, 保证功能正确
    if (mt < 1) {
        mt = 1;
    }
    if (mt > NPU_M_TILE_MAX) {
        mt = NPU_M_TILE_MAX;
    }
    if (jt < 1) {
        jt = 1;
    }
    if (kt < 1) {
        kt = 1;
    }
    // 避免运行时除法(会引入 __divsi3); jt/kt 最多 16, 循环一次就收敛
    while (mt * jt > NPU_L0C_DEPTH) {
        jt--;
    }
    while (mt * kt > NPU_L0A_DEPTH) {
        kt--;
    }
    if (jt < 1) {
        jt = 1;
    }
    if (kt < 1) {
        kt = 1;
    }

    return matmul_tiled_impl(A, B, C, M, N, K, mt, jt, kt);
}

// v3 默认分块: mt=16, jt=4, kt=4, 用满 L0A/L0C.
// 瓶颈在 CPU 侧 MMIO 搬运, A 行块的复用比单次 TMUL 的阵列效率更重要.
npu_counts_t npu_matmul_v3(const int8_t* A, const int8_t* B, int32_t* C, int M, int N, int K) {
    return matmul_tiled_impl(A, B, C, M, N, K, 16, 4, 4);
}

// v4: DMA 搬运 + L0 双缓冲, 一条组指令计算相邻的多个 4 列子块.

static inline void dma_cfg(uint32_t src, uint32_t dst, uint32_t cnt,
                           uint32_t sstr, uint32_t dstr, uint32_t cfg) {
    npu_write(NPU_REG_DMA_SRC, src);
    npu_write(NPU_REG_DMA_DST, dst);
    npu_write(NPU_REG_DMA_CNT, cnt);
    npu_write(NPU_REG_DMA_SSTR, sstr);
    npu_write(NPU_REG_DMA_DSTR, dstr);
    npu_write(NPU_REG_DMA_CFG, cfg);
}

static inline void dma_start(void) {
    npu_write(NPU_REG_DMA_CMD, NPU_DMA_START);
}

static inline int dma_done(void) {
    return (npu_read(NPU_REG_DMA_STATUS) & NPU_DMA_DONE) != 0;
}

// 下一次 DMA 启动时自动清 done, 退出算子前清最后一次.
static inline void dma_wait(void) {
    while (!dma_done()) {
    }
}

// A 按行取连续的 kk 个字, 在 L0A 排成 kk*mt+r.
static __attribute__((noinline)) void dma_load_a(const int8_t* a, int dst_word,
                                                  int rows, int kk, int stride, int mt) {
    uint32_t cnt = (uint32_t)(kk - 1) | ((uint32_t)(rows - 1) << 12);
    uint32_t sstr = 4u | ((uint32_t)stride << 16);
    uint32_t dstr = (uint32_t)(mt * 4) | (4u << 16);
    dma_cfg((uint32_t)(uintptr_t)a, (uint32_t)(dst_word * 4), cnt, sstr, dstr,
            NPU_DMA_CFG_TGT_A);
    dma_start();
}

// B 按行取连续的 jts 个字, 每 4 行在 L0B 成一个 4x4 权重块.
static __attribute__((noinline)) void dma_cfg_b(const int8_t* b, int dst_word,
                                                 int stride, int kts, int jts, int jt) {
    uint32_t cnt = (uint32_t)(jts - 1) | (3u << 12) | ((uint32_t)(kts - 1) << 24);
    uint32_t sstr = 4u | ((uint32_t)stride << 16);
    uint32_t dstr = 16u | (4u << 16);
    if (kts > 1) {
        uint32_t sd2 = (uint32_t)(4 * stride) | ((uint32_t)(16 * jt) << 16);
        npu_write(NPU_REG_DMA_SD2, sd2);
    }
    dma_cfg((uint32_t)(uintptr_t)b, (uint32_t)(dst_word * 4), cnt, sstr, dstr,
            NPU_DMA_CFG_TGT_B);
}

// C 按行写回, 相邻的 jj 块占连续 16B.
static inline void dma_cfg_c(int32_t* c, int rows, int jts, int N) {
    uint32_t cnt = (uint32_t)(jts - 1) | ((uint32_t)(rows - 1) << 12);
    uint32_t sstr = (uint32_t)(rows * 16) | (16u << 16);
    uint32_t dstr = 16u | ((uint32_t)(N * 4) << 16);
    dma_cfg(0, (uint32_t)(uintptr_t)c, cnt, sstr, dstr,
            NPU_DMA_CFG_DIR | NPU_DMA_CFG_TGT_C | NPU_DMA_CFG_ELEM16);
}

// 一项描述同一 A 行块和相邻的 B/C 列块, 行数取自 M_ROWS.
static inline uint32_t group_cmd(int a, int b, int tiles, int acc) {
    return (uint32_t)a | ((uint32_t)b << 8) |
           ((uint32_t)(tiles - 1) << 25) | (acc ? NPU_GROUP_ACC : 0);
}

// 小面板直接填 L0, 计算期间配置 C 的回写.
static inline npu_counts_t matmul_panel(const int8_t* A, const int8_t* B, int32_t* C,
                                        int M, int N, int K) {
    const int jt = N >> 2;
    volatile uint32_t* a_port = (volatile uint32_t*)(uintptr_t)NPU_L0A_DATA(0);
    volatile uint32_t* b_port = (volatile uint32_t*)(uintptr_t)NPU_L0B_DATA(0);
    int aw = 0, bw = 0;
    npu_write(NPU_REG_M_ROWS, (uint32_t)(M - 1));
    for (int k = 0; k < K; k += 4) {
        for (int r = 0; r < M; r++) {
            *a_port++ = load4(A + r * K + k);
        }
        for (int j = 0; j < N; j += 4) {
            const int8_t* b = B + k * N + j;
            b_port[0] = load4(b);
            b_port[1] = load4(b + N);
            b_port[2] = load4(b + 2 * N);
            b_port[3] = load4(b + 3 * N);
            b_port += 4;
        }
        npu_write(NPU_REG_CMD_GROUP, group_cmd(aw, bw, jt, k != 0));
        aw += M;
        bw += N;
    }
    dma_cfg_c(C, M, jt, N);
    npu_write(NPU_REG_DMA_CMD, NPU_DMA_START | NPU_DMA_WAIT_CORE);
    dma_wait();
    npu_write(NPU_REG_DMA_STATUS, NPU_DMA_DONE);
    npu_clear_done();
    int count = jt * (K >> 2);
    npu_counts_t ret = {count, count, count * (M + 13)};
    return ret;
}

// 固定 mt/kt, 让 RV32I 热循环中的步长乘法在编译时展开.
static inline __attribute__((always_inline)) npu_counts_t matmul_dma(const int8_t* A, const int8_t* B, int32_t* C,
                                                                     int M, int N, int K, int mt, int kt) {
    const int jt = 8;
    int count = 0, busy = 0;
    for (int i = 0; i < M; i += mt) {
        int mr = M - i < mt ? M - i : mt;
        npu_write(NPU_REG_M_ROWS, (uint32_t)(mr - 1));
        for (int j = 0; j < N; j += jt * 4) {
            int jts = (N - j) >> 2;
            if (jts > jt) {
                jts = jt;
            }
            int bank = 0;
            const int8_t* b = B;
            for (int k = 0; k < K; k += kt * 4) {
                int kts = (K - k) >> 2;
                if (kts > kt) {
                    kts = kt;
                }
                // A 搬入空闲 bank 时先配置 B, 此时 core 仍可用另一个 bank.
                dma_load_a(A + k, bank, mr, kts, K, mt);
                dma_cfg_b(b + j, bank, N, kts, jts, jt);
                dma_wait();
                dma_start();
                dma_wait();
                uint32_t cmd = group_cmd(bank, bank, jts, k != 0) | NPU_GROUP_WAIT;
                for (int kk = 0; kk < kts; kk++) {
                    npu_write(NPU_REG_CMD_GROUP, cmd);
                    cmd += (uint32_t)(jt * 4 << 8) + mt;
                    cmd = (cmd & ~NPU_GROUP_WAIT) | NPU_GROUP_ACC;
                }
                b += (4 * kts) * N;
                bank = NPU_L0_BANK_WORDS - bank;
            }
            dma_cfg_c(C + j, mr, jts, N);
            npu_write(NPU_REG_DMA_CMD, NPU_DMA_START | NPU_DMA_WAIT_CORE);
            dma_wait();
            int tiles = (K >> 2) * jts;
            count += tiles;
            busy += (mr + 13) * tiles;
        }
        A += mr * K;
        C += mr * N;
    }
    npu_write(NPU_REG_DMA_STATUS, NPU_DMA_DONE);
    npu_clear_done();
    npu_counts_t ret = {count, count, busy};
    return ret;
}

static inline int dma_in_sram(const void* p) {
    return ((uintptr_t)p & 0xff800000u) == 0x80000000u;
}

npu_counts_t npu_matmul_v4(const int8_t* A, const int8_t* B, int32_t* C, int M, int N, int K) {
    if (M <= 0 || N <= 0 || K <= 0) {
        if (K == 0) {
            for (int r = 0; r < M; r++) {
                for (int j = 0; j < N; j++) {
                    C[r * N + j] = 0;
                }
            }
        }
        return (npu_counts_t){0, 0, 0};
    }
    if (!dma_in_sram(A) || !dma_in_sram(B) || !dma_in_sram(C) || K > 65535 || N > 16383) {
        return npu_matmul_v3(A, B, C, M, N, K); // DMA 访问物理 SRAM, 字节步长为 16 位
    }
    __asm__ volatile("fence" ::: "memory");
    if (N == 4 && K == 4 && M <= NPU_M_TILE_MAX) {
        return matmul_panel(A, B, C, M, 4, 4);
    }
    if (M <= 8 && N <= 8 && K <= 8) {
        return matmul_panel(A, B, C, M, N, K);
    }

    if (M > 32) {
        return matmul_dma(A, B, C, M, N, K, 64, 1);
    }
    if (K <= 16) {
        // 单个 k 分块直接用满两个 bank.
        return matmul_dma(A, B, C, M, N, K, 32, 4);
    }
    return matmul_dma(A, B, C, M, N, K, 32, 2);
}

// 软件对照
void npu_matmul_sw(const int8_t* A, const int8_t* B, int32_t* C,
                   int M, int N, int K) {
    for (int i = 0; i < M; i++) {
        for (int j = 0; j < N; j++) {
            int32_t sum = 0;
            for (int k = 0; k < K; k++) {
                sum += (int32_t)A[i * K + k] * (int32_t)B[k * N + j];
            }
            C[i * N + j] = sum;
        }
    }
}
