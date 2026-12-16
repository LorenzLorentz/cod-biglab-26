# Full 顶层。运行至首帧可见区第 3 行，仿真至少 700000 周期。
# 失败码 0xdead06xx。xx 为本文件各阶段注释对应的十六进制编号。
    .option norelax
    .text
    .globl _start
_start:
    li      s0, 0x20000000         # NPU
    li      s1, 0x30000000         # video
    li      s2, 0x80400000         # 测试结果
    li      s3, 0x80410000         # DMA 回写区
    li      s4, 0x80420000         # DMA 输入 A
    li      s5, 0x80602000         # FB1
    li      s6, 0xdead0600

    # A 含 -128 和 127，B 的第 2、3 行间插入一个填充字。
    li      t0, 0x04fd0201
    sw      t0, 0(s4)
    li      t0, 0xfb0607f8
    sw      t0, 4(s4)
    li      t0, 0x0500807f
    sw      t0, 8(s4)
    li      t0, 0x090100fe
    sw      t0, 12(s4)
    fence   iorw, iorw

    # 01：方向与目标不匹配，应同时置 DONE 和 ERR，不得启动总线传输。
    li      a0, 1
    li      t0, 1
    sw      t0, 0x38(s0)
    sw      t0, 0x3c(s0)
    lw      t1, 0x40(s0)
    li      t2, 6
    bne     t1, t2, fail

    # 02、03：ExtRAM -> L0A，4 个连续字。启动有效传输后 ERR 应清零。
    li      a0, 2
    sw      s4, 0x20(s0)
    sw      zero, 0x24(s0)
    li      t0, 3
    sw      t0, 0x28(s0)
    li      t0, 4
    sw      t0, 0x2c(s0)
    sw      t0, 0x30(s0)
    sw      zero, 0x38(s0)
    li      t0, 1
    sw      t0, 0x3c(s0)
    jal     ra, wait_dma

    # 04、05：BaseRAM -> L0B，2 组 × 2 字。组间源跨度 12，目的跨度 8。
    li      a0, 4
    lla     t0, mat_b
    sw      t0, 0x20(s0)
    li      t0, 0x1001
    sw      t0, 0x28(s0)
    li      t0, 0x000c0004
    sw      t0, 0x2c(s0)
    li      t0, 0x00080004
    sw      t0, 0x30(s0)
    li      t0, 2
    sw      t0, 0x38(s0)
    li      t0, 1
    sw      t0, 0x3c(s0)
    jal     ra, wait_dma

    # 06、07、08、09：分别提交 LDTILE 和 TMUL，读 STATUS，写 1 清除 DONE。
    li      a0, 6
    li      t0, 3
    sw      t0, 0x14(s0)           # M - 1
    li      t0, 1
    sw      t0, 0(s0)
    jal     ra, wait_core
    li      a0, 8
    li      t0, 2
    sw      t0, 0(s0)
    jal     ra, wait_core

    # 10..1f：逐个核对 L0C 的 16 个 int32 结果，同时填充回写区及前后哨兵。
    li      a0, 0x10
    li      t0, 0x20001400
    lla     t1, product
    mv      t2, s3
    li      s7, 0x5aa55aa5
    sw      s7, -4(s3)
    sw      s7, 64(s3)
verify_l0c:
    lw      t3, 0(t0)
    lw      t4, 0(t1)
    bne     t3, t4, fail
    sw      s7, 0(t2)
    addi    t0, t0, 4
    addi    t1, t1, 4
    addi    t2, t2, 4
    addi    a0, a0, 1
    li      t5, 0x20
    bltu    a0, t5, verify_l0c
    fence   iorw, iorw

    # 20..23：组命令累加得到 2*A*B，DMA 等待核心后将 4 行写回 ExtRAM。
    sw      zero, 0x20(s0)
    sw      s3, 0x24(s0)
    li      t0, 3
    sw      t0, 0x28(s0)
    li      t0, 16
    sw      t0, 0x2c(s0)
    sw      t0, 0x30(s0)
    li      t0, 13                 # DIR=1、TGT=C、ELEM16
    sw      t0, 0x38(s0)
    lw      t1, 0(s3)             # 预热 D-Cache，检测 DMA 覆盖后的可见性
    bne     t1, s7, fail
    li      t0, 0x80000000
    li      t1, 3
    sw      t0, 0x18(s0)           # CMD_GROUP.ACC
    sw      t1, 0x3c(s0)           # WAIT_CORE | START
    li      a0, 0x21
    jal     ra, wait_dma
    fence   iorw, iorw
    li      a0, 0x23
    lw      t0, -4(s3)
    bne     t0, s7, fail
    lw      t0, 64(s3)
    bne     t0, s7, fail

    # 30..3f：从 CPU 读回，逐字核对 DMA 数据。
    li      a0, 0x30
    mv      t0, s3
    lla     t1, product
