    # 裸机入口 0x80000000。结果写至 0x80400000。
    # 成功为 0x68000001，失败为各行第一列的十六进制编号。
    # t0=x5、t1=x6、t2=x7，a0 保存编号，a1 保存期望值。
    .option norvc
    .option norelax
    .text
    .globl _start

    # 保持被测指令与比较相邻，同时检查结果前递。
    .macro rr id, op, lhs, rhs, want, dst=t2
    li      a0, \id
    li      a1, \want
    li      t0, \lhs
    li      t1, \rhs
    \op     \dst, t0, t1
    bne     \dst, a1, finish
    .endm

    .macro ri id, op, lhs, imm, want, dst=t2
    li      a0, \id
    li      a1, \want
    li      t0, \lhs
    \op     \dst, t0, \imm
    bne     \dst, a1, finish
    .endm

    .macro ext id, encoding, lhs, rhs, want, dst=t2
    li      a0, \id
    li      a1, \want
    li      t0, \lhs
    li      t1, \rhs
    .word   \encoding
    bne     \dst, a1, finish
    .endm

    # 用链接时的标签地址和偏移计算期望值，可发现误用 PC+4。
    .macro pc_test id, upper, offset
    li      a0, \id
    lui     a1, %hi(1f + \offset)
    addi    a1, a1, %lo(1f + \offset)
1:  auipc   t2, \upper
    bne     t2, a1, finish
    .endm

