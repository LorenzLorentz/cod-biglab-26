# 图片和视频播放

`video.c` 驱动 ThinPAD 的 VGA 双缓冲。每帧 800×600，每行 800 字节，从左到右、从上到下排列。每像素一个字节，高三位是红色，中三位是绿色，低两位是蓝色（RGB332）。一帧共 480000 字节，首地址按 4 字节对齐，整帧放在物理 SRAM 的 `[0x80000000, 0x80800000)` 内。应用分配缓冲时要避开程序、栈和其他素材。

## 运行示例

在仓库根目录编译。示例复用 NPU benchmark 的启动代码和链接脚本，用 `-msmall-data-limit=0` 把播放器状态放入启动时会清零的 `.bss`，CPU 复位后会从默认图片重新播放。

```sh
out=/tmp/thinpad-video
mkdir -p "$out"
cc=${CC:-riscv64-unknown-elf-gcc}
objcopy=${OBJCOPY:-${cc%gcc}objcopy}
"$cc" -march=rv32i_zicsr -mabi=ilp32 -msmall-data-limit=0 -O2 -nostdlib -nostartfiles -fno-builtin -fsigned-char \
    -Isoftware/npu/bench -T software/npu/bench/link.ld software/npu/bench/crt0.S \
    software/video/demo.c software/video/video.c software/video/denoise.c -lgcc -o "$out/demo.elf"
"$objcopy" -O binary "$out/demo.elf" "$out/demo.bin"
```

用 FFmpeg 把一张图片和两段至少半秒的视频转成裸帧。以下命令保留宽高比，空白处填黑。示例从每段视频取三帧。

```sh
fit='scale=800:600:force_original_aspect_ratio=decrease,pad=800:600:(ow-iw)/2:(oh-ih)/2'
ffmpeg -i picture.png -vf "$fit" -frames:v 1 -sws_dither none -pix_fmt rgb8 -f rawvideo "$out/picture.rgb"
for clip in a b; do
    ffmpeg -i "$clip.mp4" -vf "fps=6,$fit" -frames:v 3 -sws_dither none -pix_fmt rgb8 -f rawvideo "$out/$clip.rgb"
done
wc -c "$out/picture.rgb" "$out/a.rgb" "$out/b.rgb"
```

将 `demo.bin` 写到 BaseRAM 偏移 0，按下表预装 ExtRAM，然后复位 CPU。串口设置为 115200、8N1，直接发送单个数字键即可切换。上电默认显示图片，两段视频从第 0 帧开始循环，每帧保持 12 次刷新，约 6 帧/秒。

| 串口键 | 素材 | 字节数 | ExtRAM 偏移 | CPU 物理地址 |
|---|---|---:|---|---|
| `1` | `picture.rgb` | 480000 | `0x000000` | `0x80400000` |
| `2` | `a.rgb` | 1440000 | `0x080000` | `0x80480000` |
| `3` | `b.rgb` | 1440000 | `0x200000` | `0x80600000` |

也可以按同一布局打成一份 ExtRAM 镜像，从 ExtRAM 偏移 0 一次写入。

```sh
cp "$out/picture.rgb" "$out/media.bin"
dd if="$out/a.rgb" of="$out/media.bin" bs=4096 seek=128 conv=notrunc
dd if="$out/b.rgb" of="$out/media.bin" bs=4096 seek=512 conv=notrunc
```

## 接入去噪应用

调用一次 `video_init()`，用 `video_select(&src)` 选择素材。`count` 是帧数，`refreshes` 是每帧至少显示的刷新次数，两者都从 1 起。
`loop` 为 0 时停在末帧，为 1 时循环。单帧图片保持到下次切换。

- **直接播放**　将 `src.frames` 指向连续的 RGB332 帧，在前台循环中调用 `video_poll()`。
- **领取待处理帧**　处理模式只用 `video_next(&frame)` 取帧。返回 1 时保存整个 `frame`。
  `frame.index` 从 0 起，`frame.pixels` 指向输入。若由应用按索引读入或解码，将 `src.frames` 填 0，此时 `frame.pixels` 也为 0。
- **提交处理结果**　等 CPU 或 NPU 写完整帧，用保存的 `frame` 调用 `video_present(&frame, output)`。
  首帧会等到垂直消隐。之后返回 1 表示已提交，硬件在消隐时翻页。
- **切换素材**　处理中或播完后都可调用 `video_select(&new_src)`。成功时从第 0 帧开始，参数无效时返回 0 并继续原素材。
  切换后提交旧任务的结果会返回 0。硬件已接受的翻页仍会完成。
  为及时响应按键，可在 NPU 工作期间轮询输入，或将 CPU 处理拆成小段。
- **复用输出缓冲**　两个独立缓冲可以轮换。复用前先确认旧任务已停止写入，再检查 `video_in_use(output)`。
  返回 0 表示显示端已释放整个帧区间。旧任务仍在写时，新任务使用另一块空闲缓冲。

## 演示时域降噪

按 `2` 或 `3` 播放视频, 再按小写 `n` 在原片与降噪版之间切换. 第一次启用时, CPU 在播放原片的同时分块处理所选片段. 完成后从第 0 帧播放结果, 串口输出 `denoise ticks=0x........`. 该值是准备整段三帧素材的耗时, 单位为 10 MHz 的 mtime 计数, 除以 10000 得到毫秒. 在同一段视频上再次切换时复用结果. 处理中按 `1/2/3` 可立即选择其他素材. 单张图片和每段视频的首帧保持原样.

采用选择性递归时域滤波. 对同位置的 RGB332 像素, 若任一通道与历史值相差超过该通道的 1.5 个色阶, 三个通道均采用当前像素. 历史重置后的第一次混合对两帧取等权平均. 此后, 变化较小的像素按通道计算 `(3 × 历史 + 当前) / 4`. 历史保留 5 位小数, 写入显示缓冲时才舍入为 RGB332. 每隔 16 行、16 列采样比较相邻输入帧, 若超过一半的采样点发生明显变化, 就在整帧重置历史. 这种方法针对帧间随机噪声, 很慢的运动仍可能出现拖影. 算法参考原论文第 3.1 节的时域部分, 这里直接处理 RGB332 输入. [选择性递归时域滤波原文](https://telin.ugent.be/~sanja/Papers/VideoDenSPIE03.pdf)

输入仍按上表放在 ExtRAM. 两个输出帧由链接器放入 BaseRAM 的 `.bss`, 共 960000 字节. CPU 每次取同一位置的 128 个像素, 依次处理三帧, 仅需 384 字节的像素历史. 所有帧算完后才提交降噪结果, 循环播放沿用素材的刷新间隔. 可以用同一张图片生成每帧噪点不同的测试短片, 与带有移动边缘的视频分别对比:

```sh
ffmpeg -loop 1 -framerate 6 -i picture.png -vf "$fit,format=yuv444p,noise=alls=24:allf=t+u" \
    -frames:v 3 -sws_dither none -pix_fmt rgb8 -f rawvideo "$out/noisy.rgb"
```

将 `noisy.rgb` 作为素材 A 写入 ExtRAM 偏移 `0x080000`, 用 `2` 和 `n` 观察同一段素材在两种模式下的闪烁程度.
