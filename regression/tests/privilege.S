# 从 0x80000000 进入 M 态。结果写到 0x80400000。
# 失败码低字节为小节号。额外的 0x100/200/300/400 表示
# mcause / mepc / mtval / mstatus 与预期不符，0x500 表示意外陷阱。
    .option arch, +zicsr
    .option norelax
    .text
    .globl _start

# 1: 标记触发指令，2: 标记返回地址。每次处理完成后清空 s7。
    .macro arm number, cause, value
    li s1, \number
    li s3, \cause
    li s4, \value
    la s2, 1f
    la s5, 2f
    li s7, 1
    .endm
    .macro resume
    j fail
2:  bnez s7, fail
    .endm

_start:
    li s0, 0x80400000
    li s7, 0
    li s1, 1
    la t0, handle
    csrw mtvec, t0
    csrr t1, mtvec
    bne t1, t0, fail
    csrr t1, misa
    li t0, 0x40100100
    bne t1, t0, fail
    csrr t1, mhartid
    bnez t1, fail

    # 六种 CSR 指令。rd 应得到修改前的值，x0 掩码只读。
    li s1, 2
    li t0, 0x12345678
    csrrw t1, mscratch, t0
    bnez t1, fail
    li t2, 7
    csrrs t1, mscratch, t2
    bne t1, t0, fail
    li s1, 3
    li t2, 0x7c
    csrrc t1, mscratch, t2
    li t0, 0x1234567f
    bne t1, t0, fail
    csrrwi t1, mscratch, 16
    li t0, 0x12345603
    bne t1, t0, fail
    li s1, 4
    csrrsi t1, mscratch, 7
    li t0, 16
    bne t1, t0, fail
    csrrci t1, mscratch, 3
    li t0, 23
    bne t1, t0, fail
    csrrsi t1, mscratch, 0
    csrrc t2, mscratch, zero
    li t0, 20
    bne t1, t0, fail
    bne t2, t0, fail
    csrr t1, mscratch
    bne t1, t0, fail

    li s1, 5
    li t0, -1
    csrw mepc, t0
    csrr t1, mepc
    li t2, -4
    bne t1, t2, fail
    csrw mie, t0
    csrr t1, mie
    li t2, 0x880
    bne t1, t2, fail
    csrw mie, zero
    csrw mstatus, t0
    csrr t1, mstatus
    li t2, 0xe1888
    bne t1, t2, fail
    csrwi mstatus, 8
    li s6, 0x1880          # MPP=M，MPIE=1，MIE=0

    arm 6, 2, 0xffffffff
1:  .word 0xffffffff
    resume
    csrr t1, mstatus
    li t2, 0x88            # MRET 恢复 MIE，MPP 清零
    bne t1, t2, fail
    arm 7, 3, 0
    mv s4, s2
1:  ebreak
    resume
    arm 8, 11, 0
1:  ecall
    resume

    # 写只读 CSR 和读不存在的 CSR 都应陷入，目的寄存器保持原值。
    li a0, 0x5432
    arm 9, 2, 0xf1401573
1:  csrrw a0, mhartid, zero
    resume
    arm 10, 2, 0x7ff02573
1:  csrrs a0, 0x7ff, zero
    resume
    li t0, 0x5432
    bne a0, t0, fail

    # 访存未对齐，异常不能把地址向下取整后继续操作。
    li a1, 0x12345678
    sw a1, 64(s0)
    arm 11, 4, 0x80400041
1:  lw a0, 65(s0)
    resume
    arm 12, 4, 0x80400043
1:  lh a0, 67(s0)
    resume
    arm 13, 6, 0x80400042
1:  sw zero, 66(s0)
    resume
    arm 14, 6, 0x80400041
1:  sh zero, 65(s0)
    resume
    lw t1, 64(s0)
    bne a1, t1, fail
    li t0, 0x5432
    bne a0, t0, fail
    arm 15, 0, 0x80001002
1:  jalr a0, 1(s4)
    resume
    bne a0, t0, fail       # 错误目标不能写链接地址

    # 0x40000000 在两种配置中均未映射。取指错误的 mepc 是目标 PC。
    arm 16, 5, 0x40000000
1:  lw a0, 0(s4)
    resume
    bne a0, t0, fail
    arm 17, 7, 0x40000000
1:  sw a1, 0(s4)
    resume
    arm 18, 1, 0x40000000
    mv s2, s4
1:  jr s4
    resume

    # MRET 进入 U，检查 MPRV 由硬件清零，U 态访问受限指令应交回 M。
    li s1, 19
    li s6, 0x80            # MPP=U，MPIE=1，MIE=0
    la t0, user
    csrw mepc, t0
    li t0, 0x20080
    csrw mstatus, t0
    mret
    j fail
user:
    arm 20, 2, 0x30002573
1:  csrr a0, mstatus
    resume
    li t0, 0x5432
    bne a0, t0, fail
    arm 21, 2, 0x12000073
1:  sfence.vma
    resume
    arm 22, 2, 0x30200073
1:  mret
    resume
    arm 23, 8, 0
1:  ecall
    resume
    csrr t1, mstatus
    li t2, 0x88
    bne t1, t2, fail
    li s1, 0x68000003
    j done

handle:
    beqz s7, unexpected
    li s7, 0
    csrr t3, mcause
    bne t3, s3, bad_cause
    csrr t3, mepc
    bne t3, s2, bad_pc
    csrr t3, mtval
    bne t3, s4, bad_value
    csrr t3, mstatus
    bne t3, s6, bad_status
    csrw mepc, s5
    li t3, 8
    bne s3, t3, return_from_trap
    li t3, 0x1800          # U 态 ECALL 完成，返回 M 态汇报
    csrs mstatus, t3
return_from_trap:
    mret
bad_cause:
    addi s1, s1, 0x100
    j fail
bad_pc:
    addi s1, s1, 0x200
    j fail
bad_value:
    addi s1, s1, 0x300
    j fail
bad_status:
    addi s1, s1, 0x400
    j fail
unexpected:
    addi s1, s1, 0x500
fail:
done:
    sw s1, 0(s0)
    j .
