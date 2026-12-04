# Combined design: open in Vivado, build, program

Everything needed for the bitstream is in this folder: the VHDL files in `src/`,
the pin file in `constraints/`, and two Tcl scripts. No IP cores are needed
(the clock is made with an MMCM primitive in `clk_gen.vhd`, and Tyson's
weight/bias ROMs are plain VHDL constants made from his `.coe` files, so the
Block Memory Generator IP isn't needed).

Face detection uses **Tyson's NN** (`tyson_nn.vhd`, `convEngine.vhd`, ...).
To build the older SRAM-based engine instead, set `USE_TYSON_NN` to `false`
at the top of `src/top.vhd`.

Board: Digilent **Cmod A7-35T** (`xc7a35tcpg236-1`).

## Build the bitstream

**Vivado GUI**

1. Open Vivado. In the Tcl Console at the bottom, type
   `cd C:/path/to/FPGAFinal/vivado_combined` (use forward slashes), then
   `source create_project.tcl`.
   (Or: *Tools > Run Tcl Script...* and pick `create_project.tcl`.)
2. Click **Generate Bitstream** in the Flow Navigator (it runs synthesis and
   implementation first). Expect about 10 to 20 minutes.
3. *Open Hardware Manager > Open Target > Auto Connect > Program Device*,
   and pick `project/fpga_face.runs/impl_1/top.bit`.

**Batch (command line)**

```
cd vivado_combined
vivado -mode batch -source build_bitstream.tcl
```

This writes `top.bit` and `reports/timing.txt` in this folder. The worst
setup slack it prints must be 0 or more.

## What you should see (no VGA monitor needed)

| LED | Meaning |
|---|---|
| led0 | camera configured over SCCB. If it stays off, check SIOC/SIOD wiring and pull-ups |
| **led1** | **face detected**: on while a face is in front of the camera, held at least 0.5 s |
| RGB red | camera FIFO overflow (PCLK too fast or noisy wiring) |
| RGB green / blue | video mode / picture mode (btn1 toggles) |

btn0 is reset. Faces need to fill roughly a quarter to a half of the frame.
Tyson's NN runs about 50 times a second (about 19 ms per frame at the 75 MHz system clock).

When a Pmod VGA is plugged in, the same bitstream shows the 640x480 live
video with green boxes around faces.

## Wiring

See `../docs/WIRING.md`. The camera pins follow Nick's wiring
(`nicknew/camera_pins.xdc`). Check D6 and D7: Nick's file put them on FPGA
pins V3 and W5, which are DIP pins **35 and 36**, while its comment said 33
and 34. If they are really on 33/34, change `cam_d[6]` to `V2` and `cam_d[7]`
to `W3` in `constraints/cmod_a7.xdc`.

## Editing

The files here are copies. Edit the originals under `../rtl/` and
`../constraints/`, then run `sh ../scripts/make_combined.sh` to refresh this
folder, so the simulations in `../sim/` keep testing what you build.
