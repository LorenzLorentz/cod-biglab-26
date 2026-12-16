# Lite 顶层关闭两段 MMIO。每次读写都要收到准确的访问异常且能继续执行。
    .option arch, +zicsr
    .option norelax
    .text
    .globl _start
_start:
    li      s0, 0x80400000
    lla     t0, trap
    csrw    mtvec, t0
    li      s1, 0                  # 已处理异常数
    li      s2, 0x1b2c3d4e
    mv      a0, s2                 # 读异常不能修改目的寄存器

    # 每个失败码形如 0xdead07XY，X 为访问序号，Y 指出失败条件。
    .macro  probe number, address, cause, op
    li      a1, (0xdead0700 + (\number << 4))
    li      s3, \address
    li      s4, \cause
    lla     s5, 1f
1:  \op     a0, 0(s3)
    li      t0, \number
    addi    t1, a1, 1              # 未进入 handler 或触发次数异常
    bne     s1, t0, finish
    addi    t1, a1, 2              # 错误写回
    bne     a0, s2, finish
    .endm

    probe   1, 0x20000004, 5, lw   # NPU STATUS
    probe   2, 0x20000008, 7, sw   # NPU A_BASE
    probe   3, 0x30000000, 5, lw   # VIDEO ID
    probe   4, 0x30000024, 7, sw   # VIDEO BG_COLOR
    li      t1, 0x68000007
finish:
    sw      t1, 0(s0)
    j       .

trap:
    csrr    t0, mcause
    addi    t1, a1, 3
    bne     t0, s4, finish
    csrr    t0, mtval
    addi    t1, a1, 4
    bne     t0, s3, finish
    csrr    t0, mepc
    addi    t1, a1, 5
    bne     t0, s5, finish
    addi    s1, s1, 1
    addi    t0, t0, 4
    csrw    mepc, t0
    mret
