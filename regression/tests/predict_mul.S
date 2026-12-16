    # 同一 PC 先是跳转，后被改写为多周期指令。
    # 旧 BPU 目标仍可能命中，纠正下一条 PC 时本条 MUL 仍须完成。
    .option norelax
    .text
    .globl _start
_start:
    li s0, 0x80400000
    li t0, 2
    li t1, 3
    li t2, -1
    li s1, 0
site:
    j train
    li a0, 0x68000016
    li t4, 6
    beq t2, t4, finish
    mv a0, t2                     # 旧实现会给出 5（2+3）
finish:
    sw a0, 0(s0)
    j .
train:
    bnez s1, wrong_path
    li s1, 1
    lla t3, site
    li t4, 0x026283b3              # mul t2,t0,t1
    sw t4, 0(t3)
    .word 0x0000100f               # fence.i
    jr t3
wrong_path:
    li a0, 0xbad16001
    j finish
