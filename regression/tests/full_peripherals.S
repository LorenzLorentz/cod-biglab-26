    .text
    .globl _start
_start:
    lui     s0, 0x20000          # NPU
    lui     s1, 0x30000          # video
    lui     s2, 0x80400          # ExtRAM result

    # NPU 的 A/B/C_BASE 是只写寄存器。用片内 LDTILE 置 DONE，再用 W1C 清零。
    # 四个 L0B 行置零，无需启动 DMA。
    lui     t0, 0x20001
    sw      zero, 0x200(t0)
    sw      zero, 0x204(t0)
    sw      zero, 0x208(t0)
    sw      zero, 0x20c(t0)
    li      t1, 1
    sw      t1, 0(s0)           # CMD.LDTILE
    li      t1, 2
    li      a0, -1
    li      t2, 64
wait_done:
    lw      t3, 4(s0)
    beq     t3, t1, clear_done   # STATUS.DONE=1，BUSY=0
    addi    t2, t2, -1
    bnez    t2, wait_done
    j       finish
clear_done:
    sw      t1, 4(s0)           # STATUS.DONE W1C
    lw      t2, 4(s0)
    li      a0, -2
    bnez    t2, finish

    # 视频模块保持复位后的禁用状态，仅核对 ID 及背景色寄存器。
    li      t1, 0x56494431
    lw      t2, 0(s1)
    li      a0, -3
    bne     t1, t2, finish
    li      t1, 0x168
    sw      t1, 0x24(s1)        # BG_COLOR 只存低八位
    lw      t2, 0x24(s1)
    sw      zero, 0x24(s1)
    slli    a0, t3, 8
    or      a0, a0, t2          # 预期 0x268 = STATUS 2 << 8 | BG_COLOR 0x68
finish:
    sw      a0, 0(s2)
    .if MONITOR
    ret
    .else
1:  j       1b
    .endif
