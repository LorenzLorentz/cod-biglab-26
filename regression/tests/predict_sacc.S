    # 把跳转改写成 SACC。旧目标首条也是 SACC，须优先冲刷错误路径的依赖。
    .option norelax
    .text
    .globl _start
_start:
    li s0, 0x80400000
    li t0, 2
    li s1, 0
site:
    j train
    li a0, 0xbad17002
    bne t2, t0, finish
    .insn r 0x5b, 0, 0, t3, zero, zero   # acc 只应加一次
    li a0, 0xbad17003
    bne t3, t0, finish
    li a0, 0x68000017
finish:
    sw a0, 0(s0)
    j .
train:
    .insn r 0x5b, 0, 0, zero, s1, zero
    bnez s1, wrong_path
    li s1, 1
    lla t3, site
    li t4, 0x000283db              # sacc t2,t0
    sw t4, 0(t3)
    .word 0x0000100f               # fence.i
    jr t3
wrong_path:
    li a0, 0xbad17001
    j finish
