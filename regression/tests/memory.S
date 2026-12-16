    # 基址含偏移。两块 SRAM 均检查所有字节通道、半字与符号扩展。
    .option norvc
    .text
    .globl _start
    .macro expect op, off, value, number
    li s1, \number
    \op t1, \off(s2)
    li t2, \value
    bne t1, t2, fail
    .endm
_start:
    li s0, 0x80400000
    li s2, 0x803ffffc
    li s3, 0
again:
    li t0, -1
    sw t0, -4(s2)
    lw t1, -4(s2)
    li t0, 0xffffff80
    sb t0, -4(s2)
    li t0, 0x1234
    sb t0, -3(s2)
    li t0, -128
    sb t0, -2(s2)
    li t0, -1
    sb t0, -1(s2)
    expect lw, -4, 0xff803480, 1
    expect lb, -4, -128, 2
    expect lbu,-4, 128, 3
    expect lb, -3, 52, 4
    expect lbu,-3, 52, 5
    expect lb, -2, -128, 6
    expect lbu,-2, 128, 7
    expect lb, -1, -1, 8
    expect lbu,-1, 255, 9
    expect lh, -4, 0x3480, 10
    expect lhu,-4, 0x3480, 11
    expect lh, -2, -128, 12
    expect lhu,-2, 0xff80, 13
    li t0, 0xfeed8000
    sh t0, -4(s2)
    li t0, 0x7fff
    sh t0, -2(s2)
    expect lh, -4, -32768, 14
    expect lhu,-4, 32768, 15
    expect lh, -2, 32767, 16
    expect lw, -4, 0x7fff8000, 17
    # SRAM 最高字和 -2048 偏移，写后读取并立即将结果作为地址再访存。
    sw s2, -2048(s2)
    sw t0, 0(s2)
    lw t1, -2048(s2)
    lw t2, 0(t1)
    li s1, 18
    bne t0, t2, fail
    fence rw,rw
    bnez s3, done
    li s2, 0x807ffffc
    li s3, 0x100
    j again
done:
    li s1, 0x68000008
    j finish
fail:
    li t0, 0xbad80000
    or s1, s1, t0
    or s1, s1, s3
finish:
    sw s1, 0(s0)
    j .
