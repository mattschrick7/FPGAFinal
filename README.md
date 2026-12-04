# FPGA Face Detection (Cmod A7-35T, VHDL)

Real-time face detection on a Digilent **Cmod A7-35T**. An **OV7670** camera
feeds a 160×120 RGB565 stream. A hardware implementation of the
**YuNet** CNN (INT8) finds faces, and the live video is shown at 640×480 on a
**Pmod VGA** with a green box around each face.

* **Video mode**: live camera, boxes update after every inference.
* **Picture mode** (btn1): the frame freezes, and the boxes for that still frame stay on it.

Oluwademilade Adeniran · Tyson Bhalla · Nick Pham · Matthew Schricker

---

## Status

| Part | State |
|---|---|
| Python golden model (float → INT8 → bit-exact integer model) | done; matches onnxruntime to 1e-6 (float), same detections after quantization |
| NN engine, input loader, post-processing (VHDL) | done; **bit-exact with Python on every one of the 55 layers and the final boxes** (GHDL, `tb_nn`) |
| Camera (SCCB init, DVP, CDC FIFO), SRAM, triple buffering, VGA, box overlay | done; checked end-to-end in simulation with an OV7670 model (`tb_video`) |
| Whole system (`top.vhd`) | done; `tb_top` runs camera → NN → boxes and reads them back over the UART |
| UART debug port + PC viewer | done (viewer not hardware-tested) |
| Synthesis | checked with Yosys + GHDL for xc7a35t: **~7.2K LUT (35%), ~4.7K FF (11%), ~20.5 BRAM36 (41%)**. Yosys puts every multiply in a DSP (56); Vivado will use fewer |
| Vivado synthesis / timing | **not run yet** (no Vivado where this was written). See *Bring-up* below |
| On hardware | **not tested yet**: OV7670 register values and the Pmod VGA pin order need a check on the bench |

Expected performance of the older `rtl/nn` engine (at the original 100 MHz): **191 ms per inference** with the SRAM to itself, and
200–260 ms in the full system (the VGA and camera have SRAM priority), so
**~4–5 detections/s**. Video runs at the full 60 Hz VGA / ~30 fps camera rate regardless.

---

## Combined build (start here)

**`vivado_combined/`** is one folder with every source, the pin file and the
Vivado scripts. Open it in Vivado and generate the bitstream; see
[vivado_combined/README.md](vivado_combined/README.md). With no VGA monitor,
**led1 lights when a face is detected**.

How the team's code is combined:

**Face detection** runs on Tyson's NN. All of its activations stay in on-chip
BRAM, so an inference takes **~19 ms at 75 MHz (about 50 detections/s)**, against
~270 ms for the SRAM-based `rtl/nn` engine. `tb_tyson` checks every one of the
70,296 feature-map RAM writes against `python/tyson_model.py` (a bit-exact
model of Tyson's integer math), and the boxes that model finds match the float
YuNet model's within a few pixels on the test images.

| Part | Used in the build | Notes |
|---|---|---|
| Camera wiring (Nick, `nicknew/camera_pins.xdc`) | yes, in `constraints/cmod_a7.xdc` | Nick's camera pins replace the old ones. `nicknew/` stays as Nick's standalone UART frame-grab test |
| Camera RTL (Nick, `nicknew/*.vhd`) | no | `rtl/camera/` does the same job (SCCB init, DVP capture) and feeds the SRAM frame buffers through a CDC FIFO; Nick's top captures into BRAM and streams over UART at 12 MHz with a Clocking Wizard IP. Both read MSB-first RGB565, so the byte order matches |
| Memory + display (Demi, `rtl/memory`, `rtl/display`) | yes | passes `tb_video` |
| NN (Tyson, `tyson_nn/`) | **yes, the default** (`rtl/tyson/`) | Tyson's engine, sequencer, RAM and layer table, unchanged in function. The Block Memory Generator IPs are replaced by inferred ROMs built from his `.coe` files, the file reader by `tyson_loader` (reads the camera frame from Demi's SRAM), and `tyson_post` decodes his head outputs into boxes using the scales in `tyson_nn/manifest.csv`. Set `USE_TYSON_NN => false` in `top.vhd` to build the older `rtl/nn/` engine instead |
| Post-processing, UART (Matthew) | yes | |

