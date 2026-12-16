# Sv32 裸机自检。失败码低字节为小节号，另加 0x100/200/300/400
# 表示 mcause / mepc / mtval / MPP 不符，另加 0x500 表示意外陷阱。
    .option arch, +zicsr
    .option norelax
    .text
    .globl _start

# M 模式用 MPRV、MPP=U 发起数据访问。1: 为访存指令，2: 为返回点。
    .macro fault number, cause, va
    li s1, \number
    li s3, \cause
    li s4, \va
    la s2, 1f
    la s5, 2f
    li s7, 1
    csrw mstatus, s8
    .endm
    .macro resume
    j fail
2:  bnez s7, fail
    .endm

_start:
    li s0, 0x80400000
    li s1, 1
    li s7, 0
    li s8, 0x20000          # MPRV
    li s6, 0x1800           # M 态陷入，预期 MPP=M
    la t0, handle
    csrw mtvec, t0

    # 根表 0x80020000，二级表 0x80021000。只读写显式初始化的表项。
    li s9, 0x80020000
    li s10, 0x80021000
    li t0, 0x201000d7       # 0x00000000 -> 0x80400000，4 MiB，U+RW
    sw t0, 0(s9)
    li t0, 0x20008401       # 0x00400000 -> 二级页表
    sw t0, 4(s9)
    li t0, 0x201004d7       # 0x00800000，大页物理地址未对齐
    sw t0, 8(s9)
    li t0, 0x20008411       # 0x00c00000，非叶表项 U=1
    sw t0, 12(s9)
    sw zero, 16(s9)         # 0x01000000，根表项无效
    li t0, 0x10000001       # 0x01400000，二级表落在未映射总线地址
    sw t0, 20(s9)

    li t0, 0x201004d7       # 页 0 -> 0x80401000，U+RW
    sw t0, 0(s10)
    li t0, 0x20100853       # 页 1 -> 0x80402000，U+R
    sw t0, 4(s10)
    li t0, 0x20100c59       # 页 2 -> 0x80403000，U+X
    sw t0, 8(s10)
    li t0, 0x201010c7       # 页 3，缺 U
    sw t0, 12(s10)
    sw zero, 16(s10)        # 页 4，缺 V
    li t0, 0x201014d5       # 页 5，W=1 且 R=0
    sw t0, 20(s10)
    li t0, 0x20008401       # 页 6，最后一级仍然指向页表
    sw t0, 24(s10)
    li t0, 0x2010205b       # 页 8 -> 0x80408000，U+RX
    sw t0, 32(s10)

    li a1, 0x13579bdf
    sw a1, 32(s0)
    li a2, 0x2468ace0
    li t0, 0x80410000
    sw a2, 32(t0)
    li a3, 0x10203040
    li t0, 0x80401000
    sw a3, 32(t0)
    li a4, 0x55667788
    li t0, 0x80402000
    sw a4, 32(t0)
    sw zero, 36(t0)
    li a5, 0x76543210
    li t0, 0x80403000
    sw a5, 32(t0)
    fence rw, rw
    li t0, 0x80080020
    csrw satp, t0
    csrr t1, satp
    bne t0, t1, fail
    sfence.vma

    # 同一大页中不同 VPN[0] 需要保留各自偏移。
    li s1, 2
    csrw mstatus, s8
    lw t0, 32(zero)
    lw t1, 32(zero)
    bne t0, a1, fail
    bne t1, a1, fail
    li t0, 0x10000
    lw t1, 32(t0)
    bne t1, a2, fail

    # 先读只读页，再尝试写，覆盖 TLB 命中后的权限重查。
    li s1, 3
    li a0, 0x00400000
    lw t0, 32(a0)
    bne t0, a3, fail
    li t1, 0x00401000
    lw t0, 32(t1)
    bne t0, a4, fail
    fault 4, 15, 0x00401020
1:  sw zero, 0(s4)
    resume
    lw t0, 32(t1)
    bne t0, a4, fail

    # 先开 MXR 读取纯执行页，再关 MXR，同一物理行即使命中也要拒绝。
    li s1, 5
    li t0, 0xa0000
    csrw mstatus, t0
    li t1, 0x00402000
    lw t0, 32(t1)
    bne t0, a5, fail
    li a6, 0xace
    fault 6, 13, 0x00402020
1:  lw a6, 0(s4)
    resume
    fault 7, 13, 0x00403000
1:  lw a6, 0(s4)
    resume
    fault 8, 13, 0x00404000
1:  lw a6, 0(s4)
    resume
    fault 9, 15, 0x00405000
1:  sw a1, 0(s4)
    resume
    fault 10, 13, 0x00406000
1:  lw a6, 0(s4)
    resume
    fault 11, 13, 0x00800000
1:  lw a6, 0(s4)
    resume
    fault 12, 13, 0x00c00000
1:  lw a6, 0(s4)
    resume
    fault 13, 13, 0x01000000
1:  lw a6, 0(s4)
    resume
    fault 14, 5, 0x01400000
1:  lw a6, 0(s4)
    resume
    li t0, 0xace
    bne t0, a6, fail

    # 重新填入 D-TLB，然后改变原虚拟页映射，验证 SFENCE.VMA。
    li s1, 15
    lw t0, 32(a0)
    bne t0, a3, fail
    csrw mstatus, zero
    li t0, 0x201008d7        # 页 0 改为 0x80402000，U+RW
    sw t0, 0(s10)
    sfence.vma
    csrw mstatus, s8
    lw t0, 32(a0)
    bne t0, a4, fail
    csrw mstatus, zero

    # 在 M 态复制用户程序，进入 U 态后从虚拟页 8 取指。
    li s1, 16
    la t0, user_code
    la t1, user_end
    li t2, 0x80408000
copy:
    lw t3, 0(t0)
    sw t3, 0(t2)
    addi t0, t0, 4
    addi t2, t2, 4
    bne t0, t1, copy
    .word 0x0000100f         # FENCE.I
    li s6, 0                 # 预期 MPP=U
    li s2, 0x0040800c        # user_code 中的 ECALL
    li s3, 8
    li s4, 0
    la s5, user_done
    li s7, 1
    li t0, 0x00408000
    csrw mepc, t0
    mret
    j fail
user_done:
    bnez s7, fail
    li t0, 0x80402000
    lw t1, 36(t0)
    addi t2, a4, 1
    bne t1, t2, fail

    # 撤销同一页的执行权限，刷新后 I-TLB / I-cache 不能沿用旧权限。
    li s1, 17
    li t0, 0x20102053
    sw t0, 32(s10)
    sfence.vma
    li s2, 0x00408000
    li s3, 12
    mv s4, s2
    la s5, nx_done
    li s7, 1
    csrw mepc, s2
    mret
    j fail
nx_done:
    bnez s7, fail
    csrw satp, zero
    sfence.vma
    csrr t0, satp
    bnez t0, fail
    li s1, 0x68000004
    j done

user_code:
    lw t0, 32(a0)
    addi t0, t0, 1
    sw t0, 36(a0)
    ecall
    j .
user_end:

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
    li t4, 0x1800
    and t3, t3, t4
    bne t3, s6, bad_status
    csrs mstatus, t4         # 所有测试均返回 M 模式
    csrw mepc, s5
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
    csrw mstatus, zero       # 关闭 MPRV 后按物理地址报告
done:
    sw s1, 0(s0)
    j .
