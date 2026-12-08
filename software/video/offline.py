"""用 ThinPAD NPU 对视频逐帧降噪, 导出 MP4."""

import argparse
import json
import os
from pathlib import Path
import struct
import subprocess
import tempfile

import serial


def ffmpeg(*args):
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", *args], check=True)


def read_exact(port, count):
    data = bytearray()
    while len(data) < count:
        block = port.read(min(4096, count - len(data)))
        if not block:
            raise ValueError("板卡响应超时, 请复位离线固件后重新运行")
        data.extend(block)
    return data


def expect(port, ack):
    if read_exact(port, 1) != ack:
        raise ValueError("板卡响应错误, 请确认已加载离线固件并复位")


def filter_packets(movie, port, width, height):
    # 每个 MOV 裸视频包对应一个显示帧. 仅替换 RGB 字节, 保留时间戳和行尾填充.
    command = ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_packets",
               "-show_entries", "packet=pos,size", "-of", "compact=p=0", str(movie)]
    tables = (
        bytes(((p >> 5) * 255 + 3) // 7 for p in range(256)),
        bytes((((p >> 2) & 7) * 255 + 3) // 7 for p in range(256)),
        bytes((p & 3) * 85 for p in range(256)),
    )
    count = 0
    port.write(b"D" + struct.pack("<II", width, height))
    expect(port, b"K")
    with movie.open("r+b") as pixels, subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as probe:
        try:
            for packet in probe.stdout:
                fields = dict(entry.split("=") for entry in packet.strip().split("|"))
                size, offset = int(fields["size"]), int(fields["pos"])
                stride, remainder = divmod(size, height)
                if remainder or not width * 3 <= stride <= width * 3 + 3:
                    raise ValueError("无法识别中间视频的 RGB24 行布局")
                pixels.seek(offset)
                data = bytearray(pixels.read(size))
                if len(data) != size:
                    raise ValueError("中间视频包含不完整的帧")
                packed = bytearray()
                for row in range(0, size, stride):
                    rgb = memoryview(data)[row:row + width * 3]
                    packed.extend((r & 224) | ((g >> 3) & 28) | (b >> 6)
                                  for r, g, b in struct.iter_unpack("BBB", rgb))
                port.write(b"F")
                for start in range(0, len(packed), 4096):
                    port.write(packed[start:start + 4096])
                expect(port, b"R")
                result = read_exact(port, width * height)
                for y in range(height):
                    row = result[y * width:(y + 1) * width]
                    for channel, table in enumerate(tables):
                        start = y * stride + channel
                        data[start:y * stride + width * 3:3] = row.translate(table)
                pixels.seek(offset)
                pixels.write(data)
                count += 1
        finally:
            probe.stdout.close()
        if probe.wait():
            raise ValueError("读取视频包失败")
    if not count:
        raise ValueError("输入没有可解码的视频帧")
    port.write(b"E")
    expect(port, b"K")
    return count


def convert(source, output, device):
    if output.exists() or output.suffix.lower() != ".mp4":
        raise ValueError("请指定一个尚不存在的 .mp4 输出文件")
    info = subprocess.check_output(["ffprobe", "-v", "error", "-show_entries",
                                    "stream=codec_type,codec_name,width,height", "-of", "json", source])
    tracks = json.loads(info)["streams"]
    video = next((track for track in tracks if track["codec_type"] == "video"), None)
    if not video:
        raise ValueError("输入没有视频轨")
    if video["width"] * video["height"] > 1920 * 1080:
        raise ValueError("输入超过板上历史缓冲容量, 每帧最多 2073600 个像素")
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        movie, encoded = Path(tmp) / "frames.mov", Path(tmp) / "output.mp4"
        ffmpeg("-copyts", "-i", source, "-map", "0:v:0", "-c:v", "rawvideo", "-pix_fmt", "rgb24",
               "-fps_mode", "passthrough", "-enc_time_base:v", "demux", "-avoid_negative_ts",
               "disabled", "-movie_timescale", "1000000", movie)
        meta = subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0",
                                        "-show_entries", "stream=width,height", "-of", "json", movie])
        stream = json.loads(meta)["streams"][0]
        width, height = stream["width"], stream["height"]
        if width > 4096 or width * height > 1920 * 1080:
            raise ValueError(f"{width}x{height} 超出板上历史缓冲容量, 支持宽度至 4096、总像素至 2073600")
        with serial.serial_for_url(device, baudrate=115200, timeout=30, write_timeout=30) as port:
            count = filter_packets(movie, port, width, height)
        codecs = ["-c:a", "aac", "-b:a", "192k"]
        audio = [track for track in tracks if track["codec_type"] == "audio"]
        for index, track in enumerate(audio):
            if track["codec_name"] in {"aac", "mp3", "alac", "ac3", "eac3"}:
                codecs.extend([f"-c:a:{index}", "copy"])
        ffmpeg("-copyts", "-i", movie, "-i", source, "-map", "0:v:0", "-map", "1:a?",
               "-c:v", "libx264rgb", "-crf", "0", "-preset", "fast", "-bf", "0",
               "-fps_mode", "passthrough", "-enc_time_base:v", "demux", *codecs,
               "-avoid_negative_ts", "disabled", "-movie_timescale", "1000000",
               "-movflags", "+faststart", encoded)
        os.link(encoded, output)
    return count


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--port", required=True, help="板卡的 115200 串口设备")
    args = parser.parse_args()
    try:
        count = convert(args.input.resolve(), args.output.resolve(), args.port)
    except (OSError, ValueError, subprocess.CalledProcessError, serial.SerialException) as exc:
        parser.exit(1, f"转换失败: {exc}\n")
    print(f"已写入 {count} 帧: {args.output}")


if __name__ == "__main__":
    main()
