    # 不用栈。先同时保留 x1..x31 的唯一值，再测试转发选择与写回。
    .option norvc
    .text
    .globl _start
_start:
    .irp n,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    addi x\n, zero, \n
    .endr
    # x31 作为基准，每次倒数，比较两边的物理寄存器编号相差很多。
    .irp n,30,29,28,27,26,25,24,23,22,21,20,19,18,17,16,15,14,13,12,11,10,9,8,7,6,5,4,3,2,1
    addi x31,x31,-1
    bne x31,x\n,bad_reg
    .endr
    addi x31,x31,-1
    bnez x31,bad_reg
    li s0,0x80400000
    li s1,1
    # 三条写同一个 rd，紧跟双源相关。EX/MEM 必须优先于 MEM/WB。
    li t0,-1
    li t0,17
    addi t0,t0,4
    add t1,t0,t0
    li t2,42
    bne t1,t2,done
    # 两个操作数分别依赖上条、上上条指令，正反两种顺序。
    li s1,2
    li t0,31
    li t1,11
    sub t3,t0,t1
    li t2,20
    bne t3,t2,done
    li s1,3
    li t0,31
    li t1,11
    sub t3,t1,t0
    li t2,-20
    bne t3,t2,done
    # 写回同拍读。随后检查 load -> rs1、rs2 及 store 数据依赖。
    li s1,4
    li t2,-75
    li t3,-21
    li t4,54
    sub t5,t2,t3
    add t6,t5,t4
    bnez t6,done
    li s1,5
    sw t3,8(s0)
    lw t0,8(s0)
    sub t0,t0,t4
    bne t0,t2,done
    li s1,6
    lw t1,8(s0)
    sub t1,t4,t1
    add t1,t1,t2
    bnez t1,done
    li s1,7
    lw t1,8(s0)
    sw t1,12(s0)
    lw t2,12(s0)
    bne t2,t3,done
    # 与 x0 的伪相关不应前递到任一源。
    li s1,8
    lw x0,8(s0)
    sub t0,zero,t3
    add t1,t3,zero
    add t0,t0,t1
    bnez t0,done
    li s1,0x6800000c
    j done
bad_reg:
    li s0,0x80400000
    li s1,0xbadc0000
    or s1,s1,x31
done:
    sw s1,0(s0)
    j .
