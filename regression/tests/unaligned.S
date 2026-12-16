# custom-3。ULD.W 为 I 型 funct3=0，UST.W 为 S 型 funct3=2。
# 0xbad13xxx：低 12 位为检查编号，ExtRAM 复测时增加 0x100。
    .option norvc
    .text
    .globl _start

    # 先按两个普通字构造小端窗口，随后以普通 lw 检查拆分写的每个字节。
    # 每组低位 0..5 表示首读、写后读、低字、高字、前哨兵、后哨兵。
    .macro window tag, lane, before, low, high
    sw      s3, 0(s2)
    sw      s4, 4(s2)
    li      s1, \tag
    li      t1, \before
    .insn   i 0x7b, 0, t0, s2, \lane
    bne     t0, t1, fail                 # ULD -> branch

    addi    s1, s1, 1
    addi    t2, s2, 4
    .insn   s 0x7b, 2, s5, (\lane-4)(t2)
    .insn   i 0x7b, 0, t0, s2, \lane
    xor     t1, t0, s5                   # ULD -> ALU
    bnez    t1, fail
    fence   rw,rw
    addi    s1, s1, 1
    li      t1, \low
    lw      t0, 0(s2)
    bne     t0, t1, fail
    addi    s1, s1, 1
    li      t1, \high
    lw      t0, 4(s2)
    bne     t0, t1, fail
    addi    s1, s1, 1
    lw      t0, -4(s2)
    bne     t0, s6, fail
    addi    s1, s1, 1
    lw      t0, 8(s2)
    bne     t0, s7, fail
    .endm

_start:
    li      s0, 0x80400000
    li      s2, 0x80012000
    li      s3, 0x44332211
    li      s4, 0x88776655
    li      s5, 0xa18be4c2
    li      s6, 0x5aa56699
    li      s7, 0xff00aa55
    li      s8, 0
repeat_ram:
    sw      s6, -4(s2)
    sw      s7, 8(s2)
    window  0x10, 0, 0x44332211, 0xa18be4c2, 0x88776655
    window  0x20, 1, 0x55443322, 0x8be4c211, 0x887766a1
    window  0x30, 2, 0x66554433, 0xe4c22211, 0x8877a18b
    window  0x40, 3, 0x77665544, 0xc2332211, 0x88a18be4

    # 12 位有符号立即数两端，rd=rs1，ULD 结果紧接着用作 UST 数据和地址。
    li      s1, 0x50
    addi    t0, s2, -2046
    .insn   s 0x7b, 2, s3, 2047(t0)       # s2 + 1
    li      t1, 2049
    add     t1, s2, t1
    .insn   i 0x7b, 0, t1, t1, -2048
    .insn   s 0x7b, 2, t1, 17(s2)
    .insn   i 0x7b, 0, t2, s2, 17
    bne     t2, s3, fail
    li      s1, 0x51
    addi    t0, s2, 20
    li      t1, 2067
    add     t1, s2, t1
    .insn   s 0x7b, 2, t0, -2048(t1)      # s2 + 19
    addi    t2, s2, -2028
    .insn   i 0x7b, 0, t3, t2, 2047
    .insn   i 0x7b, 0, t4, t3, -20
    lw      t5, 0(s2)
    bne     t4, t5, fail
    bne     t3, t0, fail

    li      s1, 0x52
    sw      s7, 24(s2)
    lw      t0, 24(s2)
    .insn   s 0x7b, 2, t0, 29(s2)        # lw -> UST.rs2
    .insn   i 0x7b, 0, t1, s2, 29
    sw      t1, 36(s2)                   # ULD -> sw
    lw      t2, 36(s2)
    bne     t2, s7, fail
    li      s1, 0x53
    sw      s2, 24(s2)
    lw      t0, 24(s2)
    .insn   i 0x7b, 0, t1, t0, 29        # lw -> ULD.rs1
    bne     t1, s7, fail
    .insn   i 0x7b, 0, zero, s2, 29
    addi    t3, zero, 0
    bnez    t3, fail
    li      s1, 0x54
    .insn   s 0x7b, 2, zero, 29(s2)
    .insn   i 0x7b, 0, t0, s2, 29
    bnez    t0, fail
    bnez    s8, boundary
    li      s8, 0x100
    li      s2, 0x80412000
    j       repeat_ram

boundary:
    # 最后一个 BaseRAM 字和第一个 ExtRAM 字。只初始化 ExtRAM 的低三字节，
    # 给测试台留出最高字节，程序结束时再完整写入结果。
    li      s8, 0
    li      s1, 0x201
    sw      s3, -4(s0)
    sh      s4, 0(s0)
    li      t0, 0x77
    sb      t0, 2(s0)
    fence   rw,rw
    li      t0, 0x77665544
    .insn   i 0x7b, 0, t1, s0, -1
    bne     t1, t0, fail
    li      s1, 0x202
    .insn   s 0x7b, 2, s5, -1(s0)
    fence   rw,rw
    li      t0, 0xc2332211
    lw      t1, -4(s0)
    bne     t1, t0, fail
    li      s1, 0x203
    li      t0, 0x8be4
    lhu     t1, 0(s0)
    bne     t1, t0, fail
    li      s1, 0x204
    lbu     t1, 2(s0)
    li      t0, 0xa1
    bne     t1, t0, fail
    li      s1, 0x68000013
    j       finish
fail:
    li      t0, 0xbad13000
    or      s1, s1, s8
    or      s1, s1, t0
finish:
    sw      s1, 0(s0)
    j       .
