#!/bin/sh
# Regression tests with GHDL (free VHDL simulator: https://github.com/ghdl/ghdl).
#
#   sim/run_ghdl.sh            # quick: tb_post (4 vectors) + tb_video   (~3 min)
#   sim/run_ghdl.sh full       # also tb_tyson, tb_nn on every image, tb_top with both NNs
#   sim/run_ghdl.sh tb_nn face_left06   # one testbench / one vector
#   sim/run_ghdl.sh tb_tyson board      # Tyson's NN (vectors in sim/vectors_tyson)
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
for f in sram_model ov7670_model tb_post tb_video tb_nn tb_top tb_tyson; do
  $GHDL -a --std=08 -P"$W" "$ROOT/sim/tb/$f.vhd"
done

run() {   # run <tb> <vector> [generic...]   (testbenches read vectors relative to sim/tb)
  echo "=== $1 $2"
  if [ "$GHDL" = ghdl ] && ghdl --version | grep -q mcode; then
    ( cd "$ROOT/sim/tb" && ghdl -r --std=08 --workdir="$W" -P"$W" "$1" \
        -gVEC=../"$2" $3 --stop-time=2000ms > "$W/$1_$(basename $2).log" 2>&1 ) || true
  else
    $GHDL -e --std=08 -P"$W" -o "$W/$1.exe" "$1"
    ( cd "$ROOT/sim/tb" && "$W/$1.exe" -gVEC=../"$2" $3 --ieee-asserts=disable-at-0 --stop-time=2000ms \
        > "$W/$1_$(basename $2).log" 2>&1 ) || true
  fi
  grep -E "PASS|FAIL|mismatch|error|took|box|writes" "$W/$1_$(basename $2).log" | sed 's/.*(report [a-z]*): /  /'
  grep -q "PASS" "$W/$1_$(basename $2).log"
}

if [ -n "$1" ] && [ "$1" != "full" ]; then
  case "$1" in
    tb_tyson) run "$1" "vectors_tyson/${2:-face_basketball1}" ;;
    *)        run "$1" "vectors/${2:-face_left06}" ;;
  esac
  exit 0
fi
for v in face_left06 face_basketball1 board nms_stress; do run tb_post vectors/$v; done
run tb_video vectors/face_left06
if [ "$1" = "full" ]; then
  for v in face_basketball1 board; do run tb_tyson vectors_tyson/$v; done
  run tb_top vectors_tyson/face_basketball1 -gTYSON=true
  for v in face_left06 face_basketball1 board; do run tb_nn vectors/$v; done
  run tb_top vectors/face_left06
fi
echo "ALL TESTS PASSED"
