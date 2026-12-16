    .option norvc
    .option norelax
    .text
    .globl _start
_start:
    mv      s2, ra
    lui     s0, 0x80400
    li      s1, 0x51a745c1
    sw      s1, 4(s0)          # guard word, wrong-path store would clear it
    li      s3, 1
    lla     t1, after_jal
    jal     t0, jal_target
after_jal:
    sw      zero, 4(s0)
    .word   0xffffffff
jal_target:
    bne     t0, t1, fail        # link must be PC + 4
    lw      t2, 4(s0)
    bne     t2, s1, fail

    li      s3, 2
    lla     t0, jr_target
    lla     t1, after_jr
    mv      t3, t0
    ori     t0, t0, 1
    jalr    t0, 0(t0)          # rd == rs1, odd source from immediately preceding op
after_jr:
    .word   0xffffffff
    sw      zero, 4(s0)
jr_target:
    auipc   t2, 0              # also check actual PC, even if fetch ignores PC[0]
    bne     t2, t3, fail
    bne     t0, t1, fail

    li      s3, 3
    lla     t3, load_jr_target
    addi    t1, t3, 3
    sw      t1, 12(s0)
    lw      t4, 12(s0)
    jalr    zero, -2(t4)       # dependent load -> JALR, odd after addition
    sw      zero, 4(s0)
    .word   0xffffffff
load_jr_target:
    auipc   t2, 0
    bne     t2, t3, fail
    lw      t2, 4(s0)
    bne     t2, s1, fail

    li      s3, 4
    li      t0, 0xaa
    li      t1, -128
    li      t2, -511
    sw      zero, 8(s0)
    sb      t0, 8(s0)
    sb      t1, 9(s0)
    sh      t2, 10(s0)
    lw      t3, 8(s0)
    li      t4, 0xfe0180aa
    bne     t3, t4, fail
    li      t4, -86
    lb      t3, 8(s0)
    bne     t3, t4, fail
    li      t4, 128
    lbu     t3, 9(s0)
    bne     t3, t4, fail
    lh      t3, 10(s0)
    bne     t3, t2, fail
    li      t4, 0x80aa
    lhu     t3, 8(s0)
    bne     t3, t4, fail

    li      s3, 5
    li      t0, -1
    li      t1, 0x80
    li      t2, 0x7f
    li      t4, 0x7f80ffff
    sh      t0, 8(s0)
    sb      t1, 10(s0)
    sb      t2, 11(s0)
    lw      t3, 8(s0)
    beq     t3, t4, 1f
    .word   0xffffffff
    sw      zero, 4(s0)
1:
    lb      t3, 10(s0)
    bge     t3, zero, fail
    lb      t3, 10(s0)
    bltu    t3, t4, fail
    lb      t3, 10(s0)
    blt     t3, zero, 2f
    sw      zero, 4(s0)
    .word   0xffffffff
2:
    lb      t3, 10(s0)
    bgeu    t3, t4, 3f
    .word   0xffffffff
    sw      zero, 4(s0)
3:
    lw      zero, 8(s0)
    addi    zero, zero, 5
    bne     zero, zero, fail
    addi    t3, zero, 0
    bnez    t3, fail
    lw      t3, 4(s0)
    bne     t3, s1, fail

    li      s3, 6
    lui     s4, 0x80012
    lui     s5, 0x80412
    li      t0, 97
    li      t3, 0
loop:
    sw      t0, 0(s4)
    lw      t1, 0(s4)
    sw      t1, 0(s5)          # load->store, same cache index in two SRAMs
    lw      t2, 0(s5)
    bne     t2, t0, fail
    lw      t4, 0(s4)
    add     t3, t3, t4
    addi    t0, t0, -1
    bnez    t0, loop
    li      t4, 4753
    bne     t3, t4, fail
    fence   rw, rw

    li      s3, 7
    lla     t0, patch
    jal     ra, patch
    li      t1, 1
    bne     a0, t1, fail
    li      t2, 0x02a00513     # addi a0,x0,42
    sw      t2, 0(t0)
    .word   0x0000100f         # fence.i
    jal     ra, patch
    li      t1, 42
    bne     a0, t1, fail

    li      s3, 8
    lla     t0, fallthrough
    li      t2, 0xff900513     # addi a0,x0,-7
    sw      t2, 0(t0)
    .word   0x0000100f         # fence.i; next instruction must be refetched
fallthrough:
    addi    a0, zero, 55
    li      t1, -7
    bne     a0, t1, fail
    lw      t3, 4(s0)
    bne     t3, s1, fail
    li      t0, 0x68c0de42
    j       done
    .word   0xffffffff
patch:
    addi    a0, zero, 1
    jalr    zero, 0(ra)
    .word   0xffffffff
fail:
    lui     t0, 0xdead0
    or      t0, t0, s3
done:
    sw      t0, 0(s0)
    .if MONITOR
    jalr    zero, 0(s2)
    .else
4:  beq     zero, zero, 4b
    .endif
