    # 每组先核对应跳的比较，再核对不应跳的比较。低 8 位给出失败分组。
    .option norvc
    .option norelax
    .text
    .globl _start
    .macro pair code, op, a, b, c, d
    li s1, \code
    \op \a, \b, 1f
    j fail
    sw zero, 16(s0)
1:  \op \c, \d, fail
    .endm
_start:
    li s0, 0x80400000
    li s2, 0x5a5af00d
    sw s2, 16(s0)
    li a0, 0x80000000
    li a1, 0x7fffffff
    li a2, -1
    li a3, 1
    pair 1, beq,  a0, a0, a0, a1
    pair 2, bne,  a0, a1, a1, a1
    pair 3, blt,  a0, a1, a1, a0
    pair 4, bge,  a1, a0, a0, a1
    pair 5, bltu, a1, a0, a0, a1
    pair 6, bgeu, a0, a1, a1, a0
    pair 7, blt,  a0, a2, a3, a3
    pair 8, bge,  a2, a2, a3, a1
    pair 9, bltu, a0, a2, a2, a2
    pair 10,bgeu, a2, a2, zero, a2

    # 同一条分支反复切换方向。内层 taken -> not taken 必须清空错误路径。
    li s1, 11
    li t0, 40
    li t2, 0
loop:
    andi t1, t0, 1
    beqz t1, even
    addi t2, t2, 3
    j next
even:
    addi t2, t2, -1
next:
    addi t0, t0, -1
    bnez t0, loop
    li t1, 40
    bne t1, t2, fail
    li s1, 12
    lw t3, 16(s0)
    bne t3, s2, fail
    li s1, 0x68000002
    j done
fail:
    li t0, 0xbad20000
    or s1, s1, t0
done:
    sw s1, 0(s0)
    j .
