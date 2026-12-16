    # RV32M 多周期运算。0x80400000 写入 0x68000011 表示通过。
    # 失败值为 check 第一列或独立小节的 a0。0x01..0x7f 的高半字节是 funct3。
    .option norvc
    .option norelax
    .text
    .globl _start
    .equ MUL,    0
    .equ MULH,   1
    .equ MULHSU, 2
    .equ MULHU,  3
    .equ DIV,    4
    .equ DIVU,   5
    .equ REM,    6
    .equ REMU,   7

    # 结果取独立算出的常数。紧邻的分支检查多周期单元到分支比较器的前递。
    .macro check id, op, a, b, want, dst=t2
    li      a0, \id
    li      a1, \want
    li      t0, \a
    li      t1, \b
    .insn   r 0x33, \op, 1, \dst, t0, t1
    bne     \dst, a1, finish
    .endm

_start:
    lui     s0, 0x80400
    # 低 32 位回绕，包含零、负值和最低有符号数。
    check   0x01, MUL,    0,          -1,         0
    check   0x02, MUL,    -7,         3,          -21,        t0
    check   0x03, MUL,    -1,         -1,         1,          t1
    check   0x04, MUL,    0x80000000, -1,         0x80000000
    check   0x05, MUL,    0x80000000, 2,          0
    check   0x06, MUL,    0x89abcdef, 0xfedcba98, 0xad05ebe8
    check   0x07, MUL,    0x7fffffff, 0x7fffffff, 1

    # 三种高半积。相同原始位型按有符号、混合、无符号分别解释。
    check   0x10, MULH,   0x89abcdef, 0xfedcba98, 0x0086a1c9
    check   0x11, MULH,   0x80000000, 0x80000000, 0x40000000, t0
    check   0x12, MULH,   0x80000000, -1,         0
    check   0x13, MULH,   0x80000000, 3,          0xfffffffe, t1
    check   0x14, MULH,   0x7fffffff, -1,         -1
    check   0x15, MULH,   0x7fffffff, 0x7fffffff, 0x3fffffff
    check   0x20, MULHSU, 0x89abcdef, 0xfedcba98, 0x8a326fb8, t1
    check   0x21, MULHSU, 0x80000000, 0x80000000, 0xc0000000
    check   0x22, MULHSU, 0x80000000, -1,         0x80000000
    check   0x23, MULHSU, 0x80000000, 3,          0xfffffffe, t0
    check   0x24, MULHSU, 0x7fffffff, -1,         0x7ffffffe
    check   0x25, MULHSU, -1,         0x7fffffff, -1
    check   0x30, MULHU,  0x89abcdef, 0xfedcba98, 0x890f2a50
    check   0x31, MULHU,  0x80000000, 0x80000000, 0x40000000, t1
    check   0x32, MULHU,  0x80000000, -1,         0x7fffffff
    check   0x33, MULHU,  0x80000000, 3,          1
    check   0x34, MULHU,  -1,         -1,         0xfffffffe, t0
    check   0x35, MULHU,  0xffffffff, 0x80000001, 0x80000000

    # 有符号除法向零取整。0x44/0x64 是 INT_MIN 除以 -1 的溢出特例。
    check   0x40, DIV,    17,         5,          3
    check   0x41, DIV,    -17,        5,          -3,         t0
    check   0x42, DIV,    17,         -5,         -3,         t1
    check   0x43, DIV,    -17,        -5,         3
    check   0x44, DIV,    0x80000000, -1,         0x80000000
    check   0x45, DIV,    0x80000000, 3,          0xd5555556
    check   0x46, DIV,    0x7fffffff, 0x80000000, 0
    check   0x47, DIV,    0x80000000, 0x80000000, 1
    check   0x48, DIV,    -17,        0,          -1,         t0
    check   0x49, DIV,    0,          0,          -1
    check   0x4a, DIV,    0,          -1,         0
    check   0x4b, DIV,    0x89abcdef, 0xfedcba98, 0x67
    # 无符号除法。除数最高位为 1 时也要正确比较试减与余数。
    check   0x50, DIVU,   -1,         3,          0x55555555, t1
    check   0x51, DIVU,   -1,         0x80000001, 1
    check   0x52, DIVU,   0x80000000, -1,         0
    check   0x53, DIVU,   0x80000000, 1,          0x80000000
    check   0x54, DIVU,   0x87654321, 0x13579,    0x7000,     t0
    check   0x55, DIVU,   -1,         -1,         1
    check   0x56, DIVU,   0x87654321, 0,          -1,         t1
    check   0x57, DIVU,   0,          0,          -1

    # 余数与被除数同号，除数为零时原样返回被除数。
    check   0x60, REM,    17,         5,          2
    check   0x61, REM,    -17,        5,          -2,         t1
    check   0x62, REM,    17,         -5,         2
    check   0x63, REM,    -17,        -5,         -2
    check   0x64, REM,    0x80000000, -1,         0,          t0
    check   0x65, REM,    0x80000000, 3,          -2
    check   0x66, REM,    0x7fffffff, 0x80000000, 0x7fffffff
    check   0x67, REM,    -4,         7,          -4
    check   0x68, REM,    -17,        0,          -17,        t1
    check   0x69, REM,    0,          0,          0
    check   0x6a, REM,    -45,        5,          0
    check   0x6b, REM,    0x89abcdef, 0xfedcba98, 0xfedcbac7
    check   0x70, REMU,   -1,         3,          0
    check   0x71, REMU,   -1,         0x80000001, 0x7ffffffe, t0
    check   0x72, REMU,   0x80000000, -1,         0x80000000
    check   0x73, REMU,   0x80000000, 3,          2,          t1
    check   0x74, REMU,   0x87654321, 0x13579,    0x5321
    check   0x75, REMU,   -1,         -1,         0
    check   0x76, REMU,   0x87654321, 0,          0x87654321
    check   0x77, REMU,   0,          0,          0

    # 0x80 连续乘除，rd 多次重叠。后一条同时依赖上条和上上条。
    li      a0, 0x80
    li      t0, 37
    li      t1, -5
    .insn   r 0x33, MUL, 1, t2, t0, t1      # -185
    .insn   r 0x33, DIV, 1, t0, t2, t1      # 37
    .insn   r 0x33, REM, 1, t2, t2, t0      # 0
    .insn   r 0x33, DIV, 1, t3, t0, t2      # -1，除零快速完成
    .insn   r 0x33, MUL, 1, t3, t3, t0      # -37
    add     t4, t3, t0
    bnez    t4, finish
    bnez    t2, finish
    li      a1, 37
    bne     t0, a1, finish

    # 0x81 上一条 lw 写入 rs1，MUL 的结果立即成为 SW 数据。
    li      a0, 0x81
    li      a1, -185
    sw      t0, 4(s0)
    lw      t4, 4(s0)
    .insn   r 0x33, MUL, 1, t4, t4, t1
    sw      t4, 8(s0)
    lw      t5, 8(s0)
    bne     t5, a1, finish
    # 0x82 上一条 lw 写入 rs2，后续紧邻两条除法结果参与相减。
    li      a0, 0x82
    li      t3, 200
    li      a1, -10
    lw      t4, 4(s0)
    .insn   r 0x33, DIVU, 1, t5, t3, t4     # 5
    .insn   r 0x33, REMU, 1, t4, t3, t4     # 15
    sub     t2, t5, t4
    bne     t2, a1, finish

    # 0x83 写 x0 后以 x0 为除数，商为全 1。随后用 x0 作被乘数。
    li      a0, 0x83
    li      a1, -1
    .insn   r 0x33, MUL,  1, zero, t0, t1
    .insn   r 0x33, DIVU, 1, t2, t0, zero
    bne     t2, a1, finish
    .insn   r 0x33, DIV,  1, zero, t3, t0
    .insn   r 0x33, MUL,  1, t2, zero, t0
    bnez    t2, finish

    # 0x84 跳过错误路径的除法和写入，下一条乘法仍可正常启动。
    li      a0, 0x84
    li      t2, 0x1234
    beq     t1, t1, taken
    .insn   r 0x33, DIV, 1, t2, t3, t1
    sw      zero, 8(s0)
taken:
    .insn   r 0x33, MUL, 1, t4, t0, t1
    li      a1, 0x1234
    bne     t2, a1, finish
    lw      t5, 8(s0)
    bne     t4, t5, finish
    li      a1, -185
    bne     t4, a1, finish

    # 0x85 旧访存与独立乘法相邻，冻结期间须保留原访存的返回值。
    li      a0, 0x85
    lw      t2, 4(s0)
    .insn   r 0x33, MUL, 1, t4, t3, t1       # 200 * -5
    li      a1, -1000
    bne     t4, a1, finish
    bne     t2, t0, finish
    li      a0, 0x68000011
finish:
    sw      a0, 0(s0)
    .if MONITOR
    ret
    .else
    j       .
    .endif
