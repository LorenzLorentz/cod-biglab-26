    # custom-0 组合运算。0x80400000 写入 0x68000010 表示通过。
    # 失败值为 check 第一列或独立小节的 a0，位扫描按 0x1xx / 0x2xx 定位。
    .option norvc
    .option norelax
    .text
    .globl _start
    .equ ROTL,   0
    .equ ROTR,   1
    .equ MIN,    2
    .equ MAX,    3
    .equ MINU,   4
    .equ MAXU,   5
    .equ POPCNT, 6
    .equ BITREV, 7

    # sig_gen 仅用 opcode 和 funct3，故意变化 funct7 和一元操作的 rs2。
    # 让两条输入指令紧邻被测指令，再由紧接着的分支消费结果。
    .macro check id, op, a, b, want, dst=t2, f7=0
    li      a0, \id
    li      a1, \want
    li      t0, \a
    li      t1, \b
    .insn   r 0x0b, \op, \f7, \dst, t0, t1
    bne     \dst, a1, finish
    .endm

_start:
    lui     s0, 0x80400
    # ROTL / ROTR 只取 rs2 低 5 位。覆盖零移位、跨边界与 rd 重叠。
    check   0x01, ROTL,   0x89abcdef, 0,          0x89abcdef
    check   0x02, ROTL,   0x80000001, 1,          3,          t0
    check   0x03, ROTL,   0x89abcdef, 31,         0xc4d5e6f7, t1
    check   0x04, ROTL,   0x89abcdef, 32,         0x89abcdef
    check   0x05, ROTL,   0x89abcdef, 36,         0x9abcdef8, t2, 0x7f
    check   0x06, ROTL,   0x81234567, 13,         0x68acf024
    check   0x11, ROTR,   0x89abcdef, 0,          0x89abcdef
    check   0x12, ROTR,   0x80000001, 1,          0xc0000000, t1
    check   0x13, ROTR,   0x89abcdef, 31,         0x13579bdf, t0
    check   0x14, ROTR,   0x89abcdef, 32,         0x89abcdef
    check   0x15, ROTR,   0x89abcdef, -1,         0x13579bdf, t2, 0x55
    check   0x16, ROTR,   0x81234567, 13,         0x2b3c091a

    # 正负极值互换顺序，同号比较，同一位型换成无符号解释。
    check   0x20, MIN,    0x80000000, 0x7fffffff, 0x80000000
    check   0x21, MIN,    0x7fffffff, 0x80000000, 0x80000000, t0, 0x21
    check   0x22, MIN,    -7,         -4,         -7,         t1
    check   0x23, MIN,    42,         42,         42
    check   0x30, MAX,    0x80000000, 0x7fffffff, 0x7fffffff, t0
    check   0x31, MAX,    0x7fffffff, 0x80000000, 0x7fffffff, t1, 0x40
    check   0x32, MAX,    -7,         -4,         -4
    check   0x33, MAX,    -1,         -1,         -1
    check   0x40, MINU,   0x80000000, 0x7fffffff, 0x7fffffff, t0
    check   0x41, MINU,   0x7fffffff, 0x80000000, 0x7fffffff, t1, 0x01
    check   0x42, MINU,   -1,         0,          0
    check   0x43, MINU,   -7,         -7,         -7
    check   0x50, MAXU,   0x80000000, 0x7fffffff, 0x80000000, t1
    check   0x51, MAXU,   0x7fffffff, 0x80000000, 0x80000000, t0, 0x72
    check   0x52, MAXU,   0,          -1,         -1
    check   0x53, MAXU,   0,          0,          0

    # 不同的 rs2 与 funct7 对同一输入应产生相同结果。
    check   0x60, POPCNT, 0,          -1,         0
    check   0x61, POPCNT, -1,         0,          32,         t0
    check   0x62, POPCNT, 0x89abcdef, 0xaaaa5555, 20,         t1
    check   0x63, POPCNT, 0x89abcdef, -1,         20,         t2, 0x7f
    check   0x64, POPCNT, 0x80000005, 0,          3
    check   0x70, BITREV, 0,          -1,         0
    check   0x71, BITREV, -1,         0,          -1
    check   0x72, BITREV, 0x89abcdef, 0xaaaa5555, 0xf7b3d591, t0
    check   0x73, BITREV, 0x89abcdef, -1,         0xf7b3d591, t1, 0x7f
    check   0x74, BITREV, 0x81000004, 0,          0x20000081

    # 0x100+i 检查 BITREV(1<<i)，0x200+i 检查 POPCNT(1<<i)。
    li      t0, 1
    li      t1, 0x80000000
    li      t3, 0
    li      t4, 1
scan:
    addi    a0, t3, 0x100
    .insn   r 0x0b, BITREV, 0, t2, t0, zero
    bne     t2, t1, finish
    addi    a0, t3, 0x200
    .insn   r 0x0b, POPCNT, 0, t2, t0, zero
    bne     t2, t4, finish
    addi    t3, t3, 1
    slli    t0, t0, 1
    srli    t1, t1, 1
    bnez    t0, scan

    # 0x80 连续前递。rs2 决定第一次旋转，后续作为一元操作的无关字段。
    li      a0, 0x80
    li      a1, 0xc0000000
    li      t0, 0x80000001
    li      t1, 1
    .insn   r 0x0b, ROTL,   0, t0, t0, t1           # 3
    .insn   r 0x0b, BITREV, 0, t0, t0, t1           # 0xc0000000
    .insn   r 0x0b, POPCNT, 0, t2, t0, t0           # 2
    addi    t2, t2, -2
    bnez    t2, finish
    bne     t0, a1, finish

    # 0x81 load -> rs1，随后用结果做 store 数据。0x82 load -> rs2。
    li      a0, 0x81
    sw      t0, 4(s0)
    lw      t2, 4(s0)
    .insn   r 0x0b, ROTL, 0, t2, t2, t1             # 0x80000001
    sw      t2, 8(s0)
    lw      t3, 8(s0)
    li      a1, 0x80000001
    bne     t3, a1, finish
    li      a0, 0x82
    sw      t1, 12(s0)
    lw      t4, 12(s0)
    .insn   r 0x0b, ROTR, 0, t4, t3, t4
    bne     t4, t0, finish

    # 0x83 load 只匹配未用的 rs2，0x84 写 x0 后立即用它作源。
    li      a0, 0x83
    li      a1, 2
    lw      t4, 12(s0)
    .insn   r 0x0b, POPCNT, 0x7f, t2, t0, t4
    bne     t2, a1, finish
    li      a0, 0x84
    .insn   r 0x0b, BITREV, 0, zero, t0, t1
    .insn   r 0x0b, ROTL,   0, t2, t0, zero
    bne     t2, t0, finish
    .insn   r 0x0b, MAXU,   0, zero, t0, t1
    .insn   r 0x0b, POPCNT, 0, t2, zero, t1
    bnez    t2, finish

    # 0x85 冲刷错误路径上的运算与写入。
    li      a0, 0x85
    li      t2, 0x1234
    beq     t1, t1, taken
    .insn   r 0x0b, ROTL, 0, t2, t0, t1
    sw      zero, 8(s0)
taken:
    li      a1, 0x1234
    bne     t2, a1, finish
    lw      t2, 8(s0)
    bne     t2, t3, finish
    li      a0, 0x68000010
finish:
    sw      a0, 0(s0)
    .if MONITOR
    ret
    .else
    j       .
    .endif
