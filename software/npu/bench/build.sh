set -euo pipefail
cd "$(dirname "$0")"

CC=${CC:-riscv64-unknown-elf-gcc}
OBJCOPY=${OBJCOPY:-${CC%gcc}objcopy}

MODE=${1:-sim}
if [ "$MODE" = board ]; then
    OUT=bench_board
    EXTRA=-DBENCH_CONFIG
else
    OUT=bench
    EXTRA=
fi

OPT=${OPT:--O2}
EXTRA_CFLAGS=${EXTRA_CFLAGS:-}
# shellcheck disable=SC2086
$CC -march=rv32i_zicsr -mabi=ilp32 -nostdlib -nostartfiles \
    -T link.ld $OPT $EXTRA_CFLAGS -fno-builtin -fsigned-char -I. -I.. $EXTRA \
    crt0.S bench.c ../npu.c -lgcc -o "$OUT.elf"
$OBJCOPY -O binary "$OUT.elf" "$OUT.bin"
ls -l "$OUT.elf" "$OUT.bin"
