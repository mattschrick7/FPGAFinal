# OV7670 Camera Capture — Cmod A7-35T

Camera subsystem for an FPGA-based face detection team project. This repository packages the **latest shared VHDL source files**, including the corrected `camera_init.vhd` and clock-enabled `camera_top.vhd` that the user reported **successfully synthesized in Vivado**. The two supplied simulation testbenches were also reported to pass.

> **Status: partial prototype, not a complete working hardware design.** The physical camera has not been demonstrated working. Pin mapping, clocking IP, hardware integration, asynchronous FIFO, image/PC debug transfer, and SRAM connection are not included as completed implementations.

## Project files

- `rtl/camera_top.vhd`: top-level shell, instantiates `clk_wiz_camera`, SCCB config, and pixel capture.
- `rtl/camera_init.vhd`: OV7670 register initialization sequencer. Fixed the VHDL case-insensitive naming conflict between state `ISSUE` and signal `issue` by renaming the signal `write_start`.
- `rtl/sccb_write.vhd`: SCCB configuration writes.
- `rtl/camera_capture.vhd`: 8-bit input bytes to 16-bit RGB565 pixels.
- `rtl/camera_downsample.vhd`: image preprocessing/downsampling logic (separate; not connected to top-level).
- `sim/tb_camera_capture.vhd`: capture simulation testbench.
- `sim/tb_camera_downsample.vhd`: downsampling simulation testbench.
- `constraints/camera_pins_TEMPLATE.xdc`: **not** deployable pin constraints; placeholders only.

## Vivado setup

1. Create an RTL project for **Cmod A7-35T** (`xc7a35tcpg236-1`) and add `rtl/*.vhd` as design sources and `sim/*.vhd` as simulation sources.
2. In **IP Catalog → Clocking Wizard**, generate an IP with module name **`clk_wiz_camera`**. Configure `clk_in1` for **12 MHz** and `clk_out1` for **24 MHz**, with an active-high `reset` input and enabled `locked` output. Generate output products. The generated IP is project-specific and **not included** in this ZIP.
3. Set `camera_top` as the design top. Run synthesis. The same configuration was reported to synthesize successfully by the user; this package itself has **not** been resynthesized here.
4. To simulate, set `tb_camera_capture` or `tb_camera_downsample` as simulation top, then run Behavioral Simulation / Run All. Both were reported to pass in the earlier project.
5. **Do not generate a hardware bitstream** until verified pin constraints and electrical wiring are in place.

## Hardware and integration caveats

- Verify your specific OV7670 breakout module power and I/O voltage requirements before connecting it to the Cmod A7. The image provided shows an 18-pin breakout with `3.3V`, `DGND`, `SCL`, `SDA`, `VS`, `HS`, `PLK`, `XLK`, `D0`–`D7`, `RET`, and `PWDN` labels.
- Use board documentation to assign package pins. The included `.xdc` file is a **template only**; it contains no valid mappings.
- Camera capture pixels are in the camera `PCLK` domain. Do **not** directly connect these outputs to a differently clocked SRAM/system interface; a clock-domain crossing FIFO or equivalent verified transfer is needed.
- The top-level does not currently connect preprocessing to capture or memory, provide SRAM handshaking, or implement UART frame dumping.
- Camera register initialization values are preliminary and should be verified on the real sensor. `init_finished` reports completion of the sequencer, not confirmed camera ACK/readback or a verified frame.
- `clk_sys` is the 12 MHz reference input in this top-level. `rst_sys` is active high.

## Suggested next tests

1. Add and verify the clock IP in Vivado.
2. Produce a verified pin map and `.xdc` (including `PCLK` input timing and I/O electrical constraints).
3. Bring up camera clock and SCCB with hardware instrumentation.
4. Observe `VSYNC`, `HREF`, `PCLK` and pixel data; verify camera output format and frame dimensions.
5. Add a clock-domain FIFO and interface with the team's SRAM controller.

## Background

The team's FPGA proposal assigns camera configuration, pixel capture, CDC and preprocessing to the camera subsystem. This repository covers a **subset** of those tasks. No neural-network, VGA, or full-system detection implementation is included.
