# 裸机启动 (BaseRAM 0x80000000, 栈在 BaseRAM 顶端)
    .section .text.start
    .globl _start
_start:
    li   sp, 0x80400000

    # 清零 .bss
    la   t0, __bss_start
    la   t1, __bss_end
1:
    bgeu t0, t1, 2f
    sw   zero, 0(t0)
    addi t0, t0, 4
    j    1b
2:
    call main
3:  j    3b