verify_c:
    lw      t2, 0(t0)
    lw      t3, 0(t1)
    slli    t3, t3, 1
    bne     t2, t3, fail
    addi    a0, a0, 1
    addi    t0, t0, 4
    addi    t1, t1, 4
    li      t4, 0x40
    bltu    a0, t4, verify_c

    # 40、41：核对视频 ID 和 BG_COLOR 的八位截断。
    li      t0, 0x56494431
    lw      t1, 0(s1)
    bne     t0, t1, fail
    li      a0, 0x41
    li      t0, 0x168
    sw      t0, 0x24(s1)
    lw      t1, 0x24(s1)
    li      t0, 0x68
    bne     t0, t1, fail

    # 帧缓冲前两行的每个像素为 (字节偏移 + 0xa5) 的低八位。
    # video_check.svh 独立检查 DMA 读取的地址、数据和实际 RGB332 输出。
    li      t0, 0
    li      t1, 1600
fill:
    addi    t2, t0, 0xa5
    add     t3, s5, t0
    sb      t2, 0(t3)
    addi    t0, t0, 1
    bltu    t0, t1, fill
    fence   iorw, iorw

    # 42..44：启动帧缓冲模式，申请切到 FB1，等待下一个可见区。
    li      a0, 0x42
    sw      s5, 0x14(s1)
    lw      t0, 0x14(s1)
    bne     t0, s5, fail
    li      t0, 1
    sw      t0, 0x0c(s1)           # ENABLE=1，TEST_MODE=0
    sw      t0, 0x08(s1)           # COMMIT
    li      a0, 0x43
    lw      t0, 4(s1)
    andi    t0, t0, 0xd           # ENABLE、PENDING、ACTIVE
    li      t1, 5
    bne     t0, t1, fail
    li      a0, 0x44
    li      t1, 200000
    li      t2, 0x19              # ENABLE、ACTIVE、READY，退出垂直消隐
wait_frame:
    lw      t0, 4(s1)
    andi    t0, t0, 0x1f
    beq     t0, t2, wait_line
    addi    t1, t1, -1
    bnez    t1, wait_frame
    j       fail
wait_line:
    li      a0, 0x45
    li      t2, 2
    li      t1, 4096
1:  lw      t0, 0x20(s1)
    bgeu    t0, t2, frame_done
    addi    t1, t1, -1
    bnez    t1, 1b
    j       fail
frame_done:
    li      a0, 0x46
    li      t0, 1
    lw      t1, 0x18(s1)
    bne     t0, t1, fail
    li      a0, 0x47
    lw      t1, 0x1c(s1)
    bne     t0, t1, fail
    li      a0, 0x48
    lw      t1, 0x28(s1)
    bnez    t1, fail
    sw      zero, 0x0c(s1)
    li      a0, 0x68000006
    j       finish

wait_dma:
    addi    t0, s0, 0x40
    j       wait_status
wait_core:
    addi    t0, s0, 4
wait_status:
    li      t1, 256
    li      t2, 2
1:  lw      t3, 0(t0)
    beq     t3, t2, clear_done
    addi    t1, t1, -1
    bnez    t1, 1b
    j       fail
clear_done:
    addi    a0, a0, 1
    sw      t2, 0(t0)
    lw      t3, 0(t0)
    bnez    t3, fail
    ret

fail:
    or      a0, a0, s6
finish:
    sw      a0, 0(s2)
    j       .

    .balign 4
mat_b:
    .word   0x0802f903, 0xf50af704, 0xabababab, 0x0f0e0df4, 0x0400ff02
product:
    .word   55, -68, -20, -43
    .word   -78, 76, 138, -71
    .word   -121, 258, -1026, 2444
    .word   0, 18, 10, 35