_start:
    lui     s0, 0x80400

    # LUI 用移位结果作参照，覆盖高位、低 12 位清零和全零。
    li      a0, 0x01
    li      a1, 1
    slli    a1, a1, 31
    lui     t2, 0x80000
    bne     t2, a1, finish
    li      a0, 0x02
    li      a1, -1
    slli    a1, a1, 12
    lui     t2, 0xfffff
    bne     t2, a1, finish
    li      a0, 0x03
    lui     t2, 0
    bne     t2, zero, finish
    pc_test 0x04, 0,       0
    pc_test 0x05, 0x12345, 0x12345000
    pc_test 0x06, 0xfffff, -4096
    pc_test 0x07, 0x80000, -0x80000000

    # 加减法按 32 位回绕。末列 t0/t1 分别指定 rd=rs1/rs2。
    rr      0x10, add,   0x7fffffff, 1,          0x80000000, t0
    rr      0x11, add,   0xffffffff, 1,          0,          t1
    rr      0x12, add,   0x80000000, 0x80000000, 0
    rr      0x13, add,   -123456,    56789,      -66667
    rr      0x14, sub,   0x80000000, 1,          0x7fffffff, t1
    rr      0x15, sub,   0,          1,          -1,         t0
    rr      0x16, sub,   0x7fffffff, -1,         0x80000000
    rr      0x17, sub,   -7,         -7,         0
    ri      0x18, addi,  0x1000,     -2048,      0x800,      t0
    ri      0x19, addi,  0x1000,     2047,       0x17ff
    ri      0x1a, addi,  0x80000000, -1,         0x7fffffff
    ri      0x1b, addi,  -1,         1,          0

    # 交错掩码与立即数的符号扩展。
    rr      0x20, and,   0x89abcdef, 0x0ff00f0f, 0x09a00d0f, t1
    rr      0x21, or,    0x89abcdef, 0x0ff00f0f, 0x8ffbcfef, t0
    rr      0x22, xor,   0x89abcdef, 0x0ff00f0f, 0x865bc2e0
    rr      0x23, xor,   0xdeadbeef, 0xdeadbeef, 0,          t1
    ri      0x24, andi,  0x89abcdef, -2048,      0x89abc800, t0
    ri      0x25, andi,  0x89abcdef, 2047,       0x5ef
    ri      0x26, ori,   0x89abcdef, -2048,      0xfffffdef
    ri      0x27, ori,   0x89abcdef, 2047,       0x89abcfff, t0

    # 相同位型做有符号和无符号比较，逐项覆盖小于、相等和大于。
    rr      0x30, slt,   0x80000000, 0x7fffffff, 1,          t1
    rr      0x31, slt,   0x7fffffff, 0x80000000, 0
    rr      0x32, slt,   -1,         -1,         0
    rr      0x33, slt,   -2,         -1,         1
    rr      0x34, sltu,  0x80000000, 0x7fffffff, 0,          t0
    rr      0x35, sltu,  0x7fffffff, 0x80000000, 1
    rr      0x36, sltu,  -1,         -1,         0
    rr      0x37, sltu,  0,          -1,         1
    ri      0x38, slti,  -2049,      -2048,      1,          t0
    ri      0x39, slti,  -2048,      -2048,      0
    ri      0x3a, slti,  0,          -1,         0
    ri      0x3b, slti,  0x80000000, 2047,       1
    # SLTIU 先把 12 位立即数符号扩展，再做无符号比较。
    ri      0x3c, sltiu, 0x80000000, -1,         1
    ri      0x3d, sltiu, 0xfffff800, -2048,      0
    ri      0x3e, sltiu, 0xfffff7ff, -2048,      1,          t0
    ri      0x3f, sltiu, 0xffffffff, 2047,       0

    # 寄存器移位量只看低 5 位，特测 32、36 和 0xffffffff。
    rr      0x40, sll,   0x89abcdef, 0,          0x89abcdef
    rr      0x41, sll,   1,          31,         0x80000000, t1
    rr      0x42, sll,   0x89abcdef, 32,         0x89abcdef
    rr      0x43, sll,   0x89abcdef, 36,         0x9abcdef0, t0
    rr      0x44, srl,   0x89abcdef, 0,          0x89abcdef
    rr      0x45, srl,   0x80000000, 31,         1
    rr      0x46, srl,   0x89abcdef, 36,         0x089abcde, t0
    rr      0x47, srl,   0x89abcdef, -1,         1,          t1
    rr      0x48, sra,   0x89abcdef, 0,          0x89abcdef
    rr      0x49, sra,   0x80000000, 31,         -1,         t1
    rr      0x4a, sra,   0x89abcdef, 36,         0xf89abcde, t0
    rr      0x4b, sra,   0x7fffffff, -1,         0
    ri      0x50, slli,  0x89abcdef, 0,          0x89abcdef
    ri      0x51, slli,  0x89abcdef, 4,          0x9abcdef0, t0
    ri      0x52, slli,  0x80000001, 31,         0x80000000
    ri      0x53, srli,  0x89abcdef, 0,          0x89abcdef
    ri      0x54, srli,  0x89abcdef, 4,          0x089abcde, t0
    ri      0x55, srli,  0x80000000, 31,         1
    ri      0x56, srai,  0x89abcdef, 0,          0x89abcdef
    ri      0x57, srai,  0x89abcdef, 4,          0xf89abcde, t0
    ri      0x58, srai,  0x80000000, 31,         -1
    ri      0x59, srai,  0x7fffffff, 31,         0

    # 组内三条 B 扩展。机器码固定源寄存器为 x5 和 x6，CLZ 仅读 x5。
    ext     0x60, 0x4062f3b3, 0x89abcdef, 0x0ff00f0f, 0x800bc0e0     # ANDN x7
    ext     0x61, 0x4062f2b3, -1,         0x55555555, 0xaaaaaaaa, t0 # ANDN x5
    ext     0x62, 0x4062f333, 0x12345678, -1,         0,          t1 # ANDN x6
    ext     0x63, 0x4062c3b3, 0x89abcdef, 0x0ff00f0f, 0x79a43d1f     # XNOR x7
    ext     0x64, 0x4062c2b3, 0x12345678, 0x12345678, -1,         t0 # XNOR x5
    ext     0x65, 0x4062c333, 0xaaaaaaaa, 0x55555555, 0,          t1 # XNOR x6
    ext     0x66, 0x60029393, 0,          0,          32              # CLZ x7
    ext     0x67, 0x60029293, 0x00ffffff, 0,          8,          t0 # CLZ x5
    ext     0x68, 0x60029393, -1,         0,          0               # CLZ x7

    # CLZ 对所有单一置位的位置逐位扫描，失败编号为 0x100 + 置位下标。
    li      t0, 1
    li      a0, 0x100
    li      a1, 31
clz_loop:
    .word   0x60029393             # CLZ x7, x5
    bne     t2, a1, finish
    slli    t0, t0, 1
    addi    a1, a1, -1
    addi    a0, a0, 1
    bnez    t0, clz_loop

    # x0 写后立即作为两路源使用，另用预存零值检查写回。
    li      t0, 27
    sub     t3, t0, t0
    li      a0, 0x70
    addi    zero, zero, -1
    add     t2, zero, t0
    bne     t2, t0, finish
    li      a0, 0x71
    add     zero, t0, t0
    sub     t2, t0, zero
    bne     t2, t0, finish
    li      a0, 0x72
    lui     zero, 0xfffff
    bne     zero, t3, finish
    li      a0, 0x73
    .word   0x60029013             # CLZ x0, x5
    addi    t2, zero, 0
    bne     t2, t3, finish
    bne     zero, t3, finish

    li      a0, 0x68000001
finish:
    sw      a0, 0(s0)
    j       .
