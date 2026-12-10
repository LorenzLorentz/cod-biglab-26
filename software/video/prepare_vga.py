"""把视频封装为可在 ThinPAD 上离线降噪并播放的 ExtRAM 镜像."""

import argparse
from fractions import Fraction
import json
from pathlib import Path
import random
import struct
import subprocess

from pack_clip import FOOTER, RAM_BYTES

TICKS_PER_SECOND = 10_000_000


def frame_durations(source, count):
    data = subprocess.check_output([
        "ffprobe", "-v", "error", "-select_streams", "V:0", "-show_frames",
        "-show_entries", "stream=time_base,avg_frame_rate:frame=best_effort_timestamp,duration,pkt_duration",
        "-of", "json", source,
    ])
    media = json.loads(data)
    frames = media["frames"]
    if len(frames) != count:
        raise ValueError("解码帧数与时间戳数量不一致")
    stream = media["streams"][0]
    unit = Fraction(stream["time_base"])
    pts = [int(frame["best_effort_timestamp"]) for frame in frames]
    intervals = [(end - start) * unit for start, end in zip(pts, pts[1:])]
    last = frames[-1]
    tail = int(last.get("duration") or last.get("pkt_duration") or 0)
    if tail > 0:
        intervals.append(tail * unit)
    elif intervals:
        intervals.append(intervals[-1])
    else:
        rate = stream.get("avg_frame_rate", "0/0")
        intervals.append(1 / Fraction(rate) if rate not in ("0/0", "0/1") else Fraction(1))
    ticks = [round(interval * TICKS_PER_SECOND) for interval in intervals]
    if any(not 0 < value <= 0x7fffffff for value in ticks):
        raise ValueError("帧间隔超出播放器计时范围")
    return ticks


def add_noise(pixels, level, seed):
    """按 RGB332 色阶给每一帧加时域均匀噪声, 用来检验板上降噪."""
    if level <= 0:
        return pixels
    rng = random.Random(seed)
    rand = rng.randint
    out = bytearray(pixels)
    for i, v in enumerate(out):
        r = (v >> 5) + rand(-level, level)
        g = ((v >> 2) & 7) + rand(-level, level)
        b = (v & 3) + rand(-level, level)
        if r < 0: r = 0
        elif r > 7: r = 7
        if g < 0: g = 0
        elif g > 7: g = 7
        if b < 0: b = 0
        elif b > 3: b = 3
        out[i] = (r << 5) | (g << 2) | b
    return bytes(out)


def prepare(source, output, width, height, noise=0, seed=1234):
    if output.exists():
        raise ValueError("输出文件已存在, 请指定新的镜像路径")
    frame_bytes = width * height
    limit = (RAM_BYTES - FOOTER.size) // (2 * frame_bytes + 4)
    # 先转 RGB 再缩放: yuv420p 会把奇数行数(如 75)取整成 74/76, pad 随之失败.
    fit = (f"format=rgb24,scale={width}:{height}:force_original_aspect_ratio=decrease,"
           f"pad={width}:{height}:(ow-iw)/2:(oh-ih)/2")
    pixels = subprocess.check_output([
        "ffmpeg", "-nostdin", "-v", "error", "-i", source, "-map", "0:V:0",
        "-vf", fit, "-fps_mode", "passthrough", "-frames:v", str(limit + 1),
        "-sws_dither", "none", "-pix_fmt", "rgb8", "-f", "rawvideo", "pipe:1",
    ])
    count, extra = divmod(len(pixels), frame_bytes)
    if extra or not count:
        raise ValueError("素材没有完整的视频帧")
    if count > limit:
        raise ValueError(f"{width}x{height} 同时保存原片和结果最多容纳 {limit} 帧")
    pixels = add_noise(pixels, noise, seed)
    ticks = frame_durations(source, count)
    image = bytearray(RAM_BYTES)
    image[:len(pixels)] = pixels
    struct.pack_into(f"<{count}I", image, 2 * len(pixels), *ticks)
    FOOTER.pack_into(image, RAM_BYTES - FOOTER.size, b"DNS2", width, height, count)
    with output.open("xb") as f:
        f.write(image)
    return count


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path)
    parser.add_argument("image", type=Path)
    parser.add_argument("--size", choices=["100x75", "200x150", "400x300", "800x600"],
                        required=True, help="板上滤波分辨率, VGA 输出为 800x600")
    parser.add_argument("--noise", type=int, default=0,
                        help="每个 RGB332 通道叠加的时域噪声幅度(色阶), 0 表示不加")
    parser.add_argument("--seed", type=int, default=1234, help="噪声随机种子")
    args = parser.parse_args()
    width, height = map(int, args.size.split("x"))
    try:
        count = prepare(args.input.resolve(), args.image, width, height, args.noise, args.seed)
    except (KeyError, OSError, ValueError, subprocess.CalledProcessError) as exc:
        parser.exit(1, f"打包失败: {exc}\n")
    print(f"已写入 {count} 帧, {args.size}: {args.image}")


if __name__ == "__main__":
    main()
