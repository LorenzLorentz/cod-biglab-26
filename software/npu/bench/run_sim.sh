#!/usr/bin/env bash
# 在完整 SoC(Verilator)上跑 NPU benchmark.
#
# ./run_sim.sh # 64x64, v3a, 5 次
# ./run_sim.sh --full # 所有版本 x 所有规模
# ./run_sim.sh --ver v2 --size 32 # 单组
# REBUILD=1 ./run_sim.sh ... # 强制重新 Verilator 编译
#
# CFG_DATA 位域: [2:0] size_idx(4/8/16/32/64), [5:3] ver, [8:6] reps-1
set -euo pipefail

HERE=$(cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(cd "$HERE/../../.." && pwd)
BUILD="$ROOT/build/npu_bench"
SRC="$ROOT/thinpad_top.srcs/sources_1/new"

VER=${VER:-v3a}
SIZE=${SIZE:-64}
REPS=${REPS:-5}
FULL=${FULL:-0}
TIMEOUT=${TIMEOUT:-200000000}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --full) FULL=1; shift ;;
    --ver) VER=$2; shift 2 ;;
    --size) SIZE=$2; shift 2 ;;
    --reps) REPS=$2; shift 2 ;;
    --timeout) TIMEOUT=$2; shift 2 ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done

mkdir -p "$BUILD"

# 1. 编译裸机程序
"$HERE/build.sh" sim >/dev/null
python3 -I "$HERE/bin2hex.py" "$HERE/bench.bin" "$BUILD/bench.hex"

# 2. 生成 CFG
case "$VER" in
  v1) VI=0 ;; v2) VI=1 ;; v3a) VI=2 ;; v3b) VI=3 ;; v3c) VI=4 ;;
  v4) VI=5 ;; v3e) VI=6 ;; best) VI=7 ;;
  *) echo "bad --ver $VER (v1|v2|v3a-v3c|v3e|v4|best|micro)" >&2; exit 2 ;;
esac
case "$SIZE" in
  4) SI=0 ;; 8) SI=1 ;; 16) SI=2 ;; 32) SI=3 ;; 64) SI=4 ;;
  *) echo "bad --size $SIZE (4|8|16|32|64)" >&2; exit 2 ;;
esac
if [[ "$FULL" == "1" ]]; then
  CFG=0xFFFFFFFF
elif [[ "$VER" == "micro" ]]; then
  CFG=0x80000000
else
  CFG=$(( SI | (VI << 3) | ((REPS - 1) << 6) ))
fi
printf '54484950\n%08x\n' "$CFG" > "$BUILD/cfg.hex"
echo "cfg: ver=$VER size=$SIZE reps=$REPS raw=0x$(printf '%08x' "$CFG")"

# 3. Verilator 编译(增量; REBUILD=1 强制重编)
if [[ ! -x "$BUILD/verilator/sim" || "${REBUILD:-0}" == "1" ]]; then
  RTL=("$SRC/thinpad_top.sv")
  for d in cpu cpu/csr cpu/mmu bus mem periph/uart periph/npu periph/clint; do
    if [[ -d "$SRC/$d" ]]; then
      while IFS= read -r f; do RTL+=("$f"); done < <(
        find "$SRC/$d" -maxdepth 1 \( -name '*.sv' -o -name '*.v' \) | sort)
    fi
  done
  MODELS=(
    "$ROOT/tools/sim/verilator/pll_example.sv"
    "$ROOT/thinpad_top.srcs/sim_1/new/clock.v"
    "$ROOT/tools/sim/verilator/sram_model.sv"
    "$ROOT/thinpad_top.srcs/sim_1/new/cpld_model.v"
    "$ROOT/thinpad_top.srcs/sim_1/new/flag_sync_cpld.v"
    "$ROOT/thinpad_top.srcs/sim_1/new/uart_model.sv"
  )
  verilator --binary --timing -j 0 --timescale 1ns/1ps \
    -Wno-fatal -Wno-lint -Wno-style \
    --top-module tb_npu_bench -Mdir "$BUILD/verilator" -o sim \
    "$HERE/tb_npu_bench.sv" "${RTL[@]}" "${MODELS[@]}"
fi

# 4. 运行(tb 用相对路径读 build/npu_bench/*.hex)
cd "$ROOT"
"$BUILD/verilator/sim" +TIMEOUT="$TIMEOUT"
