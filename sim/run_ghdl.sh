#!/bin/sh
# Regression tests with GHDL (free VHDL simulator: https://github.com/ghdl/ghdl).
#
#   sim/run_ghdl.sh            # quick: tb_post (4 vectors) + tb_video   (~3 min)
#   sim/run_ghdl.sh full       # also tb_nn on every image + tb_top       (~5-10 min each)
#   sim/run_ghdl.sh tb_nn face_left06   # one testbench / one vector
#
# Uses ghdl-llvm or ghdl-gcc if installed (10x faster than ghdl-mcode).
# Each testbench prints PASS/FAIL; the script exits non-zero on any failure.
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
W=$ROOT/sim/build
if command -v ghdl-llvm >/dev/null 2>&1; then GHDL=ghdl-llvm
elif command -v ghdl-gcc >/dev/null 2>&1; then GHDL=ghdl-gcc
else GHDL=ghdl; fi
export GHDL

GHDL="$GHDL" "$ROOT/sim/compile_rtl.sh" "$W"
cd "$W"
for f in sram_model ov7670_model tb_post tb_video tb_nn tb_top; do
  $GHDL -a --std=08 -P"$W" "$ROOT/sim/tb/$f.vhd"
done

run() {   # run <tb> <vector>   (testbenches read vectors relative to sim/tb)
  echo "=== $1 $2"
  if [ "$GHDL" = ghdl ] && ghdl --version | grep -q mcode; then
    ( cd "$ROOT/sim/tb" && ghdl -r --std=08 --workdir="$W" -P"$W" "$1" \
        -gVEC=../vectors/"$2" --stop-time=2000ms > "$W/$1_$2.log" 2>&1 ) || true
  else
    $GHDL -e --std=08 -P"$W" -o "$W/$1.exe" "$1"
    ( cd "$ROOT/sim/tb" && "$W/$1.exe" -gVEC=../vectors/"$2" --stop-time=2000ms \
        > "$W/$1_$2.log" 2>&1 ) || true
  fi
  grep -E "PASS|FAIL|mismatch|error|took|box" "$W/$1_$2.log" | sed 's/.*(report [a-z]*): /  /'
  grep -q "PASS" "$W/$1_$2.log"
}

if [ -n "$1" ] && [ "$1" != "full" ]; then
  run "$1" "${2:-face_left06}"
  exit 0
fi
for v in face_left06 face_basketball1 board nms_stress; do run tb_post $v; done
run tb_video face_left06
if [ "$1" = "full" ]; then
  for v in face_left06 face_basketball1 board; do run tb_nn $v; done
  run tb_top face_left06
fi
echo "ALL TESTS PASSED"
