# 从 BaseRAM 0x80000000 启动。串口使用板上配置的 115200 波特率。
# 中断负责接收，前台按顺序回显。整个程序保留 t3～t5 给中断处理程序。
    .equ UART_BASE, 0x10000000
    .equ UART_STATUS, 5
    .equ UART_TX_READY, 0x20
    .equ RX_SIZE, 16

    .section .text.start
    .globl _start
_start:
    li s0, UART_BASE
    la s1, rx_buffer
    li s2, 0  # 写位置，由中断更新
    li s3, 0  # 读位置，由前台更新
    la t0, trap_handler
    csrw mtvec, t0
    li t0, 1 << 11
    csrw mie, t0  # MEIE
    csrsi mstatus, 8  # MIE

foreground:
    beq s2, s3, foreground
    lb t0, UART_STATUS(s0)
    andi t0, t0, UART_TX_READY
    beqz t0, foreground
    add t0, s1, s3
    lb t1, 0(t0)
    sb t1, 0(s0)
    addi t0, s3, 1
    andi s3, t0, RX_SIZE - 1
    j foreground

    .balign 4
trap_handler:
    csrr t3, mcause
    li t4, 0x8000000b  # 机器外部中断
    bne t3, t4, unexpected_trap
    lb t3, 0(s0)  # 读 DATA，同时清除接收请求
    addi t4, s2, 1
    andi t4, t4, RX_SIZE - 1
    beq t4, s3, rx_done  # 队列已有 15 字节时丢弃本次新字节
    add t5, s1, s2
    sb t3, 0(t5)
    mv s2, t4
rx_done:
    mret

unexpected_trap:
    j unexpected_trap

    .section .bss
rx_buffer:
    .space RX_SIZE
