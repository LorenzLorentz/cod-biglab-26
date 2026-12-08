"""将连续 RGB332 裸帧打包成播放器使用的 ExtRAM 镜像."""

import argparse
from pathlib import Path
import struct

RAM_BYTES = 4 * 1024 * 1024
FOOTER = struct.Struct("<4sIII")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("raw", type=Path)
    parser.add_argument("image", type=Path)
    parser.add_argument("--size", choices=["100x75", "200x150", "800x600"], required=True)
    args = parser.parse_args()
    width, height = map(int, args.size.split("x"))
    size = args.raw.stat().st_size
    count, tail = divmod(size, width * height)
    if not count or tail or size > RAM_BYTES - FOOTER.size:
        parser.error("输入必须为完整的 RGB332 帧, 素材及帧头合计不能超过 4 MiB")
    if args.raw.resolve() == args.image.resolve() or (
        args.image.exists() and args.image.samefile(args.raw)
    ):
        parser.error("输入和输出须使用不同文件")
    image = bytearray(RAM_BYTES)
    with args.raw.open("rb") as src:
        if src.readinto(memoryview(image)[:size]) != size or src.read(1):
            parser.error("读取期间输入长度发生变化")
    FOOTER.pack_into(image, RAM_BYTES - FOOTER.size, b"DNS1", width, height, count)
    args.image.write_bytes(image)
    print(f"{count} 帧, {width}x{height}, {len(image)} 字节")


if __name__ == "__main__":
    main()
