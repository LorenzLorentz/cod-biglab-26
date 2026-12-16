#!/usr/bin/env python3
"""第 68 组新指令自测。标准题直接运行 python3 newinst.py XORI，自填题省略指令名。"""

# ===== 题目区。改编码和下面的运算即可。原版没有 XORI，直接测它会报非法指令 =====
ENCODING = ("I", 0x13, 0b100)       # XORI，类型 / opcode / funct3


def calc(a, b):
    return a ^ b                     # 自动截为 32 位。B 型返回 True 或 False


# ===== 常用写法。按题面改数字，二进制要写 0b 前缀 =====
# R    ("R",   0x33, 7, 0x20)    return a & ~b              # ANDN
# I    ("I",   0x13, 4)          return a ^ b               # b 已符号扩展
# IU   ("IU",  0x2b, 1)          return a + b               # 假设题目，b 零扩展
# I5   ("I5",  0x13, 5, 0x20)    return s32(a) >> b         # SRAI
# ONE  ("ONE", 0x13, 1, 0x600)   return clz(a)              # 固定 imm12
# B    ("B",   0x63, 2)          return (a & b) != 0        # 自定义分支
# U    ("U",   0x17)             return a + b               # PC 和高 20 位
# L    ("L",   0x03, 4, 1)       return a                    # LBU，宽度 1 字节
# S    ("S",   0x23, 2, 4)       return a                    # SW，宽度 4 字节
# M    ("M",   0x33, 4, 1)       return div32(a, b)          # 多周期 DIV
# STATE ("STATE", 0x5b, 0, 0)    def calc(a, b, state): return state + a
# UL   ("UL",  0x7b, 0, 4)       return a                    # ULD.W，允许跨字
# US   ("US",  0x7b, 2, 4)       return a                    # UST.W，允许跨字
# 标准指令直接用 python3 newinst.py XORI，查询名称用 --list。原有 19 条用 --preset all。
# 寄存器按无符号读。带符号比较用 s32(a) < s32(b)。寄存器移位用 a << (b & 31)。
# L 的 a 是无符号子字，S 的 a 是 rs2，均以 b 为寻址偏移。U 的 EXTRA 填 (0, imm20)。
# 可选。追加指定输入对，例如 [(17, 25), (17, -1)]。ONE 的 b 填 0。
EXTRA = []

# ===== 以下是生成器和仿真入口 =====
import argparse
import csv
import difflib
import random
import re
import struct
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent
MASK = 0xffffffff
PASS = 0x680                  # 成功写此值，失败写首个错误用例编号
OLD = 0xa5a55a5a              # S 型写入前的完整内存字
FIELDS = {"R": 4, "I": 3, "IU": 3, "I5": 4, "ONE": 4, "B": 3, "U": 2, "L": 3, "S": 3,
          "M": 4, "STATE": 3, "UL": 3, "US": 3}


def u32(x):
    return x & MASK


def sext(x, width):
    sign = 1 << (width - 1)
    return ((x & (2 * sign - 1)) ^ sign) - sign


def s32(x):
    return sext(x, 32)


def rol(x, n):
    n &= 31
    return u32((u32(x) << n) | (u32(x) >> (32 - n)))


def ror(x, n):
    return rol(x, -n)


def clz(x):
    return 32 - u32(x).bit_length()


def ctz(x):
    return (u32(x) & -u32(x)).bit_length() - 1 if u32(x) else 32


def popcount(x):
    return bin(u32(x)).count("1")


def _signed_divrem(a, b):
    a, b = s32(a), s32(b)
    if b == 0:
        return -1, a
    if a == -(1 << 31) and b == -1:
        return a, 0
    # 有符号除法向零取整，余数跟随被除数的符号。
    q = abs(a) // abs(b)
    if (a < 0) != (b < 0):
        q = -q
    return q, a - q * b


def div32(a, b):
    return _signed_divrem(a, b)[0]


def rem32(a, b):
    return _signed_divrem(a, b)[1]


def divu32(a, b):
    return u32(a) // u32(b) if u32(b) else MASK


def remu32(a, b):
    return u32(a) % u32(b) if u32(b) else u32(a)


# 对应 exam 的组合、乘除、累加和非对齐访存单元。由调用方统一截取低 32 位。
TEAM_PRESETS = {
    "rotl":   (("R",   0x0b, 0, 0), rol),
    "rotr":   (("R",   0x0b, 1, 0), ror),
    "min":    (("R",   0x0b, 2, 0), lambda a, b: min(s32(a), s32(b))),
    "max":    (("R",   0x0b, 3, 0), lambda a, b: max(s32(a), s32(b))),
    "minu":   (("R",   0x0b, 4, 0), lambda a, b: min(u32(a), u32(b))),
    "maxu":   (("R",   0x0b, 5, 0), lambda a, b: max(u32(a), u32(b))),
    "popcnt": (("ONE", 0x0b, 6, 0), lambda a, b: popcount(a)),
    "bitrev": (("ONE", 0x0b, 7, 0), lambda a, b: int(f"{u32(a):032b}"[::-1], 2)),
    "mul":    (("M",   0x33, 0, 1), lambda a, b: a * b),
    "mulh":   (("M",   0x33, 1, 1), lambda a, b: (s32(a) * s32(b)) >> 32),
    "mulhsu": (("M",   0x33, 2, 1), lambda a, b: (s32(a) * u32(b)) >> 32),
    "mulhu":  (("M",   0x33, 3, 1), lambda a, b: (u32(a) * u32(b)) >> 32),
    "div":    (("M",   0x33, 4, 1), div32),
    "divu":   (("M",   0x33, 5, 1), divu32),
    "rem":    (("M",   0x33, 6, 1), rem32),
    "remu":   (("M",   0x33, 7, 1), remu32),
    "sacc":   (("STATE", 0x5b, 0, 0), lambda a, b, state: state + a),
    "uld.w":  (("UL",  0x7b, 0, 4), lambda a, b: a),
    "ust.w":  (("US",  0x7b, 2, 4), lambda a, b: a),
}


GROUPS = {
    "comb": ("rotl", "rotr", "min", "max", "minu", "maxu", "popcnt", "bitrev"),
    "muldiv": ("mul", "mulh", "mulhsu", "mulhu", "div", "divu", "rem", "remu"),
    "state": ("sacc",),
    "unaligned": ("uld.w", "ust.w"),
    "all": tuple(TEAM_PRESETS),
}


def orc_b(a):
    return sum(255 << i for i in range(0, 32, 8) if (a >> i) & 255)


def brev8(a):
    return sum(((a >> i) & 1) << (i ^ 7) for i in range(32))


