#!/usr/bin/env python3
"""本组 thinpad_top 的 RTL 回归。默认测试同一份代码的 Lite 和 Full。"""
import argparse
import hashlib
import json
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent
SUITE = ROOT / "regression"
IMAGES = SUITE / "images"
sys.dont_write_bytecode = True
sys.path.insert(0, str(SUITE))
from isa import BASE_ISA, EXT_ISA, ISA, REQUIRED, CAUSES, IRQS, executed


@dataclass(frozen=True)
class Case:
    name: str
    description: str
    expected: int
    traps: tuple = ()
    mode: str = "both"
    cycles: int = 100_000
    monitor: bool = False


# traps 依次为 cpu_top.mem_exc_cause 的 5 位值。中断为 16 + 中断号。
BASE_CASES = [
    Case("lab5", "Lab 5 求和 5050 和串口 done!", 5050, cycles=1_000_000),
    Case("alu", "23 条运算、比较、移位和高位立即数指令", 0x68000001),
    Case("branches", "六种分支双向比较、预测命中和误预测恢复", 0x68000002),
    Case("memory", "双 SRAM 各字节通道、扩展、边界和负偏移", 0x68000008),
    Case("dependencies", "寄存器 x0..x31、双源前递优先级和写回", 0x6800000c),
    Case("regression", "原裸机回归、位操作、部分写和 x0", 0x68),
    Case("pressure", "前递、load-use、跳转冲刷和自修改代码", 0x68c0de42),
    Case("cache", "I/D 命中与回填、冲突、写缓冲填满与回绕", 0x6800cafe),
    Case("csr_map", "CSR 复位、固定读值和写掩码", 0x6800000a),
    Case("privcheck", "原特权回归、非法指令和大页", 0x6832, (2,)),
    Case("privilege", "六种 CSR 指令、M/U 权限、精确异常与返回", 0x68000003,
         (2, 3, 11, 2, 2, 4, 4, 6, 6, 0, 5, 7, 1, 2, 2, 2, 8)),
    Case("vm", "Sv32 大小页、I/D TLB、重映射与页故障", 0x68000004,
         (15, 13, 13, 13, 15, 13, 13, 13, 13, 5, 8, 12)),
    Case("timer", "CLINT、计时进位、直达和向量中断", 0x68000005, (23,) * 3),
    Case("uart_irq", "UART 外部中断和 18 字节回显", 0, (27,) * 18, cycles=300_000),
    Case("priority", "外部与定时中断同时就绪、优先级和重放", 0x68000009, (27, 23)),
    Case("monitor", "监控程序 V1 串口 W/D/A/G/D 执行原回归", 0x68, monitor=True),
    Case("absent", "Lite 关闭的 NPU、视频读写访问错误及恢复", 0x68000007, (5, 7, 5, 7), "lite"),
    Case("full_peripherals", "NPU 完成位清除、视频 ID 和背景色", 0x268, mode="full"),
    Case("video_patterns", "四种图样、3200 个像素和行同步", 0x6800000b,
         mode="full", cycles=20_000),
    Case("peripherals", "矩阵乘加、DMA、缓存可见性和 1600 个 RGB332 像素",
         0x68000006, mode="full", cycles=850_000),
]
EXT_CASES = [
    Case("comb", "旋转、大小比较、置位计数、位反转及前递", 0x68000010),
    Case("muldiv", "RV32M 乘除余数、特殊值及连续相关运算", 0x68000011),
    Case("sacc", "累加状态、连续依赖、暂停与异常冲刷", 0x68000012, (2, 2, 5)),
    Case("unaligned", "跨字加载和存储、字节掩码、跨 SRAM", 0x68000013),
    Case("unaligned_fault", "跨页、两拍访问异常与重试", 0x68000014, (5, 7, 5, 7, 13, 15, 13, 15)),
    Case("ext_forward", "跨字暂停时保留 WB 前递、混合流水线依赖", 0x68000015),
    Case("predict_mul", "已预测跳转改写为 MUL 后仍执行乘法", 0x68000016),
    Case("predict_sacc", "已预测跳转改写为 SACC 后冲掉错误路径", 0x68000017),
    Case("ext_v1", "监控程序 V1 串口执行全部 19 条扩展", 0x68000018, monitor=True),
]
CASES = BASE_CASES + EXT_CASES
EXT_MODULES = {"comb_unit.sv", "multi_cycle_unit.sv", "state_unit.sv", "unaligned_mem.sv"}


