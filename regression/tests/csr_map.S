    # cpu_csr.sv 中的固定读值、兼容占位、掩码与复位值。
    .option arch, +zicsr
    .text
    .globl _start
    .macro readback num, value
    li s1, \num
    csrr t0, \num
    li t1, \value
    bne t0, t1, done
    .endm
_start:
    li s0, 0x80400000
    .irp number,0x180,0x300,0x304,0x305,0x306,0x30a,0x310,0x31a,0x340,0x341,0x342,0x343,0x344,0xf11,0xf12,0xf13,0xf14,0xf15
    readback \number, 0
    .endr
    readback 0x301, 0x40100100
    li t2, -1
    .irp number,0x306,0x30a,0x310,0x31a,0x344,0x3a0,0x3af,0x3b0,0x3ef
    csrw \number, t2
    readback \number, 0
    .endr
    csrw misa, t2
    readback 0x301, 0x40100100
    csrw satp, t2
    readback 0x180, 0x803fffff
    csrw satp, zero
    li t3, 0x80000101
    csrw mtvec, t3
    csrw mtvec, t2
    readback 0x305, 0x80000101
    csrw mcause, t2
    csrw mtval, t3
    readback 0x342, -1
    readback 0x343, 0x80000101
    li s1, 0x6800000a
done:
    sw s1, 0(s0)
    j .