def zip32(a):
    return sum(((a >> i) & 1) << (2 * (i % 16) + i // 16) for i in range(32))


def unzip32(a):
    return sum(((a >> i) & 1) << (i // 2 + 16 * (i % 2)) for i in range(32))


def clprod(a, b):
    """无进位乘法，先保留整个乘积，再按指令选择有效位。"""
    product = 0
    for i in range(32):
        if (b >> i) & 1:
            product ^= a << i
    return product


def xperm(a, b, width):
    # 索引越界时右移后的值为零。
    mask = (1 << width) - 1
    result = 0
    for pos in range(0, 32, width):
        index = (b >> pos) & mask
        result |= ((a >> (index * width)) & mask) << pos
    return result


# 对照《回归测试速查表》的 RV32 固定字段。预设自带参考函数，运行时无需读文档。
STANDARD_PRESETS = {
    # RV32I 寄存器和立即数
    "add":       (("R", 0x33, 0, 0x00),     lambda a, b: a + b),
    "sub":       (("R", 0x33, 0, 0x20),     lambda a, b: a - b),
    "sll":       (("R", 0x33, 1, 0x00),     lambda a, b: a << (b & 31)),
    "slt":       (("R", 0x33, 2, 0x00),     lambda a, b: int(s32(a) < s32(b))),
    "sltu":      (("R", 0x33, 3, 0x00),     lambda a, b: int(a < b)),
    "xor":       (("R", 0x33, 4, 0x00),     lambda a, b: a ^ b),
    "srl":       (("R", 0x33, 5, 0x00),     lambda a, b: a >> (b & 31)),
    "sra":       (("R", 0x33, 5, 0x20),     lambda a, b: s32(a) >> (b & 31)),
    "or":        (("R", 0x33, 6, 0x00),     lambda a, b: a | b),
    "and":       (("R", 0x33, 7, 0x00),     lambda a, b: a & b),
    "addi":      (("I", 0x13, 0),           lambda a, b: a + b),
    "slti":      (("I", 0x13, 2),           lambda a, b: int(s32(a) < b)),
    "sltiu":     (("I", 0x13, 3),           lambda a, b: int(a < u32(b))),
    "xori":      (("I", 0x13, 4),           lambda a, b: a ^ b),
    "ori":       (("I", 0x13, 6),           lambda a, b: a | b),
    "andi":      (("I", 0x13, 7),           lambda a, b: a & b),
    "slli":      (("I5", 0x13, 1, 0x00),    lambda a, b: a << b),
    "srli":      (("I5", 0x13, 5, 0x00),    lambda a, b: a >> b),
    "srai":      (("I5", 0x13, 5, 0x20),    lambda a, b: s32(a) >> b),
    "lui":       (("U", 0x37),              lambda a, b: b),
    "auipc":     (("U", 0x17),              lambda a, b: a + b),
    # RV32I 分支和访存
    "beq":       (("B", 0x63, 0),           lambda a, b: a == b),
    "bne":       (("B", 0x63, 1),           lambda a, b: a != b),
    "blt":       (("B", 0x63, 4),           lambda a, b: s32(a) < s32(b)),
    "bge":       (("B", 0x63, 5),           lambda a, b: s32(a) >= s32(b)),
    "bltu":      (("B", 0x63, 6),           lambda a, b: a < b),
    "bgeu":      (("B", 0x63, 7),           lambda a, b: a >= b),
    "lb":        (("L", 0x03, 0, 1),        lambda a, b: sext(a, 8)),
    "lh":        (("L", 0x03, 1, 2),        lambda a, b: sext(a, 16)),
    "lw":        (("L", 0x03, 2, 4),        lambda a, b: a),
    "lbu":       (("L", 0x03, 4, 1),        lambda a, b: a),
    "lhu":       (("L", 0x03, 5, 2),        lambda a, b: a),
    "sb":        (("S", 0x23, 0, 1),        lambda a, b: a),
    "sh":        (("S", 0x23, 1, 2),        lambda a, b: a),
    "sw":        (("S", 0x23, 2, 4),        lambda a, b: a),
    # Zba、Zbb
    "sh1add":    (("R", 0x33, 2, 0x10),     lambda a, b: (a << 1) + b),
    "sh2add":    (("R", 0x33, 4, 0x10),     lambda a, b: (a << 2) + b),
    "sh3add":    (("R", 0x33, 6, 0x10),     lambda a, b: (a << 3) + b),
    "andn":      (("R", 0x33, 7, 0x20),     lambda a, b: a & ~b),
    "orn":       (("R", 0x33, 6, 0x20),     lambda a, b: a | ~b),
    "xnor":      (("R", 0x33, 4, 0x20),     lambda a, b: ~(a ^ b)),
    "clz":       (("ONE", 0x13, 1, 0x600),  lambda a, b: clz(a)),
    "ctz":       (("ONE", 0x13, 1, 0x601),  lambda a, b: ctz(a)),
    "cpop":      (("ONE", 0x13, 1, 0x602),  TEAM_PRESETS["popcnt"][1]),
    "max":       (("R", 0x33, 6, 0x05),     TEAM_PRESETS["max"][1]),
    "maxu":      (("R", 0x33, 7, 0x05),     TEAM_PRESETS["maxu"][1]),
    "min":       (("R", 0x33, 4, 0x05),     TEAM_PRESETS["min"][1]),
    "minu":      (("R", 0x33, 5, 0x05),     TEAM_PRESETS["minu"][1]),
    "sext.b":    (("ONE", 0x13, 1, 0x604),  lambda a, b: sext(a, 8)),
    "sext.h":    (("ONE", 0x13, 1, 0x605),  lambda a, b: sext(a, 16)),
    "zext.h":    (("ONE", 0x33, 4, 0x080),  lambda a, b: a & 0xffff),
    "rol":       (("R", 0x33, 1, 0x30),     TEAM_PRESETS["rotl"][1]),
    "ror":       (("R", 0x33, 5, 0x30),     TEAM_PRESETS["rotr"][1]),
    "rori":      (("I5", 0x13, 5, 0x30),    ror),
    "orc.b":     (("ONE", 0x13, 5, 0x287),  lambda a, b: orc_b(a)),
    "rev8":      (("ONE", 0x13, 5, 0x698),  lambda a, b: int.from_bytes(a.to_bytes(4, 'little'), 'big')),
    # Zbc、Zbs、Zicond
    "clmul":     (("R", 0x33, 1, 0x05),     lambda a, b: clprod(a, b)),
    "clmulh":    (("R", 0x33, 3, 0x05),     lambda a, b: clprod(a, b) >> 32),
    "clmulr":    (("R", 0x33, 2, 0x05),     lambda a, b: clprod(a, b) >> 31),
    "bclr":      (("R", 0x33, 1, 0x24),     lambda a, b: a & ~(1 << (b & 31))),
    "bclri":     (("I5", 0x13, 1, 0x24),    lambda a, b: a & ~(1 << b)),
    "bext":      (("R", 0x33, 5, 0x24),     lambda a, b: (a >> (b & 31)) & 1),
    "bexti":     (("I5", 0x13, 5, 0x24),    lambda a, b: (a >> b) & 1),
    "binv":      (("R", 0x33, 1, 0x34),     lambda a, b: a ^ (1 << (b & 31))),
    "binvi":     (("I5", 0x13, 1, 0x34),    lambda a, b: a ^ (1 << b)),
    "bset":      (("R", 0x33, 1, 0x14),     lambda a, b: a | (1 << (b & 31))),
    "bseti":     (("I5", 0x13, 1, 0x14),    lambda a, b: a | (1 << b)),
    "czero.eqz": (("R", 0x33, 5, 0x07),     lambda a, b: 0 if b == 0 else a),
    "czero.nez": (("R", 0x33, 7, 0x07),     lambda a, b: 0 if b != 0 else a),
    # Zbkb、Zbkx
    "pack":      (("R", 0x33, 4, 0x04),     lambda a, b: (a & 65535) | (b << 16)),
    "packh":     (("R", 0x33, 7, 0x04),     lambda a, b: (a & 255) | ((b & 255) << 8)),
    "brev8":     (("ONE", 0x13, 5, 0x687),  lambda a, b: brev8(a)),
    "zip":       (("ONE", 0x13, 1, 0x08f),  lambda a, b: zip32(a)),
    "unzip":     (("ONE", 0x13, 5, 0x08f),  lambda a, b: unzip32(a)),
    "xperm4":    (("R", 0x33, 2, 0x14),     lambda a, b: xperm(a, b, 4)),
    "xperm8":    (("R", 0x33, 4, 0x14),     lambda a, b: xperm(a, b, 8)),
    # RV32M 的 8 条指令与原有预设完全相同。
    **{name: TEAM_PRESETS[name] for name in GROUPS["muldiv"]},
}


# 四对指令语义相同但编码不同。保留老命令和输出目录，标准版另存，防止彼此覆盖。
AMBIGUOUS = {"min", "minu", "max", "maxu"}


def standard_key(name):
    return "std." + name if name in AMBIGUOUS else name


PRESETS = {**TEAM_PRESETS, **{standard_key(k): v for k, v in STANDARD_PRESETS.items()}}
GROUPS["standard"] = tuple(standard_key(k) for k in STANDARD_PRESETS)


def list_presets():
    print(f"标准 RV32 预设（{len(STANDARD_PRESETS)} 条）  例：python3 newinst.py XORI --all")
    for kind in ("R", "I", "I5", "ONE", "U", "B", "L", "S", "M"):
        names = sorted(name.upper() for name, (enc, _) in STANDARD_PRESETS.items() if enc[0] == kind)
        for i in range(0, len(names), 10):
            print(f"  {kind if not i else '':8}  {' '.join(names[i:i+10])}")
    print("\n原有组内预设（19 条）  例：python3 newinst.py --preset rotl")
    for group in ("comb", "muldiv", "state", "unaligned"):
        print(f"  {group:8}  {' '.join(GROUPS[group])}")
    print("直接输入 MIN/MAX/MINU/MAXU 选标准码 0x33，--preset min/max/minu/maxu 选组内码 0x0b。")
    print("--preset all 选原有 19 条，--preset standard 选标准 84 条。预设包含尚需实现的指令。")


def resolve_names(names, presets):
    """直接输入名称查标准表。--preset 兼容旧名称、分组及显式的 std.NAME。"""
    if names and presets:
        raise ValueError("直接输入指令名和 --preset 请选择一种。混测示例：--preset std.min min")
    selected = {}
    for token in names or presets or ():
        if names or token.startswith("std."):
            name = token.removeprefix("std.") if presets else token
            if name not in STANDARD_PRESETS:
                if name in TEAM_PRESETS or name in GROUPS:
                    raise ValueError(f"{token} 请用 --preset {name}。用 --list 查看标准指令名")
                reject_name(name, STANDARD_PRESETS)
            key = standard_key(name)
        else:
            key = token
            if key not in PRESETS and key not in GROUPS:
                reject_name(key, (*PRESETS, *GROUPS))
        for item in GROUPS.get(key, (key,)):
            selected[item] = PRESETS[item]
    return selected


def reject_name(name, choices):
    if name in {"jal", "jalr", "fence", "fence.i", "fence.tso", "pause", "ecall", "ebreak",
                "mret", "sret", "wfi", "sfence.vma", "csrrw", "csrrs", "csrrc", "csrrwi",
                "csrrsi", "csrrci"}:
        raise ValueError(f"{name.upper()} 需要专项程序，不在 84 条运算、分支和访存预设中。"
                         "请看《回归测试速查表》的跳转、屏障和系统指令一节")
    match = difflib.get_close_matches(name, choices, n=3, cutoff=0.65)
    hint = "，相近名称 " + "、".join(match) if match else ""
    raise ValueError(f"找不到预设 {name!r}{hint}。用 --list 查看支持的指令名，其他题目可自填")


def standard_cases(spec):
    """补足普通向量不一定能触发的 RV32 边界。原组内预设与自填题保留原用例。"""
    kind, _, width = spec
    if kind == "B":
        # lw 之前先把源寄存器设为 -1。相等和不等的输入都要有。
        return [(a, b, src) for src in ("lw→rs1", "lw→rs2")
                for a, b in ((1, 1), (0, 1), (1, 0))]
    if kind == "L" and width < 4:
        sign = 1 << (width * 8 - 1)
        return [(value, -1, "符号边界") for value in (sign - 1, sign) for _ in range(4 // width)]
    if kind == "S":
        return [(0x12345678, -1, "lw→rs1"), (0x89abcdef, 3, "lw→rs2")]
    if kind == "I5":
        return [(0x80000001, shift, "移位边界") for shift in (0, 1, 16, 31)]
    return []


def field(label, x, bits):
    if type(x) is not int or not 0 <= x < (1 << bits):
        raise ValueError(f"{label} 应为 {bits} 位整数，收到 {x!r}。二进制请加 0b 前缀")
    return x


def layout(encoding=None):
    encoding = ENCODING if encoding is None else encoding
    if not isinstance(encoding, (tuple, list)) or not encoding:
        raise ValueError('ENCODING 示例 ("I", 0x13, 0b100)')
    k = str(encoding[0]).upper()
    optional_tail = k in ("L", "S", "UL", "US", "STATE") and len(encoding) == 4
    if k not in FIELDS or (len(encoding) != FIELDS[k] and not optional_tail):
        raise ValueError(f"编码格式或字段数错误 {encoding}，请对照文件顶部示例")
    op = field("opcode", encoding[1], 7)
    if op & 3 != 3:
        raise ValueError("请填完整的 7 位 opcode，最低两位应为 11")
    f3 = field("funct3", encoding[2], 3) if k != "U" else 0
    tail = 0
    if k in ("R", "I5", "M"):
        tail = field("funct7", encoding[3], 7)
    if k == "ONE" or (k == "STATE" and len(encoding) == 4):
        tail = field("固定 imm12", encoding[3], 12)
    if k in ("L", "S", "UL", "US"):
        tail = encoding[3] if len(encoding) == 4 else 4
        if type(tail) is not int or tail not in (1, 2, 4):
            raise ValueError("L/S 最后一项是访存宽度，取 1、2 或 4 字节")
        if k in ("UL", "US") and tail != 4:
            raise ValueError("UL/US 仅支持跨字的 4 字节访存")
    # 老式题目区使用普通 R/L/S 编码时，也为本工程已知的特殊操作启用强化检查。
    if k == "R" and op == 0x33 and tail == 1:
        k = "M"
    if op == 0x7b and tail == 4 and (k, f3) in (("L", 0), ("S", 2)):
        k = "U" + k
    return k, op | (f3 << 12), tail


# 使用原始 RV32 位段生成测试指令和辅助指令，直接打包成小端 .bin。
def itype(base, rd, rs, imm):
    return ((imm & 4095) << 20) | (rs << 15) | (rd << 7) | base


def stype(base, rs1, rs2, imm):
    return ((imm & 0xfe0) << 20) | (rs2 << 20) | (rs1 << 15) | ((imm & 31) << 7) | base


def branch(base, rs1, rs2, off):
    if off % 2 or not -4096 <= off <= 4094:
        raise ValueError(f"分支偏移越界 {off}")
    return (base | (rs1 << 15) | (rs2 << 20) | ((off & 0x1000) << 19) |
            ((off & 0x7e0) << 20) | ((off & 0x1e) << 7) | ((off & 0x800) >> 4))


def jump(off):
    if off % 2 or not -(1 << 20) <= off < (1 << 20):
        raise ValueError(f"跳转偏移越界 {off}")
    return (0x6f | ((off & 0x100000) << 11) | ((off & 0x7fe) << 20) |
            ((off & 0x800) << 9) | (off & 0xff000))


def encode(spec, rd, b, off=0):
    k, base, tail = spec
    if k in ("R", "M"):
        return itype(base, rd, 5, (tail << 5) | 6)
    if k == "B":
        return branch(base, 5, 6, off)
    if k == "U":
        return b | (rd << 7) | base
    if k in ("S", "US"):
        return stype(base, 5, 6, b)
    imm = tail if k in ("ONE", "STATE") else (tail << 5) | b if k == "I5" else b
    return itype(base, rd, 5, imm)


def vectors(k, count, seed, extra=None):
    mode = k
    k = {"M": "R", "STATE": "ONE", "UL": "L", "US": "S"}.get(mode, k)
    rng = random.Random(seed)
    vals = [17, 0, 1, MASK, 17, 17, 0x80000000, 0x7fffffff, 0xaaaaaaaa,
            0x55555555, 0x89abcdef, 0x01234567, 0x10000, 0x80, 0xfffffffe, 0x155]
    if k in ("R", "B"):
        pairs = [(17, 25), (0, 0), (1, 0), (0, 1), (1, 1), (MASK, 1), (1, MASK),
                 (MASK, MASK), (0x80000000, 0x7fffffff), (0x7fffffff, 0x80000000),
                 (0xaaaaaaaa, 0x55555555), (0x55555555, 0xaaaaaaaa),
                 (0x89abcdef, 0), (0x80000001, 31), (0x80000001, 32), (0x12345678, 4)]
        if mode == "M":
            pairs += [(0x80000000, MASK), (0x80000000, 0), (0x80000000, 2),
                      (u32(-17), 5), (17, u32(-5)), (u32(-17), u32(-5)),
                      (0x80000000, 0x80000000), (0x12345678, 0x87654321)]
        pairs += [(rng.getrandbits(32), rng.getrandbits(32)) for _ in range(count)]
    else:
        if k == "ONE":
            vals += [2, 4, 0x40000000, 0x80008000]
            bs, rand_b = [0] * len(vals), lambda: 0
        elif k == "U":
            bs, rand_b = [x << 12 & MASK for x in vals], lambda: rng.getrandbits(20) << 12
        elif k == "I5":
            bs, rand_b = [4, 0, 31, 1, 0, 31, 31, 30, 1, 2, 7, 8, 15, 16, 24, 29], lambda: rng.randrange(32)
        elif k in ("L", "S"):
            bs, rand_b = [4, 0, -4, -2048, 2047, 8, -8, 12, 16, -32, 125, 66, 512, -128, 255, -513], lambda: rng.randrange(-2048, 2048)
        else:
            bs = [25, 0, 1, 1, -1, -2048, 2047, -2047, 0x555, -2, 0, 31, 32, -128, 127, 0x155]
            if k == "IU":
                bs = [b & 4095 for b in bs]
            rand_b = lambda: rng.randrange(4096) if k == "IU" else rng.randrange(-2048, 2048)
        pairs = list(zip(vals, bs))
        pairs += [(rng.getrandbits(32), rand_b()) for _ in range(count)]
    for a, b in (EXTRA if extra is None else extra):
        if type(a) is not int or type(b) is not int or not -(1 << 31) <= a <= MASK:
            raise ValueError(f"无效输入 {(a, b)}")
        if k in ("R", "B"):
            if not -(1 << 31) <= b <= MASK:
                raise ValueError(f"rs2 超出 32 位 {b}")
            b = u32(b)
        elif k == "U":
            field("高 20 位", b, 20)
            b <<= 12
        elif k == "ONE":
            if b != 0:
                raise ValueError("ONE 的自定义 b 请填 0")
        elif k in ("I5", "IU"):
            field("立即数", b, 5 if k == "I5" else 12)
        elif not -2048 <= b <= 2047:
            raise ValueError(f"立即数越界 {b}")
        pairs.append((u32(a), b))
    tests = [(a, b, "普通") for a, b in pairs]
    if k == "B":
        tests = [(a, b, "正偏移" if i % 2 == 0 else "负偏移") for i, (a, b) in enumerate(pairs)]
        tests += [(17, 25, "负偏移"), (0, 0, "正偏移"), (17, 25, "lw→rs1"), (1, 0, "lw→rs2")]
    elif mode == "US":
        tests += [(0x12345678, -1, "lw→rs1"), (0x89abcdef, 3, "lw→rs2")]
    elif k != "S":
        a, b = pairs[0]
        if k != "U":
            tests += [(a, b, "rd=rs1"), (a, b, "lw→rs1")]
        if k == "R":
            tests += [(a, b, "rd=rs2"), (a, b, "lw→rs2")]
        tests += [(a, b, "结果→sw"), (a, b, "rd=x0")]
    if mode in ("UL", "US"):
        tests += [(0x76543210, -3, "跨字前递 rs1"), (0x89abcdef, 7, "跨字前递 rs2")]
    return tests


class Program:
    def __init__(self, spec, tests, monitor, fn=None):
        self.spec = spec
        self.fn = calc if fn is None else fn
        self.wrong_pcs = set()
        self.origin = 0x80100000 if monitor else 0x80000000
        self.words, self.notes, self.rows, self.exits = [], [], [], []
        self.li(8, 0x80400000)
        if spec[0] == "STATE":
            self.state_cases(tests)
        else:
            for n, (a, b, kind) in enumerate(tests, 1):
                if spec[0] in ("UL", "US"):
                    self.unaligned_case(n, a, b, kind)
                else:
                    self.case(spec, n, a, b, kind)
            if spec[0] == "M":
                self.multicycle_chain(5, 37, 3)
                # 高位乘法和余数都要能区分旧 rs2 与上一条的写回值。
                self.multicycle_chain(6, 0x70000011, 0x20000003)
        self.li(10, PASS)
        self.output = len(self.words)
        for j in self.exits:
            self.words[j] = jump(4 * (self.output - j))
        self.emit(stype(0x2023, 8, 10, 0), "sw x10, 0(x8)  写入通过码或首个失败编号")
        self.emit(0x8067 if monitor else jump(0), "ret" if monitor else "j .")
        if len(self.words) > 4096:
            raise ValueError("程序超过 V1 的 16 KiB 上限，请降低 --random 或减少 EXTRA")
        if spec[0] == "B" and len({r["expected"] for r in self.rows}) < 2:
            raise ValueError("分支用例只覆盖一种方向，请在 EXTRA 补充能触发另一方向的输入")

    def emit(self, word, note):
        self.words.append(word)
        self.notes.append(note)

    def li(self, rd, value, fixed=False):
        x = u32(value)
        lo = sext(x, 12)
        hi = u32(x - lo)
        if hi or fixed:
            self.emit(hi | (rd << 7) | 0x37, f"lui x{rd}, 0x{hi >> 12:x}")
        if lo or not hi or fixed:
            rs = rd if hi or fixed else 0
            self.emit(itype(0x13, rd, rs, lo), f"addi x{rd}, x{rs}, {lo}")

    def case(self, spec, n, a, b, kind):
        k = spec[0]
        rd = {"rd=rs1": 5, "rd=rs2": 6, "rd=x0": 0}.get(kind, 7)
        start = len(self.words)
        if k == "U":
            # 前置两字固定长度的 li，PC 同步用于 AUIPC 类运算。
            a = self.origin + 4 * (start + (2 if rd == 7 else 0))
        address = ""
        if k in ("L", "S"):
            width = spec[2]
            lane = ((n - 1) * width) % 4
            shift = 8 * lane
            mask = (1 << (8 * width)) - 1
            aligned = 0x80402000 + 4 * (n - 1)
            address = f"0x{aligned + lane:08x}"
            if k == "L":
                a &= mask
        try:
            value = self.fn(a, b)
            if not isinstance(value, int) or (k == "B" and value not in (0, 1)):
                raise ValueError("calc 应返回整数，B 型返回 True/False 或 0/1")
        except Exception as e:
            raise ValueError(f"第 {n} 组 calc({a}, {b}) 失败，{e}") from e
        want = 0 if rd == 0 else u32(value)
        if k == "S":
            want = (OLD & ~(mask << shift)) | ((want & mask) << shift)
        if rd == 7 and k not in ("B", "S"):
            self.li(7, ~want, fixed=(k == "U"))  # 先污染 rd，漏写不能蒙混过关
        if k in ("L", "S"):
            # 轮换字节通道。目标地址对齐到访问宽度，其余字节充当哨兵。
            self.li(12, aligned)
            self.li(6, ((OLD & ~(mask << shift)) | (a << shift)) if k == "L" else OLD)
            self.emit(stype(0x2023, 12, 6, 0), "sw x6, 0(x12)")
            self.li(6, a if k == "S" else ~a)
            self.li(5, aligned + lane - b)
        elif k != "U":
            if k in ("R", "B", "M"):
                self.li(6, b)
            self.li(5, a)
        if kind in ("lw→rs1", "lw→rs2"):
            src = 5 if kind == "lw→rs1" else 6
            self.emit(stype(0x2023, 8, src, 4), f"sw x{src}, 4(x8)")
            self.li(src, -1)
            self.emit(itype(0x2003, src, 8, 4), f"lw x{src}, 4(x8)")
        off = -8 if kind == "负偏移" else 12
        if k == "B" and off < 0:
            self.emit(jump(12), "j +12  先到被测分支")
            self.li(7, 1)
            self.emit(jump(12), "j +12  跳转后退出")
        word = encode(spec, rd, b, off)
        pc = self.origin + len(self.words) * 4
        self.rows.append(dict(id=n, test=kind, a=f"0x{a:08x}", b=b if k not in ("R", "B", "U", "M") else f"0x{b:08x}",
                              rd=rd if k not in ("B", "S") else "-", offset=off if k == "B" else "",
                              address=address, pc=f"0x{pc:08x}", word=f"0x{word:08x}", expected=f"0x{want:08x}"))
        self.emit(word, f"★ #{n} {kind} a=0x{a:08x} b={b} expected=0x{want:08x}")
        if k == "B":
            self.li(7, 0)
            if off > 0:
                self.emit(jump(8), "j +8  未跳转")
                self.li(7, 1)
        elif k == "S":
            self.emit(itype(0x2003, 7, 12, 0), "lw x7, 0(x12)")
        elif kind == "结果→sw":
            self.emit(stype(0x2023, 8, rd, 8), f"sw x{rd}, 8(x8)")
            self.emit(itype(0x2003, 7, 8, 8), "lw x7, 8(x8)")
        else:
            self.emit(itype(0x13, 7, rd, 0), f"addi x7, x{rd}, 0  紧跟读取结果")
        self.check_result(n, want)

    def check_result(self, n, want):
        self.li(9, want)
        if self.spec[:2] == ("B", 0x63):
            # BEQ 是被测指令时，避免再用 BEQ 判断结果是否正确。
            self.emit(branch(0x1063, 7, 9, 8), "bne x7, x9, +8  不同则失败")
            self.emit(jump(12), "j +12  通过后继续")
        else:
            self.emit(branch(0x63, 7, 9, 12), "beq x7, x9, +12  通过后继续")
        self.li(10, n)
        self.exits.append(len(self.words))
        self.emit(0, "j finish  失败")

    def multicycle_chain(self, source, a, b):
        # 在连续两条指令中前递第一次的 rd，第二条完成后再分别验证两次结果。
        self.li(5, a)
        self.li(6, b)
        self.emit(branch(0x63, 0, 0, 8), "beq x0, x0, +8  取消错误路径上的多周期指令")
        self.wrong_pcs.add(self.origin + 4 * len(self.words))
        self.emit(encode(self.spec, 5, b), "错误路径，不应启动")
        results = []
        for rd, kind in ((source, "连续发射①"), (12, f"连续发射② / rs{source-4} 依赖上一条")):
            n = len(self.rows) + 1
            pc = self.origin + 4 * len(self.words)
            word = encode(self.spec, rd, b)
            want = u32(self.fn(a, b))
            self.rows.append(dict(id=n, test=kind, a=f"0x{a:08x}", b=f"0x{b:08x}", rd=rd,
                                  offset="", address="", pc=f"0x{pc:08x}", word=f"0x{word:08x}",
                                  expected=f"0x{want:08x}"))
            self.emit(word, f"★ #{n} {kind} x{rd}=0x{want:08x}")
            results.append((n, rd, want))
            if source == 5:
                a = want
            else:
                b = want
        for n, rd, want in results:
            self.emit(itype(0x13, 7, rd, 0), f"addi x7, x{rd}, 0")
            self.check_result(n, want)

    def state_cases(self, tests):
        _, base, tail = self.spec
        state = 0

        def group(a, targets, *, wrong_path=False):
            # 同组指令共用 x5，先准备好所有目的寄存器，再连续发射并逐个验值。
            nonlocal state
            a = u32(a)
            pending = []
            for rd, kind in targets:
                n = len(self.rows) + len(pending) + 1
                before = state
                try:
                    value = self.fn(a, 0, before)
                    if isinstance(value, int):
                        after = result = value
                    elif isinstance(value, tuple) and len(value) == 2 and all(isinstance(x, int) for x in value):
                        after, result = value
                    else:
                        raise ValueError("STATE 需返回整数或 (新状态, 写回值) 两个整数")
                except Exception as e:
                    raise ValueError(f"第 {n} 组 calc({a}, 0, {before}) 失败，{e}") from e
                state = u32(after)
                want = 0 if rd == 0 else u32(result)
                if rd not in (0, 5):
                    self.li(rd, ~want)
                pending.append((n, kind, rd, before, state, want))

            if wrong_path:
                self.li(5, 0x5a)
                skip = len(self.words)
                self.emit(0, "beq x0, x0, +12  冲刷后面两条状态指令")
                for rd in (0, 7):
                    self.wrong_pcs.add(self.origin + 4 * len(self.words))
                    self.emit(itype(base, rd, 5, tail), f"错误路径 rd=x{rd}，应被冲刷")
                self.words[skip] = branch(0x63, 0, 0, 4 * (len(self.words) - skip))

            self.li(5, a)
            if targets[0][1] == "lw→rs1":
                self.emit(stype(0x2023, 8, 5, 4), "sw x5, 4(x8)")
                self.li(5, ~a)
                self.emit(itype(0x2003, 5, 8, 4), "lw x5, 4(x8)")

            for n, kind, rd, before, after, want in pending:
                pc = self.origin + 4 * len(self.words)
                word = itype(base, rd, 5, tail)
                self.rows.append(dict(id=n, test=kind, a=f"0x{a:08x}", b=0, rd=rd, offset="",
                                      address="", pc=f"0x{pc:08x}", word=f"0x{word:08x}",
                                      expected=f"0x{want:08x}", state_before=f"0x{before:08x}",
                                      state_after=f"0x{after:08x}"))
                self.emit(word, f"★ #{n} {kind} a=0x{a:08x} state=0x{before:08x}→0x{after:08x} "
                                f"x{rd}=0x{want:08x}")
            for n, kind, rd, _, _, want in pending:
                if kind == "结果→sw":
                    self.emit(stype(0x2023, 8, rd, 8), f"sw x{rd}, 8(x8)")
                    self.emit(itype(0x2003, 7, 8, 8), "lw x7, 8(x8)")
                else:
                    self.emit(itype(0x13, 7, rd, 0), f"addi x7, x{rd}, 0  取回 #{n} 的结果")
                self.check_result(n, want)

        # SACC 从零连续加两次 0x80000000 会回绕到零。状态和写回均由参考函数计算。
        group(0x80000000, [(12, "连续状态①"), (13, "连续状态② / 回绕")])
        group(17, [(0, "rd=x0"), (13, "紧随 rd=x0 读取状态")])
        group(0, [(7, "检查错误路径冲刷")], wrong_path=True)
        for a, b, kind in tests:
            if b != 0:
                raise ValueError("STATE 的 b 请填 0")
            rd = {"rd=rs1": 5, "rd=x0": 0}.get(kind, 7)
            group(a, [(rd, kind)])
        if tests and tests[-1][2] == "rd=x0":
            group(0, [(7, "末次 rd=x0 后读取状态")])
        if not any(kind == "lw→rs1" for _, _, kind in tests):
            group(MASK, [(7, "lw→rs1")])

    def unaligned_case(self, n, a, b, kind):
        k, base, width = self.spec
        if k not in ("UL", "US") or width != 4 or not -2048 <= b <= 2047:
            raise ValueError(f"第 {n} 组需要 UL/US、4 字节宽度和有符号 12 位偏移，收到 {self.spec}, {b}")
        a = u32(a)
        try:
            value = self.fn(a, b)
            if not isinstance(value, int):
                raise ValueError("应返回整数")
            value = u32(value)
        except Exception as e:
            raise ValueError(f"第 {n} 组参考运算 ({a}, {b}) 失败，{e}") from e

        # 每组独占两个相邻字。普通输入轮换四种地址，相关性用例强制跨字。
        lane = {"rd=rs1": 1, "lw→rs1": 2, "lw→rs2": 3, "结果→sw": 3,
                "rd=x0": 1, "跨字前递 rs1": 1, "跨字前递 rs2": 3}.get(kind, (n - 1) % 4)
        aligned = 0x80402000 + 8 * (n - 1)
        address = aligned + lane
        shift = 8 * lane
        outside = 0x7ea2395cc3864bd1 & ~(MASK << shift)
        # UL 的四字节窗口等于输入 a。US 每个目标字节与预期值均不同，漏写可见。
        initial = outside | ((a if k == "UL" else value ^ 0xc59d37ab) << shift)
        if u32(initial) == initial >> 32:
            initial ^= 1 << 63  # 最高字节始终在窗口外
            outside ^= 1 << 63

        rd = {"rd=rs1": 5, "rd=x0": 0}.get(kind, 7)
        if k == "US":
            after = outside | (value << shift)
            want, hi = u32(after), after >> 32
            word = stype(base, 5, 6, b)
        else:
            want = value if rd else 0
            word = itype(base, rd, 5, b)
            if rd == 7:
                self.li(7, ~want)
                if kind == "结果→sw":
                    self.emit(stype(0x2023, 8, 7, 8), "sw x7, 8(x8)  预填相反值")

        self.li(12, aligned)
        for off in (0, 4):
            self.li(13, u32(initial >> (8 * off)))
            self.emit(stype(0x2023, 12, 13, off), f"sw x13, {off}(x12)  初始化窗口")
        self.li(6, a if k == "US" else ~a)
        self.li(5, address - b)
        if kind in ("lw→rs1", "lw→rs2"):
            src = 5 if kind == "lw→rs1" else 6
            self.emit(stype(0x2023, 8, src, 4), f"sw x{src}, 4(x8)")
            self.li(src, 0x80401000 - b if src == 5 else ~a)
            self.emit(itype(0x2003, src, 8, 4), f"lw x{src}, 4(x8)")

        forwarding = kind.startswith("跨字前递")
        if forwarding:
            # 跨字的中间拍须保持 WB，紧随访存的 ADD 必须读到 42。
            self.li(14, 9)
            self.li(14, 42)
        pc = self.origin + len(self.words) * 4
        self.rows.append(dict(id=n, test=kind, a=f"0x{a:08x}", b=b,
                              rd=rd if k == "UL" else "-", offset="", address=f"0x{address:08x}",
                              pc=f"0x{pc:08x}", word=f"0x{word:08x}", expected=f"0x{want:08x}",
                              expected_hi=f"0x{hi:08x}" if k == "US" else "",
                              forwarded=42 if forwarding else ""))
        self.emit(word, f"★ #{n} {kind} addr=0x{address:08x} a=0x{a:08x} b={b} result=0x{value:08x}")
        if forwarding:
            rs1, rs2 = (14, 0) if kind.endswith("rs1") else (0, 14)
            self.emit(itype(0x33, 13, rs1, rs2), f"add x13, x{rs1}, x{rs2}  前递期望 42")
        if k == "US":
            # 用普通 LW 独立验证两个完整字，包括窗口前后的哨兵字节。
            self.emit(itype(0x2003, 7, 12, 0), "lw x7, 0(x12)  检查低字")
            self.check_result(n, want)
            self.emit(itype(0x2003, 7, 12, 4), "lw x7, 4(x12)  检查高字")
            self.check_result(n + 0x400, hi)
        elif kind == "结果→sw":
            self.emit(stype(0x2023, 8, rd, 8), f"sw x{rd}, 8(x8)")
            self.emit(itype(0x2003, 7, 8, 8), "lw x7, 8(x8)")
        else:
            self.emit(itype(0x13, 7, rd, 0), f"addi x7, x{rd}, 0  紧跟读取结果")
        if k == "UL":
            self.check_result(n, want)
        if forwarding:
            self.emit(itype(0x13, 7, 13, 0), "addi x7, x13, 0  检查跨字暂停期间的前递")
            self.check_result(n + 0x200, 42)

    def binary(self, actual=False):
        words = self.words.copy()
        if actual:
            # 只在定位失败时改变最终 sw 的源，程序布局和出错前的执行路径保持一致。
            words[self.output] = stype(0x2023, 8, 7, 0)
        return struct.pack(f"<{len(words)}I", *words)

    def export(self, folder, name):
        (folder / (name + ".bin")).write_bytes(self.binary())
        lines = ["    .text", "    .globl _start", "_start:"]
        for i, (word, note) in enumerate(zip(self.words, self.notes)):
            if i == self.output:
                lines.append("finish:")
            lines.append(f"    .word 0x{word:08x}    # {self.origin+4*i:08x}  {note}")
        (folder / (name + ".S")).write_text("\n".join(lines) + "\n", encoding="utf-8")
        with (folder / (name + ".csv")).open("w", encoding="utf-8-sig", newline="") as f:
            writer = csv.DictWriter(f, self.rows[0].keys())
            writer.writeheader()
            writer.writerows(self.rows)


def describe(row, part=""):
    extra = "off=" + str(row["offset"]) if row["offset"] else "rd=" + str(row["rd"])
    if row["address"]:
        extra += "  addr=" + row["address"]
    if "state_before" in row:
        extra += f"  状态={row['state_before']}→{row['state_after']}"
    expected = row["expected"]
    if part == "前递":
        expected = f"0x{row['forwarded']:08x}（十进制 42）"
    elif part == "高字":
        expected = row["expected_hi"]
    elif not part and row.get("expected_hi"):
        extra += f"  高字预期={row['expected_hi']}"
        part = "低字"
    return (f"#{row['id']} {row['test']}  a={row['a']}  b={row['b']}  {extra}  "
            f"PC={row['pc']}  .word {row['word']}  {part}预期={expected}")


def got(log):
    match = re.search(r"got 0x([0-9a-f]+), expected", log, re.I)
    return int(match[1], 16) if match else None


def add_trace(work, units=True, results=False):
    # 只在 regression.snapshot 产生的临时仿真台中记录程序的 MEM 级 PC 和指令。
    tb = work / "tb_exam.sv"
    head, end, tail = tb.read_text(encoding="utf-8").rpartition("endmodule")
    if not end or "module tb_exam;" not in head:
        raise ValueError("请使用 exam 分支随附的 regression/tb_exam.sv")
    # ADDI、LUI、LW、SW 等也是自检程序的辅助指令，独立记录写回，避免同一错误互相抵消。
    commit = '$fdisplay(exercise_file, "%08x %08x", pc_mem, op);'
    if results:
        commit = """$fdisplay(exercise_file, "%08x %08x %x %x %08x %x %x %08x %x %08x",
                 pc_mem, op, dut.u_cpu.mem_wb_next.rf_w_en, dut.u_cpu.mem_wb_next.rd,
                 dut.u_cpu.mem_wb_next.wb_data, dut.cpu_mem_req, dut.cpu_mem_we,
                 dut.cpu_mem_addr, dut.cpu_mem_sel, dut.cpu_mem_wdata);"""
    observer = f"""
  integer exercise_file;
  logic [31:0] exercise_base;
  initial begin
    string exercise_mode;
    if ($value$plusargs("MODE=%s", exercise_mode) &&
        (exercise_mode == "custom" || exercise_mode == "monitor")) begin
      exercise_base = exercise_mode == "custom" ? 32'h80000000 : 32'h80100000;
      exercise_file = $fopen("newinst.trace", "w");
    end
  end
  always @(posedge clk) begin
    if (exercise_file != 0 && !rst && !dut.sys_rst && !written &&
        dut.cpu_step && !dut.u_cpu.trap_taken && pc_mem >= exercise_base &&
        pc_mem < exercise_base + 32'h4000)
      {commit}
  end
  final if (exercise_file != 0) $fclose(exercise_file);
"""
    if units:
        observer += """
`ifdef TEST_EXTENSIONS
  // 记录 EX 乘除握手、MEM 状态写及实际完成的各次访存。忽略 V1 自身执行的指令。
  integer exercise_tick = 0;
  always @(posedge clk) exercise_tick <= exercise_tick + 1;
  always @(posedge clk) if (exercise_file != 0 && !rst && !dut.sys_rst && !written) begin
    if (dut.u_cpu.id_ex.pc >= exercise_base && dut.u_cpu.id_ex.pc < exercise_base + 32'h4000 &&
        (dut.u_cpu.md_start || dut.u_cpu.md_busy || dut.u_cpu.md_hold || dut.u_cpu.md_consume))
      $fdisplay(exercise_file, "M %08x %08x %x %x %x %x %x %x", dut.u_cpu.id_ex.pc, exercise_tick,
                dut.u_cpu.md_start, dut.u_cpu.md_busy, dut.u_cpu.md_hold,
                dut.u_cpu.md_done, dut.u_cpu.md_consume, dut.cpu_step);
    if (pc_mem >= exercise_base && pc_mem < exercise_base + 32'h4000) begin
      if (dut.u_cpu.u_state_unit.we)
        $fdisplay(exercise_file, "S %08x %08x %08x %x %x", pc_mem, dut.u_cpu.acc_state,
                  dut.u_cpu.u_state_unit.wdata, dut.cpu_step, dut.u_cpu.trap_taken);
      if (dut.u_cpu.u_active && dut.cpu_mem_step && dut.u_cpu.mem_ready)
        $fdisplay(exercise_file, "U %08x %08x %x %x %x %x", pc_mem, dut.cpu_mem_addr,
                  dut.cpu_mem_we, dut.cpu_mem_sel, dut.u_cpu.u_last_beat, dut.cpu_step);
    end
  end
`endif
"""
    tb.write_text(head + observer + end + tail, encoding="utf-8")


def check_multicycle(rows, events):
    # start 当拍也要冻结。done 后允许因其他单元阻塞而等待 consume。
    index = 0
    active = finished = False
    previous = None
    for pc, tick, start, busy, hold, done, consume, step in events:
        if index == len(rows) or pc != int(rows[index]["pc"], 16):
            raise RuntimeError(f"多周期单元意外活动或等待期间 PC 改变，PC={pc:#010x}")
        if previous is not None and tick != previous + 1:
            raise RuntimeError(f"多周期等待中断，周期 {previous}→{tick}，{describe(rows[index])}")
        previous = None if consume else tick
        if (busy != active or (start and active) or (done and not busy) or
                (finished and not done) or hold != (not done) or
                (consume and not done) or step != consume):
            raise RuntimeError(f"多周期握手错误，start/busy/hold/done/consume/step="
                               f"{start}/{busy}/{hold}/{done}/{consume}/{step}，{describe(rows[index])}")
        active = (active or start) and not consume
        finished = done and not consume
        index += consume
    if index != len(rows):
        raise RuntimeError(f"缺少多周期启动或完成记录，{describe(rows[index])}")


def check_units(program, units):
    k = program.spec[0]
    unit = {"M": "M", "STATE": "S", "UL": "U", "US": "U"}.get(k)
    for name, records in units.items():
        if name != unit and records:
            raise RuntimeError(f"出现意外的 {name} 单元活动，PC={records[0][0]:#010x}")
    if k == "M":
        check_multicycle(program.rows, units["M"])
        return
    if k not in ("STATE", "UL", "US"):
        return
    # 每项配套一条状态写入或一至两条总线握手，按顺序逐个比较。
    state = k == "STATE"
    events = iter(units["S" if state else "U"])
    fields = "PC/旧状态/新状态/提交/异常" if state else "PC/地址/写使能/字节掩码/末拍/提交"
    for row in program.rows:
        pc = int(row["pc"], 16)
        if state:
            expected = [(pc, int(row["state_before"], 16), int(row["state_after"], 16), 1, 0)]
        else:
            addr = int(row["address"], 16)
            base, lane = addr & ~3, addr & 3
            write = int(k == "US")
            mask = (15 << lane) & 15 if write else 15
            last = int(lane == 0)
            expected = [(pc, base, write, mask, last, last)]
            if lane:
                expected.append((pc, base + 4, write, (1 << lane) - 1 if write else 15, 1, 1))
        for want in expected:
            actual = next(events, None)
            if actual != want:
                def fmt(values):
                    return "/".join(hex(x) for x in values) if values else "缺少记录"
                raise RuntimeError(f"{fields} 应为 {fmt(want)}，实际 {fmt(actual)}，{describe(row)}")
    extra = next(events, None)
    if extra is not None:
        raise RuntimeError(f"重复或多余的{fields}记录，PC={extra[0]:#010x}")


def check_commit(spec, row, signals):
    write, rd, value, req, store, addr, sel, data = signals
    expected = int(row["expected"], 16)
    if row["rd"] in (0, "-"):
        if write and rd:
            raise RuntimeError(f"意外写入 x{rd}，{describe(row)}")
    elif not write or (rd, value) != (row["rd"], expected):
        got = f"x{rd}=0x{value:08x}" if write else "未写回"
        raise RuntimeError(f"写回不符，实际 {got}，{describe(row)}")
    if spec[0] not in ("L", "S"):
        return
    address = int(row["address"], 16)
    lane = address % 4
    mask = ((1 << spec[2]) - 1) << lane
    if not req or (store, addr, sel) != (spec[0] == "S", address, mask):
        raise RuntimeError(f"访存不符，req={req} we={store} 地址={addr:#010x} "
                           f"掩码={sel:#x}（应为 {mask:#x}），{describe(row)}")
    byte_mask = ((1 << (8 * spec[2])) - 1) << (lane * 8)
    if store and (data ^ expected) & byte_mask:
        raise RuntimeError(f"写入字节不符，数据={data:#010x} 掩码={sel:#x}，{describe(row)}")


def check_trace(trace, program, check_protocol=True):
    # 避免把错误跳过若干用例后写出的通过码当成成功。
    pcs = {int(r["pc"], 16): r for r in program.rows}
    events = []
    units = {"M": [], "S": [], "U": []}
    for line in trace.read_text().splitlines():
        data = line.split()
        if data[0] in units:
            units[data[0]].append(tuple(int(x, 16) for x in data[1:]))
        else:
            events.append(tuple(int(x, 16) for x in data))
    completed = 0
    for i, (pc, word, *signals) in enumerate(events):
        if pc in program.wrong_pcs:
            raise RuntimeError(f"错误路径指令被提交，PC={pc:#010x}")
        if pc not in pcs:
            continue
        row = pcs[pc]
        if completed + 1 != row["id"] or word != int(row["word"], 16):
            raise RuntimeError(f"执行顺序或机器码不符，下一组应为 #{completed+1}，实际 PC={pc:#x} 指令={word:#010x}")
        if signals:
            check_commit(program.spec, row, signals)
        if row["offset"]:
            target = pc + (row["offset"] if int(row["expected"], 16) else 4)
            if i+1 == len(events) or events[i+1][0] != target:
                raise RuntimeError(f"分支下一条 PC 应为 {target:#x}，{describe(row)}")
        completed += 1
    if completed != len(pcs):
        raise RuntimeError(f"未执行到全部测试，缺少 {describe(program.rows[completed])}")
    if check_protocol:
        check_units(program, units)


def test_program(reg, sim, work, program, monitor, check_protocol=True):
    case = reg.Case("custom", "newinst", PASS, monitor=monitor, cycles=100_100)
    trace = work / "newinst.trace"
    trace.unlink(missing_ok=True)
    try:
        reg.simulate(sim, work, case, program.binary(), False)
    except RuntimeError as err:
        log = str(err)
        trap = re.search(r"TRAP cause=(\d+) pc=(0x[0-9a-f]+).*", log, re.I)
        if trap:
            row = next((r for r in program.rows if r["pc"] == trap[2]), None)
            if row:
                print("  " + describe(row))
            if trap[1] == "2":
                print("  非法指令。检查题目编码、译码分支，以及本次测试指向的工程。")
            print("  " + trap[0])
            return False
        number = got(log)
        part = ""
        if number and program.spec[0] in ("UL", "US") and 0x200 < number <= 0x200 + len(program.rows):
            number -= 0x200
            part = "前递"
        elif program.spec[0] == "US" and number:
            part = "低字"
            if 0x400 < number <= 0x400 + len(program.rows):
                number -= 0x400
                part = "高字"
        if not number or number > len(program.rows):
            pc = re.search(r"timeout .*?pc=(0x[0-9a-f]+)", log, re.I)
            if pc:
                near = [r for r in program.rows if int(r["pc"], 16) <= int(pc[1], 16)]
                if near:
                    print("  超时 PC 附近 " + describe(near[-1]))
            print(log)
            return False
        print("  首个失败用例 " + describe(program.rows[number - 1], part))
        # 第二次只重放仿真，复用同一个仿真器，取回完整 32 位错误结果。
        try:
            reg.simulate(sim, work, case, program.binary(actual=True), False)
            actual = PASS
        except RuntimeError as replay:
            actual = got(str(replay))
            if actual is None:
                print(replay)
        if actual is not None:
            print(f"  读取结果 0x{actual:08x}，有符号值 {s32(actual)}")
        return False
    try:
        check_trace(trace, program, check_protocol)
    except (OSError, RuntimeError) as err:
        print(f"  执行记录异常，{err}")
        return False
    return True


def run(args, batches):
    # 与命令行 regression.py --program 使用同一套快照、编译、UART 与 SRAM 检查。
    sys.dont_write_bytecode = True
    sys.path.insert(0, str(ROOT))
    import regression as reg

    modes = ("lite", "full") if args.mode == "both" else (args.mode,)
    paths = ("bare", "v1") if args.all else (("v1",) if args.monitor else ("bare",))
    success = True
    with tempfile.TemporaryDirectory(prefix="cod68-inst-") as tmp:
        work = Path(tmp)
        sources = reg.snapshot(args.project, work)
        protocol = not args.functional_only and any(
            batch["bare"].spec[0] in ("M", "STATE", "UL", "US") for batch in batches.values())
        if protocol and not reg.EXT_MODULES <= {p.name for p in sources[0]}:
            raise ValueError("内部信号检查需要 exam 四个扩展单元。其他工程可使用 --functional-only")
        if args.functional_only and not args.all:
            # 允许改过内层信号名的工程单独运行功能测试。--all 保留原回归的断言。
            tb = work / "tb_exam.sv"
            tb.write_text("`undef TEST_EXTENSIONS\n" + tb.read_text(encoding="utf-8"), encoding="utf-8")
        results = not args.functional_only and any(key in GROUPS["standard"] for key in batches)
        add_trace(work, protocol, results)
        if args.all:
            opts = argparse.Namespace(assemble=False, refresh_images=False, project=args.project)
            available = reg.cases_for(args.project) if hasattr(reg, "cases_for") else reg.CASES
            binaries = reg.programs(opts, [c for c in available if c.mode in (*modes, "both")], work)
        for mode in modes:
            print(f"\n[{mode.upper()}] 编译当前 RTL", flush=True)
            try:
                sim = reg.build(work, sources, mode, args.jobs)
            except RuntimeError as err:
                print(f"FAIL  编译失败\n{err}")
                success = False
                continue
            for path in paths:
                label = "V1 串口" if path == "v1" else "裸机"
                print(f"  开始{label}专项测试 ...", flush=True)
                for name, programs in batches.items():
                    prog = programs[path]
                    ok = test_program(reg, sim, work, prog, path == "v1", protocol)
                    detail = ""
                    if ok and protocol:
                        detail = {"M": " 启动/停顿/完成", "STATE": " 状态写入",
                                  "UL": " 读地址/掩码/拍数", "US": " 写地址/掩码/拍数"}.get(prog.spec[0], "")
                    print(f"  {'PASS' if ok else 'FAIL'}  {label} {name.upper()}" +
                          (f"  {len(prog.rows)}/{len(prog.rows)}{detail}" if ok else ""), flush=True)
                    success &= ok
            if args.all:
                cases = [c for c in available if c.mode in ("both", mode)]
                passed = 0
                for case in cases:
                    try:
                        reg.simulate(sim, work, case, binaries[case.name], False)
                        passed += 1
                    except RuntimeError as err:
                        print(f"  FAIL  {case.name}  {err}")
                print(f"  原有回归 {passed}/{len(cases)}", flush=True)
                success &= passed == len(cases)
    return success


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("names", nargs="*", type=str.lower, metavar="INST",
                        help="标准 RV32 指令名，大小写均可，多个名称用空格分隔。省略时读取顶部自填题")
    parser.add_argument("--list", action="store_true", help="列出 84 条标准指令和原有 19 条组内指令")
    parser.add_argument("--preset", nargs="+", type=str.lower, metavar="NAME",
                        help="原有预设、标准指令或分组。all 选原有 19 条，standard 选标准 84 条")
    parser.add_argument("--functional-only", action="store_true", help="跳过扩展单元内部握手检查，保留程序和 PC 自检")
    parser.add_argument("--mode", choices=("lite", "full", "both"), help="默认 lite，--all 时默认 both")
    path = parser.add_mutually_exclusive_group()
    path.add_argument("--monitor", action="store_true", help="通过监控程序 V1 测试")
    path.add_argument("--all", action="store_true", help="裸机、V1 和原有回归，默认同时测试两种配置")
    path.add_argument("--generate-only", action="store_true", help="只生成 .S、.bin、.csv，不需要 Verilator")
    parser.add_argument("--random", type=int, default=8, help="额外随机向量数，默认 8")
    parser.add_argument("--seed", type=lambda x: int(x, 0), default=68, help="可复现的随机种子，默认 68")
    parser.add_argument("--project", type=Path, default=ROOT, help="待测工程，默认脚本所在目录")
    parser.add_argument("--out", type=Path, default=ROOT / "build/newinst", help="生成目录，默认 build/newinst")
    parser.add_argument("--jobs", type=int, default=6)
    args = parser.parse_args()
    if args.list:
        list_presets()
        return 0
    if not 0 <= args.random <= 256 or args.jobs < 1:
        parser.error("--random 取 0..256，--jobs 至少为 1")
    args.mode = args.mode or ("both" if args.all else "lite")
    args.project = args.project.resolve()
    start = time.monotonic()
    selected = resolve_names(args.names, args.preset)
    if not selected:
        selected["custom"] = ENCODING, calc
    batches = {}
    print(f"工程 {args.project}，随机种子 {args.seed}")
    if args.functional_only:
        print("仅做功能与执行顺序检查，跳过扩展单元内部握手检查")
    if args.preset and "standard" in args.preset:
        print("标准预设包含当前工程尚未实现的指令。选题验证可直接输入单条指令名")
    for key in sorted(AMBIGUOUS.intersection(args.preset or ())):
        print(f"提示：--preset {key} 选择组内 0x0b。标准 0x33 请用 python3 newinst.py {key.upper()}")
    for name, (encoding, fn) in selected.items():
        spec = layout(encoding)
        custom = name == "custom"
        tests = vectors(spec[0], args.random, args.seed, EXTRA if custom else ())
        if name in GROUPS["standard"]:
            tests.extend(standard_cases(spec))
        if len(tests) > 300:
            raise ValueError("每批最多 300 组，请减少随机用例或 EXTRA")
        programs = {key: Program(spec, tests, key == "v1", fn) for key in ("bare", "v1")}
        folder = args.out if custom else args.out / name
        folder.mkdir(exist_ok=True, parents=True)
        for key, program in programs.items():
            program.export(folder, key)
        batches[name] = programs
        print(f"{name.upper():10} {encoding}，opcode=0x{encoding[1]:02x}，{len(programs['bare'].rows)} 组")
        if len(selected) == 1:
            print(describe(programs["v1" if args.monitor else "bare"].rows[0]))
            print(f"输出目录 {folder.resolve()}")
    if len(selected) > 1:
        print(f"共 {len(selected)} 条，用例表、汇编和机器码已保存到 {args.out.resolve()}", flush=True)
    if args.generate_only:
        print("仅生成，未运行仿真")
        return 0
    ok = run(args, batches)
    print(f"\n{'PASS' if ok else 'FAIL'}  总用时 {time.monotonic()-start:.2f} s")
    return 0 if ok else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, TypeError, ImportError, RuntimeError, OSError) as error:
        sys.exit(f"FAIL  {error}")
