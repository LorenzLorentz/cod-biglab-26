#!/usr/bin/env python3
"""第 68 组新指令自测。与 regression.py 放在一起，运行 python3 newinst.py。"""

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
# 寄存器按无符号读。带符号比较用 s32(a) < s32(b)。寄存器移位用 a << (b & 31)。
# L 的 a 是无符号子字，S 的 a 是 rs2，均以 b 为寻址偏移。U 的 EXTRA 填 (0, imm20)。
# 可选。追加指定输入对，例如 [(17, 25), (17, -1)]。ONE 的 b 填 0。
EXTRA = []

# ===== 以下是生成器和仿真入口 =====
import argparse
import csv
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
FIELDS = {"R": 4, "I": 3, "IU": 3, "I5": 4, "ONE": 4, "B": 3, "U": 2, "L": 3, "S": 3}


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


def field(label, x, bits):
    if type(x) is not int or not 0 <= x < (1 << bits):
        raise ValueError(f"{label} 应为 {bits} 位整数，收到 {x!r}。二进制请加 0b 前缀")
    return x


def layout():
    if not isinstance(ENCODING, (tuple, list)) or not ENCODING:
        raise ValueError('ENCODING 示例 ("I", 0x13, 0b100)')
    k = str(ENCODING[0]).upper()
    if k not in FIELDS or (len(ENCODING) != FIELDS[k] and not (k in ("L", "S") and len(ENCODING) == 4)):
        raise ValueError(f"编码格式或字段数错误 {ENCODING}，请对照文件顶部示例")
    op = field("opcode", ENCODING[1], 7)
    if op & 3 != 3:
        raise ValueError("请填完整的 7 位 opcode，最低两位应为 11")
    f3 = field("funct3", ENCODING[2], 3) if k != "U" else 0
    tail = 0
    if k in ("R", "I5"):
        tail = field("funct7", ENCODING[3], 7)
    if k == "ONE":
        tail = field("固定 imm12", ENCODING[3], 12)
    if k in ("L", "S"):
        tail = ENCODING[3] if len(ENCODING) == 4 else 4
        if type(tail) is not int or tail not in (1, 2, 4):
            raise ValueError("L/S 最后一项是访存宽度，取 1、2 或 4 字节")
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
    if k == "R":
        return itype(base, rd, 5, (tail << 5) | 6)
    if k == "B":
        return branch(base, 5, 6, off)
    if k == "U":
        return b | (rd << 7) | base
    if k == "S":
        return stype(base, 5, 6, b)
    imm = tail if k == "ONE" else (tail << 5) | b if k == "I5" else b
    return itype(base, rd, 5, imm)


def vectors(k, count, seed):
    rng = random.Random(seed)
    vals = [17, 0, 1, MASK, 17, 17, 0x80000000, 0x7fffffff, 0xaaaaaaaa,
            0x55555555, 0x89abcdef, 0x01234567, 0x10000, 0x80, 0xfffffffe, 0x155]
    if k in ("R", "B"):
        pairs = [(17, 25), (0, 0), (1, 0), (0, 1), (1, 1), (MASK, 1), (1, MASK),
                 (MASK, MASK), (0x80000000, 0x7fffffff), (0x7fffffff, 0x80000000),
                 (0xaaaaaaaa, 0x55555555), (0x55555555, 0xaaaaaaaa),
                 (0x89abcdef, 0), (0x80000001, 31), (0x80000001, 32), (0x12345678, 4)]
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
    for a, b in EXTRA:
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
    elif k != "S":
        a, b = pairs[0]
        if k != "U":
            tests += [(a, b, "rd=rs1"), (a, b, "lw→rs1")]
        if k == "R":
            tests += [(a, b, "rd=rs2"), (a, b, "lw→rs2")]
        tests += [(a, b, "结果→sw"), (a, b, "rd=x0")]
    return tests