def cases_for(project):
    # 允许显式指定旧版 dev 或 Lite 做对照。只缺部分文件应报告工程配置错误。
    tree = ET.parse(project / "thinpad_top.xpr")
    present = {Path(n.get("Path")).name for n in tree.findall(".//FileSet[@Name='sources_1']/File")}
    if EXT_MODULES <= present:
        return CASES
    if EXT_MODULES & present or project == ROOT:
        raise ValueError(f"工程缺少扩展模块 {sorted(EXT_MODULES - present)}")
    print("当前指定的是旧工程，仅运行原 51 条指令对应的测试。")
    return BASE_CASES


FIRMWARE = {
    "lab5.bin": "8392d6a970b8328a43dccb2ad5fec5d5bcb92f14e9fffefdffe0560fa3910eef",
    "kernel-5736926b5353.bin": "5736926b5353079194a22f3ff78181155ae57627df48816d1e9cfad02a0268bb",
}


def run(cmd, work, timeout=60):
    try:
        res = subprocess.run(cmd, cwd=work, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise RuntimeError(f"{cmd[0]} 超过 {timeout} 秒") from None
    if res.returncode:
        raise RuntimeError(f"{cmd[0]} 退出码 {res.returncode}\n{res.stdout.strip()}")
    return res.stdout


def firmware(name):
    data = (IMAGES / name).read_bytes()
    if hashlib.sha256(data).hexdigest() != FIRMWARE[name]:
        raise ValueError(f"{name} 校验失败")
    return data


def assemble(source, monitor, work):
    if source.suffix.lower() == ".bin":
        return source.read_bytes()
    prefixes = ("riscv64-elf-", "riscv64-unknown-elf-", "riscv64-linux-gnu-",
                "riscv32-unknown-elf-", "riscv32-elf-")
    prefix = next((p for p in prefixes if all(shutil.which(p + t) for t in ("as", "ld", "objcopy"))), None)
    if prefix is None:
        raise RuntimeError(f"汇编 {source.name} 需要 RISC-V GNU binutils，请检查 as、ld、objcopy")
    addr = "0x80100000" if monitor else "0x80000000"
    run([prefix+"as", "-march=rv32i_zicsr", "-mabi=ilp32", "--defsym", f"MONITOR={int(monitor)}",
         "-o", "prog.o", str(source)], work)
    run([prefix+"ld", "-m", "elf32lriscv", "--no-relax", "-Ttext="+addr, "-e", "_start",
         "-o", "prog.elf", "prog.o"], work)
    run([prefix+"objcopy", "-O", "binary", "prog.elf", "prog.bin"], work)
    return (work / "prog.bin").read_bytes()


def source_of(case, project):
    if case.name == "uart_irq":
        sample = project / "software/uart/uart_rx_irq.S"
        return sample if sample.is_file() else SUITE / "tests/uart_irq.S"
    name = "regression" if case.name == "monitor" else case.name
    return SUITE / "tests" / (name + ".S")


def fingerprint(source, case):
    # 兼容 Git 的 CRLF 转换，修改用例、链接入口或汇编参数时避免使用旧镜像。
    return hashlib.sha256(f"rv32i_zicsr-1-{int(case.monitor)}\n".encode() +
                          source.read_bytes().replace(b"\r\n", b"\n")).hexdigest()


def programs(args, cases, work):
    manifest = IMAGES / "manifest.json"
    index = json.loads(manifest.read_text()) if manifest.exists() else {}
    binaries = {}
    for case in cases:
        if case.name == "lab5":
            binaries[case.name] = firmware("lab5.bin")
            continue
        if case.name == "custom":
            binaries[case.name] = assemble(args.program.resolve(), case.monitor, work)
            continue
        src = source_of(case, args.project)
        digest = fingerprint(src, case)
        target = IMAGES / (case.name + ".bin")
        saved = index.get(case.name, {})
        if (not args.refresh_images and not args.assemble and saved.get("source") == digest
                and target.exists()):
            data = target.read_bytes()
            if hashlib.sha256(data).hexdigest() != saved["binary"]:
                raise ValueError(f"{target.name} 校验失败，可用 --assemble 从源码重建并仿真")
        else:
            data = assemble(src, case.monitor, work)
            if args.refresh_images:
                target.write_bytes(data)
                index[case.name] = {"source": digest, "binary": hashlib.sha256(data).hexdigest()}
        binaries[case.name] = data
    if args.refresh_images:
        manifest.write_text(json.dumps(index, indent=2, sort_keys=True) + "\n")
    return binaries


def snapshot(project, work):
    # 同时测试时也只取一次源文件快照，两个配置只改临时目录中的顶层宏。
    tree = ET.parse(project / "thinpad_top.xpr")
    src = project / "thinpad_top.srcs"
    rtl = []
    for node in tree.findall(".//FileSet[@Name='sources_1']/File"):
        path = node.get("Path")
        if not path.endswith((".v", ".sv")):
            continue
        if not path.startswith("$PSRCDIR/") or ".." in Path(path).parts:
            raise ValueError(f"请检查 XPR 设计源文件路径 {path}")
        rtl.append(Path("src") / path.removeprefix("$PSRCDIR/"))
    top = Path("src/sources_1/new/thinpad_top.sv")
    if top not in rtl:
        raise ValueError("XPR 的 sources_1 缺少 thinpad_top.sv")
    shutil.copytree(src, work / "src", ignore=shutil.ignore_patterns("*.dcp", "*.runs", "*.cache"))
    # Verilator 的 Makefile 对工程目录中的空格较敏感，编译命令只传临时目录相对路径。
    shutil.copyfile(SUITE / "tb_exam.sv", work / "tb_exam.sv")
    shutil.copyfile(SUITE / "tests/video_check.svh", work / "video_check.svh")
    shutil.copyfile(SUITE / "tests/extension_check.svh", work / "extension_check.svh")
    for file in rtl:
        if not (work / file).is_file():
            raise ValueError(f"找不到 XPR 引用的 {file}")
    return rtl, top, (work / top).read_bytes()


def build(work, sources, mode, jobs):
    rtl, top, data = sources
    match = rb"(?m)^[ \t]*(?://[ \t]*)?(\x60define[ \t]+COD68_EXAM_LITE\b)"
    updated, count = re.subn(match, (b"// " if mode == "full" else b"") + rb"\1", data)
    if count != 1 and not (count == 0 and mode == "full" and b"COD68_EXAM_" not in data):
        raise ValueError("请在带唯一 COD68_EXAM_LITE 开关的工程运行，原版 dev 仅支持 --mode full")
    (work / top).write_bytes(updated)
    obj = f"obj_{mode}"
    cmd = ["verilator", "--binary", "--timing", "-j", str(jobs), "--timescale", "1ns/1ps",
           "-Wno-fatal", "-Wno-lint", "-Wno-style", "--top-module", "tb_exam",
           "-Mdir", obj, "-o", "sim", "-Isrc/sources_1/new"]
    if mode == "full":
        cmd += ["-DTEST_FULL"]
    if EXT_MODULES <= {path.name for path in rtl}:
        cmd += ["-DTEST_EXTENSIONS"]
    run([*cmd, "tb_exam.sv", *map(str, rtl)], work, 240)
    return work / obj / "sim"


def hex_file(path, data, limit):
    if not data or len(data) > limit or len(data) % 4:
        raise ValueError(f"{path.name} 需要 4 字节对齐，大小 1..{limit} B")
    path.write_text("".join(f"{word:08x}\n" for word, in struct.iter_unpack("<I", data)))


def simulate(sim, work, case, data, verbose):
    cycles = case.cycles
    if case.monitor:
        hex_file(work / "user.hex", data, 16384)
        cycles += 1_000_000 + len(data) * 5000
        base = firmware("kernel-5736926b5353.bin")
    else:
        base = data
    hex_file(work / "base.hex", base, 4 * 1024 * 1024)
    mode = "monitor" if case.monitor else case.name
    address = 0x80000100 if mode == "lab5" else 0x80400000
    mask = sum(1 << cause for cause in set(case.traps))
    cmd = [str(sim), f"+MODE={mode}", f"+ADDR={address:08x}", f"+TRAPS={mask:x}",
           f"+EXPECT={case.expected:08x}", f"+CYCLES={cycles}", f"+WORDS={len(data)//4}"]
    if case.name == "peripherals":
        cmd.append("+VIDEO_CHECK")
    if case.name == "video_patterns":
        cmd.append("+PATTERN_CHECK")
    if case.name == "ext_v1":
        cmd.append("+USER_TRACE")
    trace = work / "trace.txt"
    required = set(REQUIRED.get(case.name, "").split())
    if required:
        trace.unlink(missing_ok=True)
        cmd.append("+TRACE")
    try:
        log = run(cmd, work, 90)
    except RuntimeError as error:
        if case in EXT_CASES:
            raise RuntimeError(f"请对照 regression/tests/{case.name}.S 的检查编号\n{error}") from None
        match = re.search(r"ALU case 0x([0-9a-f]+)", str(error))
        if match:
            code = int(match[1], 16)
            if 0x100 <= code < 0x120:
                raise RuntimeError(f"CLZ 输入 1 << {code-0x100}\n{error}") from None
            for n, line in enumerate((SUITE / "tests/alu.S").read_text().splitlines(), 1):
                if re.search(rf"^\s*(?:rr|ri|ext|pc_test|li\s+a0,)\s+0x{code:02x}\b", line):
                    raise RuntimeError(f"alu.S 第 {n} 行  {line.strip()}\n{error}") from None
        raise
    if verbose:
        print(log, end="", flush=True)
    traps = tuple(map(int, re.findall(r"^TRAP cause=(\d+)", log, re.M)))
    if traps != case.traps or f"PASS {mode} traps={len(case.traps)}" not in log:
        raise RuntimeError(f"陷阱序列 {traps}，预期 {case.traps}\n{log}")
    if case.name == "peripherals" and "1600 RGB332 pixels OK" not in log:
        raise RuntimeError("视频输出未完成检查")
    if case.name == "video_patterns" and "3200 RGB332 pixels" not in log:
        raise RuntimeError("视频图样未完成检查")
    seen = executed(trace) if required else set()
    if required - seen:
        raise RuntimeError(f"专项程序缺少执行记录 {sorted(required - seen)}")
    return {"instructions": sorted(seen), "traps": traps}


def test_mode(args, work, sources, binaries, mode, cases):
    start = time.monotonic()
    print(f"\n[{mode.upper()}] 编译 thinpad_top ...", flush=True)
    sim = build(work, sources, mode, args.jobs)
    print(f"编译用时 {time.monotonic() - start:.2f} s", flush=True)
    rows, seen, traps = [], set(), set()
    for case in cases:
        tick = time.monotonic()
        row = {"case": case.name, "description": case.description}
        try:
            metrics = simulate(sim, work, case, binaries[case.name], args.verbose)
            row.update(metrics, passed=True)
            seen.update(metrics["instructions"])
            traps.update(metrics["traps"])
            print(f"  PASS  {case.name:17} {case.description}", flush=True)
        except (RuntimeError, OSError, ValueError) as e:
            row.update(passed=False, error=str(e))
            print(f"  FAIL  {case.name:17} {case.description}\n{e}", flush=True)
        row["seconds"] = round(time.monotonic() - tick, 3)
        rows.append(row)
    passed = sum(row["passed"] for row in rows)
    complete = not (args.only or args.program or args.extensions)
    ok = passed == len(cases)
    elapsed = round(time.monotonic() - start, 2)
    print(f"[{mode.upper()}] {passed}/{len(rows)} 通过，耗时 {elapsed:.2f} s")
    if args.extensions or (complete and any(c in EXT_CASES for c in cases)):
        print(f"  扩展指令 {len(seen & EXT_ISA)}/{len(EXT_ISA)}")
        ok &= EXT_ISA <= seen
    if complete:
        target = ISA if any(c in EXT_CASES for c in cases) else BASE_ISA
        print(f"  指令 {len(seen)}/{len(target)}，同步异常 {len(traps & CAUSES)}/{len(CAUSES)}，"
              f"中断 {len(traps & IRQS)}/{len(IRQS)}")
        if seen != target or traps != CAUSES | IRQS:
            print(f"  缺少指令 {sorted(target-seen)}，缺少陷阱 {sorted((CAUSES | IRQS)-traps)}")
            ok = False
    return {"mode": mode, "passed": ok, "seconds": elapsed, "cases": rows,
            "instructions": sorted(seen), "trap_codes": sorted(traps)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", type=Path, default=ROOT, help="指定工程根目录，默认脚本所在目录")
    parser.add_argument("--mode", choices=("lite", "full", "both"), default="both")
    parser.add_argument("--jobs", type=int, default=6, help="并行编译数，默认 6")
    parser.add_argument("--verbose", action="store_true", help="显示仿真日志及陷阱明细")
    parser.add_argument("--report", type=Path, help="保存 JSON 结果")
    parser.add_argument("--assemble", action="store_true", help="从汇编源码重建用例，不使用预编译副本")
    select = parser.add_mutually_exclusive_group()
    select.add_argument("--list", action="store_true", help="列出用例")
    select.add_argument("--extensions", action="store_true", help="只运行四类新增单元的专项回归")
    select.add_argument("--only", nargs="+", choices=[c.name for c in CASES], help="只运行指定用例")
    select.add_argument("--refresh-images", action="store_true", help="用本工程汇编源码更新随附镜像")
    select.add_argument("--program", type=Path, help="运行自定义 .S 或 .bin，结果写入 0x80400000")
    parser.add_argument("--expect", type=lambda s: int(s, 0), help="自定义程序的 32 位预期值")
    parser.add_argument("--monitor", action="store_true", help="通过 V1 运行自定义程序，结尾用 ret")
    args = parser.parse_args()
    args.project = args.project.resolve()
    if args.list:
        for case in cases_for(args.project):
            print(f"{case.name:18} {case.mode:5} {case.description}")
        return 0
    if args.jobs < 1:
        parser.error("--jobs 至少为 1")
    if args.refresh_images and (args.project != ROOT or args.mode != "both"):
        parser.error("--refresh-images 仅用于当前工程的完整测试集")
    if args.program:
        if (args.program.suffix.lower() not in (".s", ".bin") or args.expect is None or
                not -(1 << 31) <= args.expect < 1 << 32):
            parser.error("自定义程序需 .S 或 .bin 文件和 --expect 32 位结果")
        cases = [Case("custom", args.program.name, args.expect & 0xffffffff,
                      monitor=args.monitor, cycles=100_100)]
    else:
        if args.expect is not None or args.monitor:
            parser.error("--expect 和 --monitor 仅配合 --program 使用")
        available = cases_for(args.project)
        if available == BASE_CASES and (args.extensions or any(c.name in (args.only or []) for c in EXT_CASES)):
            parser.error("该工程未加入 exam 分支的四个新增模块")
        cases = EXT_CASES if args.extensions else [c for c in available if not args.only or c.name in args.only]
    modes = ["lite", "full"] if args.mode == "both" else [args.mode]
    if args.only and any(c.mode not in modes + ["both"] for c in cases):
        parser.error("选择的用例与 --mode 不匹配，请用 --list 核对")
    cases = [c for c in cases if c.mode in modes + ["both"]]
    start = time.monotonic()
    results = []
    print(f"工程 {args.project}", flush=True)
    with tempfile.TemporaryDirectory(prefix="cod68-test-") as tmp:
        work = Path(tmp)
        binaries = programs(args, cases, work)
        if args.refresh_images:
            print("已更新 regression/images 下的汇编镜像和校验值")
            return 0
        sources = snapshot(args.project, work)
        for mode in modes:
            selected = [c for c in cases if c.mode in ("both", mode)]
            if not selected:
                continue
            try:
                results.append(test_mode(args, work, sources, binaries, mode, selected))
            except (RuntimeError, ValueError, OSError) as e:
                print(f"[{mode.upper()}] FAIL  {e}", flush=True)
                results.append({"mode": mode, "passed": False, "error": str(e)})
    ok = bool(results) and all(r["passed"] for r in results)
    elapsed = round(time.monotonic() - start, 2)
    if args.report:
        report = {"passed": ok, "seconds": elapsed, "results": results}
        args.report.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"\n{'PASS' if ok else 'FAIL'}  总耗时 {elapsed:.2f} s")
    return 0 if ok else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (RuntimeError, ValueError, OSError, ET.ParseError) as error:
        sys.exit(f"FAIL  {error}")