## Quick start

```bash
git clone https://github.com/mattschrick7/FPGAFinal.git
cd FPGAFinal
vivado -mode batch -source scripts/create_project.tcl     # makes vivado/fpga_face.xpr
vivado vivado/fpga_face.xpr                               # open in the GUI
# or a full batch build -> vivado/fpga_face.runs/impl_1/top.bit + reports/
vivado -mode batch -source scripts/build.tcl
```

In the Vivado GUI you can also run `source scripts/create_project.tcl` from the Tcl console.
The `vivado/` folder is generated and git-ignored. **Commit source files, never the project.**
After adding a new `.vhd` file, rerun `create_project.tcl` (or add the file in the GUI
*and* keep it under `rtl/` so the script picks it up next time).

Editing in VS Code: install **VHDL LS** (and optionally **TerosHDL**) and open the repo folder.
`vhdl_ls.toml` at the root already maps the libraries.

Wiring: see **[docs/WIRING.md](docs/WIRING.md)**.

---

## Repository layout

```
rtl/
  top.vhd                  top level (Cmod A7 pins)
  common/                  fpga_pkg (constants/types), sync_ff, async_fifo, debounce, clk_gen (MMCM)
  camera/                  sccb_master, ov7670_init (register table), dvp_capture, camera_top
  memory/                  sram_ctrl (+ arbiter), frame_buffer_mgr (triple buffer), cam_writer
  display/                 vga_timing, vga_display (line fetch, 4x upscale, box overlay)
  nn/                      nn_pkg, nn_engine, nn_input_loader, nn_top
  nn/gen/                  GENERATED: nn_weights_pkg (ROMs), nn_config_pkg (layer table)
  post/                    postproc (score, decode, NMS)
  post/gen/                GENERATED: post_lut_pkg (sigmoid / exp LUTs, threshold)
  debug/                   uart, debug_uart
constraints/cmod_a7.xdc    pins + clocks
scripts/                   create_project.tcl, build.tcl
python/
  yunet_model.py           ONNX parser, float ref, quantizer, bit-exact integer model
  export_vhdl.py           regenerates rtl/*/gen/*.vhd and sim/vectors/
  uart_viewer.py           PC viewer for the UART debug port
  model/                   yunet_n_320_320.onnx (libfacedetection.train, BSD-3)
  test_images/             OpenCV sample images (Apache-2.0) + face crops
sim/
  tb/                      tb_nn, tb_post, tb_video, sram_model, ov7670_model
  vectors/                 GENERATED golden vectors per test image
  run_ghdl.sh              regression with GHDL
  stubs/                   unisim stand-ins for GHDL only (not used by Vivado)
docs/WIRING.md
```

---

## Architecture

```
            PCLK domain              |                 75 MHz system domain 
                                     |
 OV7670 --DVP--> dvp_capture --> async_fifo --> cam_writer --+
   ^  ^                              |                        |      +-------------------+
   |  +-- SCCB <-- ov7670_init <-----|-- camera_top           +----->|                   |
   +---- XCLK 24 MHz (MMCM + ODDR)   |                               |  sram_ctrl        |   512 KB SRAM
                                     |   vga_display <--------------->|  4-port fixed     |<=====> (on board)
                                     |   (line fetch, 4x, boxes)      |  priority arbiter |
              Pmod VGA <-------------|---+                            |                   |
                                     |   debug_uart <---------------->|  0 VGA  1 CAM     |
              USB UART <-------------|---+                            |  2 DBG  3 NN      |
                                     |   nn_top: loader -> engine --->|                   |
                                     |           -> postproc -> boxes +-------------------+
                                     |   frame_buffer_mgr (which frame is camera / display / locked)
```

