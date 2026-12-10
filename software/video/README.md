# 视频降噪与播放

`video.c` 驱动 ThinPAD 的 VGA 双缓冲。每帧 800×600，每行 800 字节，从左到右、从上到下排列。每像素一个字节，高三位是红色，中三位是绿色，低两位是蓝色（RGB332）。一帧共 480000 字节，首地址按 4 字节对齐，整帧放在物理 SRAM 的 `[0x80000000, 0x80800000)` 内。应用分配缓冲时要避开程序、栈和其他素材。

## 在板上降噪并通过 VGA 播放

将视频一次性预装到 ExtRAM，接好 VGA 显示器。复位后，CPU 逐帧调用 NPU，把整段降噪结果写回 ExtRAM，再用图形库按输入帧的显示时长循环播放。播放时，VGA 控制器通过 DMA 从 SRAM 取像素。串口只用于可选的按键控制，板卡可以独立播放。

1. 按下文「VGA 播放示例」的编译命令生成 `demo.bin`。
2. 在电脑上运行下面的命令生成素材镜像。例如，400×300 可以同时保存 17 帧的原片与降噪结果。打包工具使用 FFmpeg 和 ffprobe，按原比例缩放并用黑边填充。
3. 将 `demo.bin` 写入 BaseRAM 偏移 0，将 `clip.bin` 写入 ExtRAM 偏移 0，然后复位。屏幕先显示测试图，整段算完后自动播放降噪版。
4. 需要对照时，通过 115200 串口发送小写 `n`，在原片和降噪版之间切换。发送 `1` 从头播放当前版本。重播与切换直接读取已存好的帧。

```sh
python3 software/video/prepare_vga.py input.mp4 clip.bin --size 400x300
```

| 板上滤波分辨率 | 同时保存原片和降噪结果的最大帧数 | VGA 输出 |
|---|---:|---|
| 100×75 | 279 | 800×600 |
| 200×150 | 69 | 800×600 |
| 400×300 | 17 | 800×600 |
| 800×600 | 4 | 800×600 |

小尺寸素材在提交显示前按最近邻放大。图形库在垂直消隐时翻页，屏幕按刷新周期呈现帧间隔；处理或显示跟不上时仍按顺序显示。VGA 提供视频画面。需要带音轨的 MP4 文件时，可使用下节的导出流程。

此模式的 ExtRAM 镜像从偏移 0 开始依次存放连续的 RGB332 原始帧、等长的结果区、每帧一个 32 位小端显示时长（10 MHz 计数）。最后 16 字节为 `DNS2`、宽、高、帧数。结果区在复位后由 NPU 应用填充，下一次复位会重新处理。

## 将输入视频导出为降噪 MP4

离线转换使用 ThinPAD 的 NPU 逐帧计算。电脑从文件解码，按顺序将 RGB332 帧发给板卡，收到每一帧的滤波结果后按原视频的时间戳编码成新文件。文件的播放速度由输入时间戳决定，计算耗时只影响导出需要等多久。输出保留输入的播放尺寸、帧数和可变帧间隔。板上只保存当前帧和时域历史，视频长度由电脑磁盘空间决定。

在仓库根目录编译离线固件。将 `offline.bin` 写到 **BaseRAM 偏移 0** 并复位 CPU。输入视频保留在电脑上。

```sh
out=/tmp/thinpad-video
mkdir -p "$out"
cc=${CC:-riscv64-unknown-elf-gcc}
objcopy=${OBJCOPY:-${cc%gcc}objcopy}
"$cc" -march=rv32i_zicsr -mabi=ilp32 -msmall-data-limit=0 -O2 -ffreestanding -nostdlib \
    -ffunction-sections -fdata-sections -Wl,--gc-sections -Isoftware/npu/bench \
    -T software/npu/bench/link.ld software/npu/bench/crt0.S software/video/offline.c \
    software/video/denoise.c software/npu/npu.c -lgcc -o "$out/offline.elf"
"$objcopy" -O binary "$out/offline.elf" "$out/offline.bin"
```

电脑需要 FFmpeg、ffprobe 和 Python 的 `pyserial`。把下例中的设备名替换为板卡串口。

```sh
python3 -m pip install pyserial
python3 software/video/offline.py input.mp4 denoised.mp4 --port /dev/ttyUSB0
```

程序使用首条视频轨。板上保留 RGB332 色深，支持最多 2073600 个像素、宽度最多 4096 的帧，包括 800×600 和 1920×1080。输出采用无损 RGB H.264 编码已经量化的滤波结果。AAC、MP3、ALAC、AC-3 和 E-AC-3 音轨直接复制，其他音轨转为 AAC。程序在输出目录暂存未压缩的 RGB24 视频，每帧约占 `宽 × 高 × 3` 字节。转换成功后生成指定的新 MP4 并清理临时文件；中断串口传输后，复位离线固件即可重新开始。

