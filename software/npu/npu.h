#ifndef NPU_H
#define NPU_H

#include <stdint.h>

// NPU 基地址(与课程实验工程中 wbs3 的地址一致)
#define NPU_BASE 0x20000000ul

// 寄存器
#define NPU_REG_CMD (NPU_BASE + 0x00) // [0] LDTILE; [1] TMUL; [2] acc
#define NPU_REG_STATUS (NPU_BASE + 0x04) // [0] 队列或 core 忙, [1] done(W1C)
#define NPU_REG_A_BASE (NPU_BASE + 0x08) // TMUL 的 A 行块基址(L0A 字偏移)
#define NPU_REG_B_BASE (NPU_BASE + 0x0C) // LDTILE/TMUL 的 B 子块基址(L0B 字偏移)
#define NPU_REG_C_BASE (NPU_BASE + 0x10) // TMUL 的 C 行块基址(L0C 字偏移)
#define NPU_REG_M_ROWS (NPU_BASE + 0x14) // TMUL 的 A/C 行数 M-1(默认 0..63 -> M=1..64)
#define NPU_REG_CMD_GROUP (NPU_BASE + 0x18) // [6:0] A, [14:8] B, [24:16] C, [28:25] 列块数-1, [30] 等待前序指令, [31] acc

// L0 暂存
#define NPU_L0_BANK_WORDS 64 // A/B 每 bank 字数
#define NPU_L0C_BANK_WORDS 256 // C 每 bank 字数(4 个 j-tile)
#define NPU_L0A_DATA(w) (NPU_BASE + 0x1000 + (w) * 4) // A: 128 字(2 bank x 64), 字 = A 的一行 4 int8
#define NPU_L0B_DATA(w) (NPU_BASE + 0x1200 + (w) * 4) // B: 128 字(2 bank x 64), 4 字一个 4x4 子块
#define NPU_L0C_DATA(w) (NPU_BASE + 0x1400 + (w) * 4) // C: w = 128 位字号 * 4 + lane(int32)
#define NPU_L0A_WORD(bank, w) ((bank) * NPU_L0_BANK_WORDS + (w))
#define NPU_L0B_WORD(bank, w) ((bank) * NPU_L0_BANK_WORDS + (w))
#define NPU_L0C_WORD(bank, w) ((bank) * NPU_L0C_BANK_WORDS + (w))

#define NPU_CMD_LDTILE (1u << 0)
#define NPU_CMD_TMUL (1u << 1)
#define NPU_CMD_ACC (1u << 2)

#define NPU_GROUP_WAIT (1u << 30)
#define NPU_GROUP_ACC (1u << 31)

#define NPU_STATUS_BUSY (1u << 0)
#define NPU_STATUS_DONE (1u << 1)

// L0 容量
#define NPU_L0A_DEPTH 64 // A 行缓冲
#define NPU_L0B_DEPTH 4 // B 4×4 子块
#define NPU_L0C_DEPTH 64 // v1-v3 的 C 面板行数; 硬件每 bank 256 字

// DMA 寄存器
#define NPU_REG_DMA_SRC (NPU_BASE + 0x20)
#define NPU_REG_DMA_DST (NPU_BASE + 0x24)
#define NPU_REG_DMA_CNT (NPU_BASE + 0x28)
#define NPU_REG_DMA_SSTR (NPU_BASE + 0x2C)
#define NPU_REG_DMA_DSTR (NPU_BASE + 0x30)
#define NPU_REG_DMA_SD2 (NPU_BASE + 0x34)
#define NPU_REG_DMA_CFG (NPU_BASE + 0x38)
#define NPU_REG_DMA_CMD (NPU_BASE + 0x3C)
#define NPU_REG_DMA_STATUS (NPU_BASE + 0x40)

#define NPU_DMA_START (1u << 0)
#define NPU_DMA_WAIT_CORE (1u << 1)

#define NPU_DMA_BUSY (1u << 0)
#define NPU_DMA_DONE (1u << 1)
#define NPU_DMA_ERR (1u << 2)

