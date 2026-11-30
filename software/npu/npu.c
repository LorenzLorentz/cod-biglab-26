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