* **Two clock domains**: camera PCLK and the 75 MHz system clock. VGA runs in the
  system domain with a 25 MHz pixel *enable* (clk/3), which removes a CDC from the
  SRAM path. 12 MHz board clock → MMCM → 75 MHz system clock and the 24 MHz camera XCLK.
  The system clock was lowered from 100 MHz so the single-cycle requant stages in
  Tyson's `convEngine` (51-bit round/shift/saturate, 32×19 multiply) have time to settle.
* **SRAM memory map**

  | Address | Contents |
  |---|---|
  | 0x00000, 0x10000, 0x20000 | three 160×120 RGB565 frames (38 400 B each) |
  | 0x30000 – 0x4DFFF | NN activations (input tensor + all layer outputs, reused by liveness) |

* **Triple buffering** (`frame_buffer_mgr`): when the camera finishes a frame it becomes the
  display frame, and the camera moves to a buffer that is not being shown, scanned out by the VGA,
  or locked by the NN loader / UART dump. If none is free, the frame is dropped. Picture mode
  freezes the display buffer.
* **VGA**: two 160-pixel line buffers. While a source line is shown (4 VGA lines) the
  next one is fetched (320 SRAM reads). The frame index and boxes are latched in vertical
  blanking, so nothing tears.

### Neural network

YuNet-n with the keypoint heads removed (69.5 K weights). It maps onto three hardware ops:

| op | what | used for |
|---|---|---|
| `CONV` | gather patch → 8-lane MAC over 64-bit weight words | 1×1 pointwise convs, 3×3/s2 stem |
| `DW` | depthwise 3×3 + ReLU, optional fused 2×2 max-pool | every depthwise conv, head 3×3s |
| `ADDUP` | `a + upsample2x(b)` with separate scales | the two FPN merges |

55 layers run back to back from a config ROM (`nn_config_pkg`). Activations are int8/uint8
HWC tensors in SRAM. Weights (7584 × 64-bit + 9090 B) and per-channel requant params
(2038 × {bias, M, S}) are BRAM ROMs. All math is integer:

```
acc = bias + Σ w·x ;  y = (acc·M + 2^(S-1)) >> S ;  ReLU ;  saturate to int8/uint8
```

The input loader resizes 160×120 → 128×96 (nearest neighbour, `src = dst*5>>2`) and
expands RGB565 to 8-bit BGR. Post-processing uses LUTs for sigmoid and exp, keeps up to
8 boxes with a small integer NMS (IoU > 0.3), and scales boxes ×5 to VGA coordinates.

---

## Conventions and interfaces

* **Reset**: `rst` = btn0 (or MMCM not locked), synchronous, active high, everywhere.
* **start / busy / done** on every sequencing block (`ov7670_init`, `sccb_master`,
  `nn_input_loader`, `nn_engine`, `postproc`): `start` is ignored while `busy`; `done` is
  high for exactly one cycle when the output can be read.
* **SRAM port** (every master; see `sram_ctrl.vhd`): hold `req` + `we/addr/wdata` stable
  until `ack` pulses (one cycle; read data valid in that cycle). On the ack cycle the master
  may present the next request for back-to-back access. Priority: VGA > camera > UART > NN.
* **Boxes**: `box_array_t` in `fpga_pkg` = 8 × {valid, x1, y1, x2, y2} in VGA pixels (inclusive).
* **Camera stream**: `{sof, byte}` through the CDC FIFO; `sof` flags the first byte after VSYNC.

---

## Python flow (model → VHDL)

```bash
cd python
pip install -r requirements.txt
python3 export_vhdl.py                 # quantize + regenerate rtl/*/gen and sim/vectors
python3 export_vhdl.py --score 0.7     # change the detection threshold
python3 export_vhdl.py --calib-dir ../frames   # calibrate on real camera frames too
```

Calibrating on frames from **your** camera (grab them with `uart_viewer.py --save frames/`)
is the single best accuracy improvement once the hardware runs. If you change any
integer arithmetic in the RTL, change `yunet_model.py` to match and rerun the tests.

---

## Simulation

```bash
sim/run_ghdl.sh          # tb_post on 4 vectors + tb_video                 (~3 min)
sim/run_ghdl.sh full     # + tb_nn on 3 images and tb_top                  (~5-10 min each)
sim/run_ghdl.sh tb_nn face_basketball1
```

