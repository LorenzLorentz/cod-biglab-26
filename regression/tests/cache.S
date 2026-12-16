    # 128 / 256 字节间距的代码段和 256 / 1024 字节间距的数据。
    # 同时覆盖 Lite 与 Full 的直接映射冲突和不冲突的对照情形。
    .option norvc
    .option norelax
    .text
    .globl _start
_start:
    li s0, 0x80400000
    li t4, 0x0200bff8
    lw s3, 0(t4)
    li t0, 0x1234abcd
    li t1, 0x80001234
    li t6, 0x77777777
    sw t0, 4(s0)
    sw t1, 260(s0)
    sw t6, 1028(s0)
    li s1, 32
    li s2, 0
    li a0, 1
loop:
    jal ra, func_a
    lw t2, 260(s0)
    bne t2, t1, done
    jal ra, func_b
    lw t3, 4(s0)
    bne t3, t0, done
    jal ra, func_c
    lw t3, 1028(s0)
    bne t3, t6, done
    lw t3, 1028(s0)
    bne t3, t6, done
    addi s1, s1, -1
    bnez s1, loop
    li a0, 2
    li t3, 384
    bne t3, s2, done
    lw t5, 0(t4)
    beq s3, t5, done
    # 预热循环，再连续写满八项写缓冲，检查回绕以及同地址更新。
    li s1, 12
    li s4, 0x80420000
burst:
    .irp off,0,4,8,12,16,20,24,28,32,36,40,44,48,52,56,60
    sw s1, \off(s4)
    .endr
    addi s1, s1, -1
    bnez s1, burst
    fence rw,rw
    li a0, 3
    li s1, 16
    li t3, 1
verify:
    lw t2, 0(s4)
    bne t2, t3, done
    addi s4, s4, 4
    addi s1, s1, -1
    bnez s1, verify
    li a0, 0x6800cafe
done:
    sw a0, 0(s0)
    j .
    .balign 256
func_a:
    addi s2, s2, 2
    ret
    .balign 128
func_b:
    addi s2, s2, 3
    ret
    .balign 128
func_c:
    addi s2, s2, 7
    ret
