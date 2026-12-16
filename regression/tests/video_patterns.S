# Full。使用图样选择器并保持 CTRL.ENABLE=0，禁止发起帧缓冲 DMA。
# 第 0、2、4、6 行切换模式，在其后一个完整行核对 800 个可见像素。
    .text
    .globl _start
_start:
    li      s0, 0x30000000
    li      s1, 0x80400000
    .macro  pattern mode, next_line
    li      a0, (0xdead0b01 + \mode)
    li      t0, (2 + 4 * \mode)       # TEST_MODE=1，PATTERN_SEL=mode
    sw      t0, 0x0c(s0)
    lw      t1, 0x0c(s0)
    bne     t0, t1, finish
    li      t0, \next_line
1:  lw      t1, 0x20(s0)              # LINE_Y
    bltu    t1, t0, 1b
    .endm
    pattern 0, 2                      # 测试卡
    pattern 1, 4                      # 彩条
    pattern 2, 6                      # 棋盘格
    pattern 3, 8                      # 异或图样
    li      a0, 0xdead0b05
    lw      t0, 0x28(s0)              # UNDERRUN
    bnez    t0, finish
    li      a0, 0x6800000b
finish:
    sw      a0, 0(s1)
    j       .
