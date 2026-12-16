# CLINT 与机器定时中断。失败码低字节为小节号。
# 另加 0x100/200/300/400/500 对应入口、mcause、mepc、mstatus/mtval、MTIP。
    .option arch, +zicsr
    .option norelax
    .text
    .globl _start

_start:
    li s0, 0x80400000
    li s1, 1
    li s2, 0                 # s2 为当前预期的中断入口编号
    li s3, 0                 # 返回次数
    li s4, 0x02004000        # mtimecmp
    li s5, 0x0200bff8        # mtime
    li s6, 0x80              # MTIE / MTIP
    la t0, direct
    csrw mtvec, t0
    csrw mie, zero
    csrw mstatus, zero

    # 复位比较器和字节选通。
    li t0, -1
    lw t1, 0(s4)
    bne t0, t1, fail
    lw t1, 4(s4)
    bne t0, t1, fail
    li s1, 2
    li t0, 0x11223344
    sw t0, 0(s4)
    li t0, 0x55
    sb t0, 1(s4)
    li t0, 0x6677
    sh t0, 2(s4)
    lw t0, 0(s4)
    li t1, 0x66775544
    bne t0, t1, fail
    lw t0, 4(s4)
    li t1, -1
    bne t0, t1, fail

    # 设置低半字到回绕点附近，等待 mtime 自增并向高半字进位。
    li s1, 3
    li t0, 0x12345678
    sw t0, 4(s5)
    lw t1, 4(s5)
    bne t0, t1, fail
    li t1, -64
    sw t1, 0(s5)
    li t2, 512
rollover:
    lw t1, 4(s5)
    bne t0, t1, rolled
    addi t2, t2, -1
    bnez t2, rollover
    j fail
rolled:
    addi t0, t0, 1
    bne t0, t1, fail
    lw t1, 0(s5)
    li t2, 1024
    bgeu t1, t2, fail
    sw zero, 4(s5)
    sw zero, 0(s5)

    # 定时器已到期。分别屏蔽 MTIE 或全局 MIE 时，MTIP 保持挂起。
    li s1, 4
    sw zero, 0(s4)
    sw zero, 4(s4)
    csrsi mstatus, 8
    csrr t0, mip
    and t0, t0, s6
    beqz t0, fail
    csrci mstatus, 8
    csrw mie, s6
    csrr t0, mip
    and t0, t0, s6
    beqz t0, fail

    # 直接入口。打开全局 MIE 后，下一条指令需在 MRET 后恰好执行一次。
    li s1, 5
    li s2, 1
    li s7, 0x1880
    li a0, 0
    la s8, direct_resume
    addi s9, s8, 4
    csrsi mstatus, 8
direct_resume:
    addi a0, a0, 1
    li t0, 1
    bne s3, t0, fail
    bne a0, t0, fail
    csrr t0, mstatus
    li t1, 0x88
    bne t0, t1, fail

    # 向量入口。比较器设到未来，等待硬件计时触发。
    li s1, 6
    la t0, vectors
    ori t0, t0, 1
    csrw mtvec, t0
    csrr t1, mtvec
    bne t0, t1, fail
    li s2, 2
    la s8, wait_start
    la s9, wait_end
    li a1, 4096
    lw t0, 0(s5)
    addi a2, t0, 256
    sw a2, 0(s4)
    sw zero, 4(s4)
wait_start:
    beqz s2, wait_end
    addi a1, a1, -1
    bnez a1, wait_start
    j fail
wait_end:
    li t0, 2
    bne s3, t0, fail
    lw t0, 0(s5)
    bltu t0, a2, fail

    # MIE=0 时，从 M 返回 U 后依然可以接收高特权级的已挂起中断。
    li s1, 7
    csrw mstatus, zero
    li s2, 2
    li s7, 0                 # 来自 U，陷入时 MPP=U 且 MPIE=0
    la s8, from_user
    addi s9, s8, 4
    csrw mepc, s8
    sw zero, 0(s4)
    sw zero, 4(s4)
    mret
    j fail
from_user:
    li t0, 3
    bne s3, t0, fail
    csrr t0, mstatus
    li t1, 0x80
    bne t0, t1, fail
    csrw mie, zero
    li s1, 0x68000005
    j done

    .balign 64
vectors:
    .rept 7
    j bad_entry
    .endr
    j vectored                # BASE + 4 * 7
direct:
    li t0, 1
    bne s2, t0, bad_entry
    j handle
vectored:
    li t0, 2
    bne s2, t0, bad_entry
handle:
    li s2, 0
    csrr t0, mcause
    li t1, 0x80000007
    bne t0, t1, bad_cause
    csrr t0, mepc
    bltu t0, s8, bad_pc
    bgeu t0, s9, bad_pc
    csrr t0, mstatus
    bne t0, s7, bad_status
    csrr t0, mtval
    bnez t0, bad_status
    csrr t0, mip
    and t0, t0, s6
    beqz t0, bad_pending
    li t0, -1
    sw t0, 4(s4)             # 推迟比较时刻，撤销 MTIP
    csrr t0, mip
    and t0, t0, s6
    bnez t0, bad_pending
    li t0, 0x1800
    csrs mstatus, t0         # 返回 M 模式汇报
    addi s3, s3, 1
    mret

bad_entry:
    addi s1, s1, 0x100
    j fail
bad_cause:
    addi s1, s1, 0x200
    j fail
bad_pc:
    addi s1, s1, 0x300
    j fail
bad_status:
    addi s1, s1, 0x400
    j fail
bad_pending:
    addi s1, s1, 0x500
fail:
done:
    sw s1, 0(s0)
    j .
