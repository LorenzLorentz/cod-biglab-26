# SACC 的 rd 和隐式累加器都取加后的 32 位结果。
# 成功写 0x68000012，失败写小节号，陷阱检查失败另加 0x100。
    .text
    .globl _start
    .macro sacc dst, src
    .insn r 0x5b, 0, 0, \dst, \src, zero
    .endm

_start:
    li s0, 0x80400000
    li s1, 1
    la t0, handle
    csrw mtvec, t0
    li t1, -1
    sacc t1, zero
    bnez t1, finish

    # 连续隐式依赖、显式依赖、rd=rs1，以及 SACC 到普通指令的前递。
    li s1, 2
    li t0, 3
    sacc t1, t0             # 3
    sacc t2, t1             # 6
    sacc t2, t2             # 12
    addi t3, t2, -12
    bnez t3, finish
    bne t1, t0, finish
    li s1, 3
    li t0, 5
    sacc zero, t0           # rd=x0 仍将累加器更新为 17
    sacc t2, zero
    addi t1, zero, 17
    bne t2, t1, finish
    li t0, -17
    sacc t0, t0
    bnez t0, finish

    # 有符号边界、32 位回绕和负数。
    li s1, 4
    li t0, 0x7fffffff
    li t1, 1
    sacc t2, t0
    sacc t3, t1
    sacc t4, t3
    bne t2, t0, finish
    li t0, 0x80000000
    bne t3, t0, finish
    bnez t4, finish
    li t0, -1
    sacc t2, t0
    sacc t3, t1
    bne t2, t0, finish
    bnez t3, finish

    # LW 到 SACC 的 load-use，SACC 到 SW 的写数据前递。
    li s1, 5
    li t0, 17
    sw t0, 4(s0)
    li t0, -1
    lw t0, 4(s0)
    sacc t0, t0             # 17
    addi t1, t0, 1
    sacc zero, t1           # 35
    sacc t2, zero
    sw t2, 8(s0)
    lw t3, 8(s0)
    li t4, 35
    bne t3, t4, finish

    # 分支读取刚产生的 rd。两条错误路径上的 SACC 不能产生任何副作用。
    li s1, 6
    li t0, 7
    li t2, -1
    li t4, 42
    sacc t1, t0
    beq t1, t4, taken
    sacc t2, t0
    sacc zero, t0
taken:
    sacc t3, zero
    bne t3, t4, finish
    addi t2, t2, 1
    bnez t2, finish

    # 反复跳回同一 SACC，最后一次不跳。
    li s1, 7
    li t0, 1
    li t1, 8
loop:
    sacc t2, t0
    addi t1, t1, -1
    bnez t1, loop
    sacc t3, t0
    li t4, 50
    bne t2, t4, finish
    addi t4, t4, 1
    bne t3, t4, finish

    # 乘除在 EX 长时间停顿，前一条 SACC 在 MEM 等待提交。
    li s1, 8
    li t1, 3
    sacc t2, t0                          # 52
    .insn r 0x33, 0, 1, t3, t2, t1       # MUL 52 * 3
    sacc t4, t3                          # 208
    .insn r 0x33, 4, 1, t5, t4, t0       # DIV 208 / 1
    sacc t6, zero
    li a0, 52
    bne t2, a0, finish
    li a0, 156
    bne t3, a0, finish
    li a0, 208
    bne t4, a0, finish
    bne t5, a0, finish
    bne t6, a0, finish

    # 较老的 SACC 应提交，非法指令后两条 SACC 一并跳过。
    li s1, 9
    li s2, 2
    la s3, illegal
    li s4, -1
    la s5, after_illegal
    li s6, 209
    li s7, 1
    li t3, -1
    sacc t2, t0
illegal:
    .word 0xffffffff
    sacc t3, t0
    sacc zero, t0
after_illegal:
    bnez s7, finish
    bne t2, s6, finish
    bne t3, s4, finish

    # 将 SACC t2,t0 的低两位改为 01，异常指令本身也不能更新状态或 rd。
    li s1, 10
    la s3, malformed
    li s4, 0x000283d9
    la s5, after_malformed
    li s7, 1
    li t2, -1
malformed:
    .word 0x000283d9
    sacc zero, t0
after_malformed:
    bnez s7, finish
    addi t2, t2, 1
    bnez t2, finish

    # 访存异常在 MEM 才能确定，紧随的两条 SACC 均应被冲刷。
    li s1, 11
    li s2, 5
    la s3, bad_load
    li s4, 0x40000000
    la s5, after_load
    li s7, 1
    li t2, -1
bad_load:
    lw t1, 0(s4)
    sacc t2, t0
    sacc zero, t0
after_load:
    bnez s7, finish
    addi t2, t2, 1
    bnez t2, finish

    # CSR 和 FENCE.I 后的 SACC 都需重新取指，且各增加一次。
    li s1, 12
    csrw mscratch, t0
    sacc t1, t0
    .word 0x0000100f
    sacc t2, t0
    sacc t3, zero
    li t4, 210
    bne t1, t4, finish
    addi t4, t4, 1
    bne t2, t4, finish
    bne t3, t4, finish
    li s1, 0x68000012
    j finish

handle:
    beqz s7, trap_fail
    li s7, 0
    csrr t6, mcause
    bne t6, s2, trap_fail
    csrr t6, mepc
    bne t6, s3, trap_fail
    csrr t6, mtval
    bne t6, s4, trap_fail
    sacc t6, zero
    bne t6, s6, trap_fail
    csrw mepc, s5
    mret
trap_fail:
    addi s1, s1, 0x100
finish:
    sw s1, 0(s0)
    j .
