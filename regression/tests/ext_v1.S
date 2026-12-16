    # 通过监控程序 W/D/A/G/D 下载和执行全部 19 条新增指令。x1 留给返回。
    .option norelax
    .text
    .globl _start
    .macro check number, op, f3, f7, expected
    li a0, \number
    li t3, \expected
    .insn r \op, \f3, \f7, t2, t0, t1
    bne t2, t3, finish
    .endm
_start:
    li s0, 0x80400000
    li t0, -7
    li t1, 3
    check 1,  0x0b, 0, 0, 0xffffffcf
    check 2,  0x0b, 1, 0, 0x3fffffff
    check 3,  0x0b, 2, 0, -7
    check 4,  0x0b, 3, 0, 3
    check 5,  0x0b, 4, 0, 3
    check 6,  0x0b, 5, 0, -7
    check 7,  0x0b, 6, 0, 30
    check 8,  0x0b, 7, 0, 0x9fffffff
    check 9,  0x33, 0, 1, -21
    check 10, 0x33, 1, 1, -1
    check 11, 0x33, 2, 1, -1
    check 12, 0x33, 3, 1, 2
    check 13, 0x33, 4, 1, -2
    check 14, 0x33, 5, 1, 0x55555553
    check 15, 0x33, 6, 1, -1
    check 16, 0x33, 7, 1, 0
    li a0, 17
    .insn r 0x5b, 0, 0, zero, t1, zero   # acc=3，丢弃 rd
    .insn r 0x5b, 0, 0, t2, t0, zero     # acc=3+(-7)
    li t3, -4
    bne t2, t3, finish
    li a0, 18
    sw zero, 16(s0)
    sw zero, 20(s0)
    .insn s 0x7b, 2, t2, 17(s0)
    lw t3, 16(s0)
    li t4, 0xfffffc00
    bne t3, t4, finish
    li a0, 19
    .insn i 0x7b, 0, t3, s0, 17
    bne t3, t2, finish
    li a0, 0x68000018
finish:
    sw a0, 0(s0)
    .if MONITOR
    ret
    .else
    j .
    .endif