class Program:
    def __init__(self, spec, tests, monitor):
        self.origin = 0x80100000 if monitor else 0x80000000
        self.words, self.notes, self.rows, self.exits = [], [], [], []
        self.li(8, 0x80400000)
        for n, (a, b, kind) in enumerate(tests, 1):
            self.case(spec, n, a, b, kind)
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
            value = calc(a, b)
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
            if k in ("R", "B"):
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
        self.rows.append(dict(id=n, test=kind, a=f"0x{a:08x}", b=b if k not in ("R", "B", "U") else f"0x{b:08x}",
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
        self.li(9, want)
        self.emit(branch(0x63, 7, 9, 12), "beq x7, x9, +12  通过后继续")
        self.li(10, n)
        self.exits.append(len(self.words))
        self.emit(0, "j finish  失败")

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


def describe(row):
    extra = "off=" + str(row["offset"]) if row["offset"] else "rd=" + str(row["rd"])
    if row["address"]:
        extra += "  addr=" + row["address"]
    return (f"#{row['id']} {row['test']}  a={row['a']}  b={row['b']}  {extra}  "
            f"PC={row['pc']}  .word {row['word']}  预期={row['expected']}")


def got(log):
    match = re.search(r"got 0x([0-9a-f]+), expected", log, re.I)
    return int(match[1], 16) if match else None


def add_trace(work):
    # 只在 regression.snapshot 产生的临时仿真台中记录程序的 MEM 级 PC 和指令。
    tb = work / "tb_exam.sv"
    head, end, tail = tb.read_text(encoding="utf-8").rpartition("endmodule")
    if not end or "module tb_exam;" not in head:
        raise ValueError("请使用 exam 分支随附的 regression/tb_exam.sv")
    observer = """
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
      $fdisplay(exercise_file, "%08x %08x", pc_mem, op);
  end
  final if (exercise_file != 0) $fclose(exercise_file);
"""
    tb.write_text(head + observer + end + tail, encoding="utf-8")


def check_trace(trace, program):
    # 避免把错误跳过若干用例后写出的通过码当成成功。
    pcs = {int(r["pc"], 16): r for r in program.rows}
    events = [tuple(int(x, 16) for x in line.split()) for line in trace.read_text().splitlines()]
    completed = 0
    for i, (pc, word) in enumerate(events):
        if pc not in pcs:
            continue
        row = pcs[pc]
        if completed + 1 != row["id"] or word != int(row["word"], 16):
            raise RuntimeError(f"执行顺序或机器码不符，下一组应为 #{completed+1}，实际 PC={pc:#x} 指令={word:#010x}")
        if row["offset"]:
            target = pc + (row["offset"] if int(row["expected"], 16) else 4)
            if i+1 == len(events) or events[i+1][0] != target:
                raise RuntimeError(f"分支下一条 PC 应为 {target:#x}，{describe(row)}")
        completed += 1
    if completed != len(pcs):
        raise RuntimeError(f"未执行到全部测试，缺少 {describe(program.rows[completed])}")


def test_program(reg, sim, work, program, monitor):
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
        if not number or number > len(program.rows):
            pc = re.search(r"timeout .*?pc=(0x[0-9a-f]+)", log, re.I)
            if pc:
                near = [r for r in program.rows if int(r["pc"], 16) <= int(pc[1], 16)]
                if near:
                    print("  超时 PC 附近 " + describe(near[-1]))
            print(log)
            return False
        print("  首个失败用例 " + describe(program.rows[number - 1]))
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
        check_trace(trace, program)
    except (OSError, RuntimeError) as err:
        print(f"  执行记录异常，{err}")
        return False
    return True


def run(args, programs):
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
        add_trace(work)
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
                prog = programs[path]
                label = "V1 串口" if path == "v1" else "裸机"
                print(f"  开始{label}专项测试 ...", flush=True)
                ok = test_program(reg, sim, work, prog, path == "v1")
                print(f"  {'PASS' if ok else 'FAIL'}  {label}" +
                      (f"  {len(prog.rows)}/{len(prog.rows)}" if ok else ""), flush=True)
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
    if not 0 <= args.random <= 256 or args.jobs < 1:
        parser.error("--random 取 0..256，--jobs 至少为 1")
    args.mode = args.mode or ("both" if args.all else "lite")
    args.project = args.project.resolve()
    start = time.monotonic()
    spec = layout()
    tests = vectors(spec[0], args.random, args.seed)
    if len(tests) > 300:
        raise ValueError("每批最多 300 组，请减少随机用例或 EXTRA")
    programs = {key: Program(spec, tests, key == "v1") for key in ("bare", "v1")}
    args.out.mkdir(exist_ok=True, parents=True)
    for name, program in programs.items():
        program.export(args.out, name)
    print(f"工程 {args.project}\n编码 {ENCODING}，{len(tests)} 组，随机种子 {args.seed}")
    print(describe(programs["v1" if args.monitor else "bare"].rows[0]))
    print(f"用例表、汇编和机器码已保存到 {args.out.resolve()}", flush=True)
    if args.generate_only:
        print("仅生成，未运行仿真")
        return 0
    ok = run(args, programs)
    print(f"\n{'PASS' if ok else 'FAIL'}  总用时 {time.monotonic()-start:.2f} s")
    return 0 if ok else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, TypeError, ImportError, RuntimeError, OSError) as error:
        sys.exit(f"FAIL  {error}")