## VGA 播放示例

在仓库根目录编译。示例复用 NPU benchmark 的启动代码和链接脚本，用 `-msmall-data-limit=0` 把播放器状态放入启动时会清零的 `.bss`，CPU 复位后会从默认图片重新播放。

```sh
out=/tmp/thinpad-video
mkdir -p "$out"
cc=${CC:-riscv64-unknown-elf-gcc}
objcopy=${OBJCOPY:-${cc%gcc}objcopy}
"$cc" -march=rv32i_zicsr -mabi=ilp32 -msmall-data-limit=0 -O2 -ffunction-sections -fdata-sections -Wl,--gc-sections -nostdlib -nostartfiles -fno-builtin -fsigned-char \
    -Isoftware/npu/bench -T software/npu/bench/link.ld software/npu/bench/crt0.S \
    software/video/demo.c software/video/video.c software/video/denoise.c software/npu/npu.c -lgcc -o "$out/demo.elf"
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
dd if=/dev/zero of="$out/media.bin" bs=4096 seek=1023 count=1 conv=notrunc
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

## VGA 逐帧降噪预览

用 6 fps 的输入准备一段视频。例如，下面的命令取 20 秒，共 120 帧。把生成的 `demo.bin` 写到 BaseRAM 偏移 0，`clip.bin` 写到 ExtRAM 偏移 0，复位即从第 0 帧开始降噪播放。小写 `n` 切换原片和降噪，`1` 从头播放。两种操作都会丢弃正在制作的帧，并从新片段的首帧重新建立历史。

```sh
ffmpeg -i input.mp4 -t 20 -vf 'fps=6,format=rgb24,scale=100:75:force_original_aspect_ratio=decrease,pad=100:75:(ow-iw)/2:(oh-ih)/2' \
    -sws_dither none -pix_fmt rgb8 -f rawvideo "$out/clip.rgb"
python3 software/video/pack_clip.py --size 100x75 "$out/clip.rgb" "$out/clip.bin"
```

| RGB332 输入 | 每个 ExtRAM 镜像最多容纳 | VGA 显示 |
|---|---:|---|
| 100×75 | 559 帧 | 最近邻放大 8 倍到 800×600 |
| 200×150 | 139 帧 | 最近邻放大 4 倍到 800×600 |
| 800×600 | 8 帧 | 逐像素输出 |

打包工具只做帧数校验和镜像封装。连续裸帧从 ExtRAM 偏移 0 开始；最后 16 字节依次为四字节标识 `DNS1`、宽、高、帧数，三个数均为小端 uint32。使用上节的图片和双短片布局时，须清零这个标识；用该节命令生成的完整镜像已清零。旧布局按 `2` 或 `3` 选择原片，再按 `n` 开启原分辨率降噪。

播放器每次只向图形库领取一帧。在输入分辨率上完成滤波，再放大到空闲的 VGA 帧缓冲并提交。切镜、重新选片和循环回到开头均重建历史。下一帧耗时超过 1/6 秒时，屏幕延长显示上一帧，播放器仍按序处理每个输入帧。BaseRAM 为两张显示帧保留 960000 字节，为最大输入尺寸的历史保留 1920000 字节。片段长度只受 ExtRAM 输入容量限制。

### 阵列计算

采用运动自适应递归时域滤波，叠加两点水平空间平均。CPU 解包 RGB332、判断边缘和运动。NPU 通过 `npu_matmul_best` 为每个像素的三个通道计算加权和。输入按最多 64 个像素分块，矩阵形状为 `M×12` 乘 `12×4`。前三个输出是 RGB，DMA 将 INT32 结果写回 SRAM，CPU 完成舍入并保留 5 位小数的历史。播放器链接团队的 NPU 驱动，运行入口是 `software/video/demo.c`。

| 帧状态 | NPU 每个通道的计算，记当前像素为 C、右邻为 R、上一帧历史为 H |
|---|---|
| 首帧或切镜 | (C + R) / 2 |
| 重建历史后的第二帧 | (C + R + 2H) / 4 |
| 后续帧 | (C + R + 6H) / 8 |

右邻与当前任一通道相差超过 3 个色阶时，用当前像素代替右邻；行末同样处理。历史与当前任一通道相差超过 3 个色阶时，三个通道都采用当前像素。每隔 16 行、16 列采样一次；若超过半数采样点有通道相差超过 5 个色阶，整帧重新建立历史。阈值高于 RGB332 的量化噪声；调高更平滑，代价是慢速运动可能拖影。
