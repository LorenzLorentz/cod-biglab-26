    # Lite 和 Full 均测试。保存和读取 mscratch，主动触发一次非法指令异常，并通过 MRET 继续。
    .option arch, +zicsr
    .text
    .global _start
_start:
    li s0, 0x80400000
    li t0, 0x12345678
    csrw mscratch, t0
    csrr t1, mscratch
    bne t0, t1, fail
    la t0, handler
    csrw mtvec, t0
    li s1, 0
illegal:
    .word 0xffffffff
    beqz s1, fail
    # 物理 0x80020000 的首个根页表项将 VA 0..4 MiB 映射到 ExtRAM。
    # MPRV=1、MPP=U 只改变数据访问，先后两次通过 VA 0x20 读取测试字。
    li t0, 0x80020000
    li t1, 0x201000d7
    sw t1, 0(t0)
    li t1, 0x13579bdf
    sw t1, 32(s0)
    fence rw,rw
    li t2, 0x80080020
    csrw satp, t2
    sfence.vma
    li t2, 0x20000
    csrw mstatus, t2
    lw t3, 32(zero)
    lw t4, 32(zero)
    csrw mstatus, zero
    csrw satp, zero
    bne t3, t1, fail
    bne t4, t1, fail
    li t5, 0x6832
    j done
handler:
    csrr t0, mcause
    li t1, 2
    bne t0, t1, fail
    csrr t0, mepc
    la t1, illegal
    bne t0, t1, fail
    addi t0, t0, 4
    csrw mepc, t0
    li s1, 1
    mret
fail:
    li t5, -1
done:
    sw t5, 0(s0)
    j .
