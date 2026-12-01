#!/usr/bin/env python3
"""把裸机二进制转成 $readmemh 使用的 32 位小端十六进制文件."""
import sys
from pathlib import Path

MAX_WORDS = 65536


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: bin2hex.py <in.bin> <out.hex>", file=sys.stderr)
        return 2
    data = Path(sys.argv[1]).read_bytes()
    data += b"\x00" * (-len(data) % 4)
    words = len(data) // 4
    if words > MAX_WORDS:
        print(f"bin2hex: {words} words > {MAX_WORDS}", file=sys.stderr)
        return 1
    with Path(sys.argv[2]).open("w", encoding="ascii") as f:
        for i in range(0, len(data), 4):
            f.write("%08x\n" % int.from_bytes(data[i:i + 4], "little"))
    print(f"bin2hex: {len(data)} bytes -> {words} words -> {sys.argv[2]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
