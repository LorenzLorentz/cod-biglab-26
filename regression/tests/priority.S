    # 同时置位 MTIP 和 MEIP 后再开放中断，验证外部优先、mret 重放及清除。
    .option arch, +zicsr
    .option norelax
    .text
    .globl _start
_start:
    li s0, 0x80400000
    li s1, 0
    li s2, 0x10000000
    li s3, 0x02004000
    li s4, 0x880
    li s5, 0
    la t0, handler
    csrw mtvec, t0
    csrw mie, s4
    sw zero, 0(s3)
    sw zero, 4(s3)
wait_all:
    csrr t0, mip
    bne t0, s4, wait_all
    csrsi mstatus, 8
    addi s5, s5, 1
    li t0, 2
    bne s1, t0, fail
    li t0, 1
    bne s5, t0, fail
    csrr t0, mip
    bnez t0, fail
    li s1, 0x68000009
    j done
handler:
    csrr t3, mcause
    bnez s1, timer
    li t4, 0x8000000b
    bne t3, t4, fail
    lbu t3, 0(s2)
    li t4, 0xa5
    bne t3, t4, fail
    addi s1, s1, 1
    mret
timer:
    li t4, 0x80000007
    bne t3, t4, fail
    li t4, -1
    sw t4, 4(s3)
    sw t4, 0(s3)
    addi s1, s1, 1
    mret
fail:
    li t0, 0xbad90000
    or s1, t0, s1
done:
    sw s1, 0(s0)
    j .
