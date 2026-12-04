# Wiring (Cmod A7-35T)

Pin numbers are the numbers printed next to the Cmod A7's DIP pins
(the `pio` numbers in Digilent's master XDC). Every pin here is 3.3 V
LVCMOS. **Keep this file and `constraints/cmod_a7.xdc` in sync.**

## Pmod VGA

The Pmod VGA has two 12-pin connectors, but the Cmod A7 has only one Pmod port (JA).

* **J1 (red + blue)** plugs straight into **JA**.
* **J2 (green + sync)** connects to DIP pins with jumper wires:

| Pmod VGA J2 pin | Signal | Cmod A7 DIP pin | FPGA pin |
|---|---|---|---|
| 1 | G0 | 1 | M3 |
| 2 | G1 | 2 | L3 |
| 3 | G2 | 3 | A16 |
| 4 | G3 | 4 | K3 |
| 7 | HS | 5 | C15 |
| 8 | VS | 6 | H1 |
| 5 / 11 | GND | GND (pin 25) | |
| 6 / 12 | VCC | leave unconnected (the VGA DAC is passive) | |

Check the J1/J2 pin order against the Pmod VGA reference manual
before powering up. If red and blue come out swapped, swap the
`vga_r`/`vga_b` lines in the XDC.

## OV7670 camera (module without FIFO, 18 pins)

These pins follow Nick's breadboard wiring (`nicknew/camera_pins.xdc`).

| OV7670 pin | Signal | Cmod A7 DIP pin | FPGA pin | Notes |
|---|---|---|---|---|
| 3V3 | power | Pmod JA pin 6 or 12 (VCC3V3) | | **not** DIP pin 24 -- see below |
| GND | ground | GND (pin 25) | | |
| XCLK | 24 MHz in | 17 | M1 | driven by the FPGA |
| PCLK | pixel clock | 18 | N3 | clock-capable (MRCC) pin |
| HREF | line valid | 19 | P3 | |
| VSYNC | frame sync | 20 | M2 | |
| SIOC | SCCB clock | 21 | N1 | 4.7 kΩ pull-up to 3.3 V recommended |
| SIOD | SCCB data | 22 | N2 | 4.7 kΩ pull-up to 3.3 V **required** (open drain) |
| RESET | reset (active low) | 23 | P1 | |
| PWDN | power down (active high) | 26 | R3 | |
| D0 | data | 27 | T3 | |
| D1 | data | 28 | R2 | |
| D2 | data | 29 | T1 | |
| D3 | data | 30 | T2 | |
| D4 | data | 31 | U1 | |
| D5 | data | 32 | W2 | |
| D6 | data | 35 | V3 | Nick's XDC comment said DIP 33; the pin it assigns (V3) is DIP 35 |
| D7 | data | 36 | W5 | Nick's XDC comment said DIP 34; the pin it assigns (W5) is DIP 36 |

**Camera power:** DIP pin 24 is `VU`, which carries 5 V from the USB host.
It is not 3.3 V, so never connect it to the camera. The board's only 3.3 V
output is on the Pmod header (JA pins 6 and 12). Since the Pmod VGA sits on
JA, connect Pmod VGA J1 to JA with jumper wires or a Pmod splitter/extension
cable so you can also tap 3.3 V for the camera. The other option is a small
3.3 V LDO (for example an AMS1117-3.3) on the breadboard, fed from VU.

Keep the camera wires short (under about 10 cm), especially PCLK and XCLK.
The FPGA enables its weak internal pull-ups on SIOC/SIOD, but those are
too weak for reliable SCCB, so add external 4.7 kΩ resistors.

## On-board

| Item | Use |
|---|---|
| btn0 | reset |
| btn1 | toggle picture mode |
| led0 | camera configured over SCCB |
| led1 | **face detected**: on while a face is in frame, held at least 0.5 s (no VGA monitor needed) |
| RGB LED | green = video mode, blue = picture mode, red = camera FIFO overflow |
| USB UART | 921600 baud debug port (`python/uart_viewer.py`) |
