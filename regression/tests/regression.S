    # 通过时向 0x80400000 写入 0x68，失败时写入当前小节号。
    .text
    .globl _start
_start:
    lui    x8, 0x80400
    li     x10, 1
    li     x5, 7
    li     x6, 3
    .word  0x4062f3b3       # andn x7,x5,x6
    addi   x28, x7, -4
    bne    x28, x0, finish
    li     x10, 2
    .word  0x4062c3b3       # xnor x7,x5,x6
    addi   x28, x7, 5
    bne    x28, x0, finish
    li     x10, 3
    li     x5, 0
    .word  0x60029393       # clz x7,x5
    addi   x28, x7, -32
    bne    x28, x0, finish
    li     x5, 0x80000000
    .word  0x60029393
    bne    x7, x0, finish

    # ExtRAM 连续部分写和读后立即使用。
    li     x10, 4
    li     x5, 0x11223344
    sw     x5, 4(x8)
    li     x6, -128
    sb     x6, 5(x8)
    lb     x7, 5(x8)
    bne    x7, x6, finish
    lbu    x7, 5(x8)
    addi   x7, x7, -128
    bne    x7, x0, finish
    li     x10, 5
    li     x6, -2
    sh     x6, 6(x8)
    lh     x7, 6(x8)
    bne    x7, x6, finish
    li     x5, 0xfffe
    lhu    x7, 6(x8)
    bne    x7, x5, finish
    li     x5, 0xfffe8044
    lw     x7, 4(x8)
    bne    x7, x5, finish

    # BaseRAM 写入和读回，随后检查跳转冲刷与 x0。
    li     x10, 6
    lui    x29, 0x80200
    sw     x5, 0(x29)
    lw     x6, 0(x29)
    xor    x6, x6, x5
    bne    x6, x0, finish
    li     x10, 7
    addi   x0, x0, 123
    addi   x6, x0, 0
    beq    x6, x0, taken
    li     x6, 42
    j      finish
taken:
    bne    x6, x0, finish
    li     x10, 0x68
finish:
    sw     x10, 0(x8)
    .if MONITOR
    ret
    .else
    j      .
    .endif