#define NPU_DMA_CFG_DIR (1u << 0) // 0: mem->L0, 1: L0->mem
#define NPU_DMA_CFG_TGT_A (0u << 1)
#define NPU_DMA_CFG_TGT_B (1u << 1)
#define NPU_DMA_CFG_TGT_C (2u << 1)
#define NPU_DMA_CFG_ELEM16 (1u << 3)

#define NPU_M_TILE_MAX 64 // 一次 TMUL 最多 64 行
#define NPU_N_TILE 4 // 一次 TMUL 算 4 列
#define NPU_K_TILE 4 // 一次 TMUL 的收缩宽度

// 矩阵乘 C[M][N] = A[M][K] × B[K][N]
// - A, B: int8, 行优先; C: int32, 行优先
// - M/N/K 为 4 的倍数, A/B 行起始地址 4 字节对齐
// - 返回 LDTILE / TMUL 次数和 NPU 忙周期估计
typedef struct {
    int ldtile;
    int tmul;
    int busy; // LDTILE 5 拍 + TMUL 的 M + 2N 拍
} npu_counts_t;

// v1: 简单三层循环(M/N/K 为 4 的倍数)
npu_counts_t npu_matmul_v1(const int8_t* A, const int8_t* B, int32_t* C, int m, int n, int k);
// v2: 一次 LDTILE 复用到两个 C 行子块(M/4 为偶数)
npu_counts_t npu_matmul_v2(const int8_t* A, const int8_t* B, int32_t* C, int m, int n, int k);
// v3: 默认分块 mt=16, jt=4, kt=4
npu_counts_t npu_matmul_v3(const int8_t* A, const int8_t* B, int32_t* C, int m, int n, int k);
// 参数化分块: 一次 TMUL 算 mt 行; jt 个 4 列 C 面板常驻 L0C;
// kt 个 4 列 A 子块常驻 L0A. 要求 mt*jt <= 64、mt*kt <= 64.
npu_counts_t npu_matmul_tiled(const int8_t* A, const int8_t* B, int32_t* C, int m, int n, int k, int mt, int jt, int kt);
// v4: DMA 行内突发搬运, L0 双 bank 预取, 按列块提交指令组.
// 默认只 DMA 恒等映射的物理 SRAM (0x8000_0000..0x807F_FFFF).
// 用 -DNPU_DMA_BOUNCE 编译后, 其他缓冲区通过物理连续的 bounce arena 中转:
// 输入先拷入, 输出 DMA 完成后拷回. 开启分页时启用该宏并调用
// npu_dma_set_bounce(1); -DNPU_DMA_FORCE_BOUNCE 会自动启用并强制走慢路径.
// arena 默认每缓冲区 64KB, 可用 -DNPU_DMA_ARENA_SIZE=... 覆盖.
npu_counts_t npu_matmul_v4(const int8_t* A, const int8_t* B, int32_t* C, int m, int n, int k);
// 0: 允许 v4 直接 DMA 恒等映射的物理 SRAM 指针; 1: 全部走 bounce arena.
// 未用 -DNPU_DMA_BOUNCE 编译时为空操作.
void npu_dma_set_bounce(int enable);
// best 默认使用 v4. 分页且缓冲区非恒等映射时, 先调用 npu_dma_set_bounce(1).
static inline npu_counts_t npu_matmul_best(const int8_t* A, const int8_t* B,
                                           int32_t* C, int m, int n, int k) {
    return npu_matmul_v4(A, B, C, m, n, k);
}

// 指令级接口
void npu_fill_l0a(const int8_t* A, int stride, int a_base); // 4x4 A 子块 -> L0A
void npu_fill_l0b(const int8_t* B, int stride); // 4x4 B 子块 -> L0B
void npu_ldtile(void); // LDTILE: B 子块载入阵列
void npu_tmul(int a_base, int c_base, int m_rows, int acc); // TMUL: C += A x B; acc=1 时累加
void npu_read_l0c(int32_t* C, int stride, int c_base); // 4x4 C 子块 <- L0C
int npu_busy(void);
int npu_done(void);
void npu_clear_done(void);

// 软件对照实现(标量三重循环, 用于验证 NPU 结果的正确性)
void npu_matmul_sw(const int8_t* A, const int8_t* B, int32_t* C, int m, int n, int k);

#endif
