#!/bin/sh
# Compile the RTL (and unisim stand-ins) with GHDL into $1 (default sim/build).
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
W=${1:-$ROOT/sim/build}
GHDL=${GHDL:-ghdl}
mkdir -p "$W"; cd "$W"
$GHDL -a --std=08 --work=unisim "$ROOT/sim/stubs/unisim_stubs.vhd"
for f in \
  rtl/common/fpga_pkg.vhd rtl/nn/nn_pkg.vhd rtl/nn/gen/nn_config_pkg.vhd \
  rtl/nn/gen/nn_weights_pkg.vhd rtl/post/gen/post_lut_pkg.vhd \
  rtl/common/sync_ff.vhd rtl/common/async_fifo.vhd rtl/common/debounce.vhd rtl/common/clk_gen.vhd \
  rtl/camera/sccb_master.vhd rtl/camera/ov7670_init.vhd rtl/camera/dvp_capture.vhd rtl/camera/camera_top.vhd \
  rtl/memory/sram_ctrl.vhd rtl/memory/frame_buffer_mgr.vhd rtl/memory/cam_writer.vhd \
  rtl/display/vga_timing.vhd rtl/display/vga_display.vhd \
  rtl/nn/nn_input_loader.vhd rtl/nn/nn_engine.vhd rtl/post/postproc.vhd rtl/nn/nn_top.vhd \
  rtl/tyson/tnn_pkg.vhd rtl/tyson/layer_cfg_pkg.vhd rtl/tyson/rq_pkg.vhd \
  rtl/tyson/gen/tyson_rom_pkg.vhd rtl/tyson/gen/tyson_post_pkg.vhd \
  rtl/tyson/Ram.vhd rtl/tyson/ROMWrapper.vhd rtl/tyson/sequencer.vhd rtl/tyson/convEngine.vhd \
  rtl/tyson/tyson_loader.vhd rtl/tyson/tyson_nn.vhd rtl/tyson/tyson_post.vhd rtl/tyson/tyson_top.vhd \
  rtl/debug/uart.vhd rtl/debug/debug_uart.vhd rtl/top.vhd
do
  $GHDL -a --std=08 -P"$W" "$ROOT/$f"
done
