    # 跨字访存使 EX 多停一拍。此时 WB 里还有比 id_ex 寄存器更新的值。
    # 失败时返回 0xbadf0000 + 小节号。只在末尾写结果地址。
    .option norelax
    .text
    .globl _start
_start:
    li s0, 0x80400000
    sw zero, 8(s0)
    sw zero, 12(s0)
    li s2, 42
    li s1, 1
    # 先用对齐的 ULD.W 做对照。
    li t1, 9
    li t1, 42
    .insn i 0x7b, 0, t0, s0, 8
    addi t2, t1, 0
    bne t2, s2, fail

    # 2：只把偏移改成 9，分两拍读。错误实现中 t2 变为 9。
    li s1, 2
    li t1, 9
    li t1, 42
    .insn i 0x7b, 0, t0, s0, 9
    addi t2, t1, 0
    bne t2, s2, fail

    # 3：跨字 UST.W 后第二个寄存器源也需要 WB 前递。
    li s1, 3
    li t1, 9
    li t1, 42
    .insn s 0x7b, 2, t1, 11(s0)
    add t2, zero, t1
    bne t2, s2, fail
    .insn i 0x7b, 0, t0, s0, 11
    bne t0, s2, fail

    # 4：组合扩展再交给 SACC。复位后的第一笔累加应读到 42。
    li s1, 4
    li t1, 9
    .insn r 0x0b, 0, 0, t1, s2, zero
    .insn i 0x7b, 0, t0, s0, 10
    .insn r 0x5b, 0, 0, t2, t1, zero
    bne t2, s2, fail
    .insn r 0x5b, 0, 0, t2, zero, zero
    bne t2, s2, fail

    # 5：MUL 紧跟跨字存储。写缓冲和 EX 必须各自只完成一次。
    li s1, 5
    li t3, 7
    li t4, 6
    .insn s 0x7b, 2, t3, 9(s0)
    .insn r 0x33, 0, 1, t5, t3, t4
    bne t5, s2, fail
    .insn i 0x7b, 0, t6, s0, 9
    bne t6, t3, fail

    # 6：跨字加载 -> 乘除 -> 组合 -> 跨字存储，直接消费每一级的结果。
    li s1, 6
    .insn i 0x7b, 0, t0, s0, 9
    .insn r 0x33, 0, 1, t2, t0, t4
    .insn r 0x33, 4, 1, t3, t2, t4
    .insn r 0x0b, 1, 0, t3, t3, zero
    .insn s 0x7b, 2, t3, 10(s0)
    .insn i 0x7b, 0, t0, s0, 10
    li t1, 7
    bne t0, t1, fail
    li a0, 0x68000015
    j done
fail:
    li a0, 0xbadf0000
    or a0, a0, s1
done:
    sw a0, 0(s0)
    j .
