# ULD.W / UST.W 的拆分访问。按本组实现，mtval 记录故障拍的对齐地址，
# UST.W 第二拍失败时，第一拍已完成的字节保留。检查异常返回后仍能正常读写。
# 预期 mcause 依次为 5,7,5,7,13,15,13,15。
    .option arch, +zicsr
    .option norelax
    .text
    .globl _start

    # 第 1..8 项依次核对陷阱及其现场。a0 的原值应在失败的读取后保持。
    .macro fault n, cause, effective, aligned
    li      s1, \n
    lla     s2, 1f
    li      s3, \cause
    li      s4, \aligned
    li      s5, 1
    li      t0, \effective
    mv      a0, s7
    .if     \cause >= 13
    csrw    mstatus, s8
    .endif
1:  .if     (\cause == 5) || (\cause == 13)
    .insn   i 0x7b, 0, a0, t0, 0
    .else
    .insn   s 0x7b, 2, s11, 0(t0)
    .endif
    bnez    s5, fail
    bne     a0, s7, bad_rd
    .endm

_start:
    li      s0, 0x80400000
    li      s5, 0
    li      s6, 0
    li      s7, 0xe3b1579d
    li      s8, 0x20000             # MPRV=1、MPP=U，只翻译数据访问
    li      s11, 0xa18be4c2
    lla     t0, handle
    csrw    mtvec, t0

    # 首拍物理访问错误。后一条 UST 的第二拍若误发，会写入程序首字。
    li      a1, 0x80000000
    lw      a2, 0(a1)
    fault   1, 5, 0x40000003, 0x40000000
    fault   2, 7, 0x7fffffff, 0x7ffffffc
    li      s1, 0x11
    lw      t0, 0(a1)
    bne     t0, a2, fail

    # 第二拍超出 ExtRAM 高端。失败的 ULD 保持目的寄存器，UST 只改有效的两字节。
    li      a1, 0x807ffffc
    li      a2, 0x44332211
    sw      a2, 0(a1)
    fence   rw,rw
    fault   3, 5, 0x807ffffe, 0x80800000
    li      s1, 0x12
    lw      t0, 0(a1)
    bne     t0, a2, fail
    fault   4, 7, 0x807ffffe, 0x80800000
    li      s1, 0x13
    fence   rw,rw
    li      t0, 0xe4c22211
    lw      t1, 0(a1)
    bne     t0, t1, fail

    # 0x00400000 起的相邻虚拟页分别映射到 BaseRAM 和 ExtRAM 的非相邻物理页。
    li      a1, 0x80020000
    li      a2, 0x80021000
    li      t0, 0x20008401          # 指向 0x80021000
    sw      t0, 4(a1)
    li      t0, 0x200100d7          # 页 0 -> 0x80040000，U+RW
    sw      t0, 0(a2)
    li      t0, 0x201018d7          # 页 1 -> 0x80406000，U+RW
    sw      t0, 4(a2)
    sw      zero, 8(a2)             # 页 2 无效
    li      t0, 0x20102053          # 页 3 -> 0x80408000，U+R
    sw      t0, 12(a2)
    li      s9, 0x80040ffc
    li      s10, 0x80406000
    li      a3, 0x44332211
    li      a4, 0x88776655
    sw      a3, 0(s9)
    sw      a4, 0(s10)
    li      a5, 0x80406ffc
    sw      a3, 0(a5)
    li      a6, 0x80408000
    sw      a4, 0(a6)
    fence   rw,rw
    li      t0, 0x80080020
    csrw    satp, t0
    sfence.vma

    # 正常跨页，确认第二拍重新翻译，物理两侧无关字节均保持。
    li      s1, 0x21
    li      t0, 0x00401000
    li      t1, 0x66554433
    csrw    mstatus, s8
    .insn   i 0x7b, 0, t2, t0, -2
    bne     t1, t2, fail
    .insn   s 0x7b, 2, s11, -2(t0)
    .insn   i 0x7b, 0, t2, t0, -2
    csrw    mstatus, zero
    li      s1, 0x22
    bne     t2, s11, fail
    li      s1, 0x23
    li      t0, 0xe4c22211
    lw      t1, 0(s9)
    bne     t0, t1, fail
    li      s1, 0x24
    li      t0, 0x8877a18b
    lw      t1, 0(s10)
    bne     t0, t1, fail

    # 首拍页故障。后一页已存在，检查处理程序收到的是首拍的地址。
    fault   5, 13, 0x00402ffd, 0x00402ffc
    fault   6, 15, 0x00402fff, 0x00402ffc
    li      s1, 0x31
    lw      t0, 0(a6)
    bne     t0, a4, fail

    # 第二拍页故障。对读，第一拍不写回。对写，第一拍只改最高一字节。
    fault   7, 13, 0x00401fff, 0x00402000
    li      s1, 0x32
    lw      t0, 0(a5)
    bne     t0, a3, fail
    fault   8, 15, 0x00401fff, 0x00402000
    fence   rw,rw
    li      s1, 0x33
    li      t0, 0xc2332211
    lw      t1, 0(a5)
    bne     t0, t1, fail

    # 修复页表后重试。映射 0x00402000 -> 0x80408000，检查新的两拍状态。
    li      s1, 0x34
    li      t0, 0x201020d7
    sw      t0, 8(a2)
    sfence.vma
    li      t0, 0x00402000
    li      t1, 0x776655c2
    csrw    mstatus, s8
    .insn   i 0x7b, 0, t2, t0, -1
    bne     t1, t2, fail
    .insn   s 0x7b, 2, s11, -1(t0)
    .insn   i 0x7b, 0, t2, t0, -1
    csrw    mstatus, zero
    csrw    satp, zero
    sfence.vma
    li      s1, 0x35
    bne     t2, s11, fail
    li      s1, 0x36
    li      t0, 0x88a18be4
    lw      t1, 0(a6)
    bne     t0, t1, fail
    li      s1, 0x37
    li      t0, 8
    bne     s6, t0, fail
    li      s1, 0x68000014
    j       finish

handle:
    beqz    s5, unexpected
    li      s5, 0
    csrr    t3, mcause
    bne     t3, s3, bad_cause
    csrr    t3, mepc
    bne     t3, s2, bad_pc
    csrr    t4, mtval
    bne     t4, s4, bad_addr
    addi    s6, s6, 1
    addi    t3, t3, 4
    csrw    mepc, t3
    li      t4, 0x1800              # 返回 M 模式，并清除 MPRV
    csrw    mstatus, t4
    mret
bad_cause:
    addi    s1, s1, 0x100
    j       fail
bad_pc:
    addi    s1, s1, 0x200
    j       fail
bad_addr:
    addi    s1, s1, 0x300
    j       fail
bad_rd:
    addi    s1, s1, 0x400
    j       fail
unexpected:
    addi    s1, s1, 0x500
fail:
    csrw    mstatus, zero
    li      t0, 0xbad14000
    or      s1, s1, t0
finish:
    sw      s1, 0(s0)
    j       .