Install GHDL with the LLVM or GCC backend (`ghdl-llvm`); it is about 10× faster than mcode.
In Vivado, `sim_1` defaults to `tb_post` (fast). `tb_nn` also works in XSim but simulates
~200 ms of hardware time, so expect a long run.

| testbench | covers |
|---|---|
| `tb_nn` | RGB565 frame → loader → 55 layers → postproc; compares the input tensor, every layer output and the boxes with the Python vectors |
| `tb_post` | postproc alone on golden head tensors, incl. `nms_stress` (random heads, 8 boxes kept) |
| `tb_video` | OV7670 model → SCCB/DVP/FIFO → cam_writer → SRAM → VGA; checks SCCB writes, frame in SRAM, all 307 200 VGA pixels incl. box edges, sync timing, picture mode |
| `tb_top` | the real `top.vhd` (MMCM stand-in) with camera + SRAM models; waits for the first inference, then reads boxes and status over the UART like the PC viewer |

---

## Team ownership

Based on the split in the proposal:

| Person | Owns | Files |
|---|---|---|
| Nick (camera & capture) | wiring, SCCB, register table, DVP, CDC, preprocessing | `rtl/camera/*`, `rtl/common/async_fifo.vhd`, `rtl/nn/nn_input_loader.vhd`, `tb_video` camera half |
| Demi (memory & display) | SRAM controller/arbiter, triple buffer, VGA, overlay | `rtl/memory/*`, `rtl/display/*`, `tb_video` |
| Tyson (NN hardware) | engine, requant, ROMs, sequencer | `rtl/nn/nn_engine.vhd`, `nn_pkg.vhd`, `nn_top.vhd`, `tb_nn` |
| Matthew (model, verification, post) | Python model, quantization, vectors, postproc, UART | `python/*`, `rtl/post/*`, `rtl/debug/*`, `tb_post` |
| Everyone | integration, timing closure, demo | `rtl/top.vhd`, `constraints/`, `scripts/` |

---

## Hardware bring-up (suggested order)

1. **Build** (`scripts/build.tcl`). Check `reports/timing.txt`: WNS must be ≥ 0. The tightest
   paths are likely the SRAM address computation in `nn_engine` (`tensor_addr` in the
   back-to-back read states) and the 32×16 requant multiply. If they fail, add a register
   stage there.
2. **VGA only** (no camera connected): colour bars should appear (shown until the first frame arrives).
   If colours are swapped, fix the Pmod VGA pins in the XDC.
3. **Camera**: led0 lights when SCCB init finishes. If the RGB LED turns red, the FIFO
   overflowed. Live video should replace the colour bars.
   Use `python3 python/uart_viewer.py --port <COMx>` to grab frames and tune the
   OV7670 registers in `rtl/camera/ov7670_init.vhd` (colour, exposure, byte order).
4. **Detection**: led1 lights while a face is detected (held for at least 0.5 s). Compare the FPGA boxes (green) and the
   Python model's boxes (magenta) in the viewer on the same frame.
   They should match exactly; if they don't, it's a hardware/integration bug, not the model.
5. Recalibrate on real frames (`export_vhdl.py --calib-dir`) and tune `--score`.

## Known limits / next steps

* Detection rate (~5/s) is limited by SRAM bandwidth: the depthwise layers read every
  input byte 9 times. A 3-line BRAM line buffer in `DW` (there are ~25 BRAM36 free)
  would cut that roughly 9× and is the obvious next optimization.
* Faces need to fill roughly 1/4 – 1/2 of the frame at 128×96 input.
* The OV7670 register table is a starting point from the Linux driver plus common FPGA
  settings, and it hasn't been tuned on this camera.

## Credits

YuNet: Wu, Peng, Yu, *"YuNet: A Tiny Millisecond-level Face Detector"*, Machine Intelligence
Research 2023, model from [libfacedetection.train](https://github.com/ShiqiYu/libfacedetection.train)
(BSD-3-Clause). Test images from OpenCV `samples/data` (Apache-2.0).
