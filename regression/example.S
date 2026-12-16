    .text
    .globl _start
_start:
    lui    x8, 0x80400
    addi   x5, x0, 17
    addi   x6, x0, 25
    .word  0x006283b3        # add x7, x5, x6。练习时按题目替换此行
    sw     x7, 0(x8)         # 紧接着用结果，检查旁路
    .if MONITOR
    ret                      # G 调用结束，回到监控程序
    .else
1:  beq    x0, x0, 1b        # 裸机停在此处
    .endif
