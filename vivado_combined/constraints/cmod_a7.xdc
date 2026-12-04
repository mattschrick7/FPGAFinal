## Cmod A7-35T constraints for the face-detection project.
## Pin numbers come from Digilent's Cmod-A7-Master.xdc (rev. B).
## The DIP-pin wiring for the camera and the second half of the Pmod VGA is
## listed in docs/WIRING.md -- keep the two in sync.

set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]

## 12 MHz clock
set_property -dict { PACKAGE_PIN L17 IOSTANDARD LVCMOS33 } [get_ports sysclk]
create_clock -name sys_clk_pin -period 83.33 -waveform {0 41.66} [get_ports sysclk]

## Buttons, LEDs
set_property -dict { PACKAGE_PIN A18 IOSTANDARD LVCMOS33 } [get_ports {btn[0]}]
set_property -dict { PACKAGE_PIN B18 IOSTANDARD LVCMOS33 } [get_ports {btn[1]}]
set_property -dict { PACKAGE_PIN A17 IOSTANDARD LVCMOS33 } [get_ports {led[0]}]
set_property -dict { PACKAGE_PIN C16 IOSTANDARD LVCMOS33 } [get_ports {led[1]}]
set_property -dict { PACKAGE_PIN B17 IOSTANDARD LVCMOS33 } [get_ports led0_b]
set_property -dict { PACKAGE_PIN B16 IOSTANDARD LVCMOS33 } [get_ports led0_g]
set_property -dict { PACKAGE_PIN C17 IOSTANDARD LVCMOS33 } [get_ports led0_r]

## USB-UART
set_property -dict { PACKAGE_PIN J18 IOSTANDARD LVCMOS33 } [get_ports uart_rxd_out]
set_property -dict { PACKAGE_PIN J17 IOSTANDARD LVCMOS33 } [get_ports uart_txd_in]

## External SRAM (IS61WV5128BLL-10)
set_property -dict { PACKAGE_PIN M18 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[0]}]
set_property -dict { PACKAGE_PIN M19 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[1]}]
set_property -dict { PACKAGE_PIN K17 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[2]}]
set_property -dict { PACKAGE_PIN N17 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[3]}]
set_property -dict { PACKAGE_PIN P17 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[4]}]
set_property -dict { PACKAGE_PIN P18 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[5]}]
set_property -dict { PACKAGE_PIN R18 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[6]}]
set_property -dict { PACKAGE_PIN W19 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[7]}]
set_property -dict { PACKAGE_PIN U19 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[8]}]
set_property -dict { PACKAGE_PIN V19 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[9]}]
set_property -dict { PACKAGE_PIN W18 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[10]}]
set_property -dict { PACKAGE_PIN T17 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[11]}]
set_property -dict { PACKAGE_PIN T18 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[12]}]
set_property -dict { PACKAGE_PIN U17 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[13]}]
set_property -dict { PACKAGE_PIN U18 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[14]}]
set_property -dict { PACKAGE_PIN V16 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[15]}]
set_property -dict { PACKAGE_PIN W16 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[16]}]
set_property -dict { PACKAGE_PIN W17 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[17]}]
set_property -dict { PACKAGE_PIN V15 IOSTANDARD LVCMOS33 } [get_ports {MemAdr[18]}]
set_property -dict { PACKAGE_PIN W15 IOSTANDARD LVCMOS33 } [get_ports {MemDB[0]}]
set_property -dict { PACKAGE_PIN W13 IOSTANDARD LVCMOS33 } [get_ports {MemDB[1]}]
set_property -dict { PACKAGE_PIN W14 IOSTANDARD LVCMOS33 } [get_ports {MemDB[2]}]
set_property -dict { PACKAGE_PIN U15 IOSTANDARD LVCMOS33 } [get_ports {MemDB[3]}]
set_property -dict { PACKAGE_PIN U16 IOSTANDARD LVCMOS33 } [get_ports {MemDB[4]}]
set_property -dict { PACKAGE_PIN V13 IOSTANDARD LVCMOS33 } [get_ports {MemDB[5]}]
set_property -dict { PACKAGE_PIN V14 IOSTANDARD LVCMOS33 } [get_ports {MemDB[6]}]
set_property -dict { PACKAGE_PIN U14 IOSTANDARD LVCMOS33 } [get_ports {MemDB[7]}]
set_property -dict { PACKAGE_PIN P19 IOSTANDARD LVCMOS33 } [get_ports RamOEn]
set_property -dict { PACKAGE_PIN R19 IOSTANDARD LVCMOS33 } [get_ports RamWEn]
set_property -dict { PACKAGE_PIN N19 IOSTANDARD LVCMOS33 } [get_ports RamCEn]
set_property SLEW FAST [get_ports {MemAdr[*] MemDB[*] RamOEn RamWEn}]

## Pmod VGA, connector J1 (R0-R3, B0-B3) plugged straight into Pmod JA
set_property -dict { PACKAGE_PIN G17 IOSTANDARD LVCMOS33 } [get_ports {vga_r[0]}]
set_property -dict { PACKAGE_PIN G19 IOSTANDARD LVCMOS33 } [get_ports {vga_r[1]}]
set_property -dict { PACKAGE_PIN N18 IOSTANDARD LVCMOS33 } [get_ports {vga_r[2]}]
set_property -dict { PACKAGE_PIN L18 IOSTANDARD LVCMOS33 } [get_ports {vga_r[3]}]
set_property -dict { PACKAGE_PIN H17 IOSTANDARD LVCMOS33 } [get_ports {vga_b[0]}]
set_property -dict { PACKAGE_PIN H19 IOSTANDARD LVCMOS33 } [get_ports {vga_b[1]}]
set_property -dict { PACKAGE_PIN J19 IOSTANDARD LVCMOS33 } [get_ports {vga_b[2]}]
set_property -dict { PACKAGE_PIN K18 IOSTANDARD LVCMOS33 } [get_ports {vga_b[3]}]

## Pmod VGA, connector J2 (G0-G3, HS, VS) wired to DIP pins 1-6
set_property -dict { PACKAGE_PIN M3  IOSTANDARD LVCMOS33 } [get_ports {vga_g[0]}]
set_property -dict { PACKAGE_PIN L3  IOSTANDARD LVCMOS33 } [get_ports {vga_g[1]}]
set_property -dict { PACKAGE_PIN A16 IOSTANDARD LVCMOS33 } [get_ports {vga_g[2]}]
set_property -dict { PACKAGE_PIN K3  IOSTANDARD LVCMOS33 } [get_ports {vga_g[3]}]
set_property -dict { PACKAGE_PIN C15 IOSTANDARD LVCMOS33 } [get_ports vga_hs]
set_property -dict { PACKAGE_PIN H1  IOSTANDARD LVCMOS33 } [get_ports vga_vs]

## OV7670 camera on DIP pins 17-36
# Camera pins follow Nick's breadboard wiring (nicknew/camera_pins.xdc).
# pio numbers are from Digilent's Cmod A7 master XDC.
set_property -dict { PACKAGE_PIN M1  IOSTANDARD LVCMOS33 } [get_ports cam_xclk]   ;# pio17
set_property -dict { PACKAGE_PIN N3  IOSTANDARD LVCMOS33 } [get_ports cam_pclk]   ;# pio18, MRCC clock-capable
set_property -dict { PACKAGE_PIN P3  IOSTANDARD LVCMOS33 } [get_ports cam_href]   ;# pio19
set_property -dict { PACKAGE_PIN M2  IOSTANDARD LVCMOS33 } [get_ports cam_vsync]  ;# pio20
set_property -dict { PACKAGE_PIN N1  IOSTANDARD LVCMOS33 PULLUP TRUE } [get_ports cam_sioc] ;# pio21
set_property -dict { PACKAGE_PIN N2  IOSTANDARD LVCMOS33 PULLUP TRUE } [get_ports cam_siod] ;# pio22
set_property -dict { PACKAGE_PIN P1  IOSTANDARD LVCMOS33 } [get_ports cam_reset]  ;# pio23
set_property -dict { PACKAGE_PIN R3  IOSTANDARD LVCMOS33 } [get_ports cam_pwdn]   ;# pio26
set_property -dict { PACKAGE_PIN T3  IOSTANDARD LVCMOS33 } [get_ports {cam_d[0]}] ;# pio27
set_property -dict { PACKAGE_PIN R2  IOSTANDARD LVCMOS33 } [get_ports {cam_d[1]}] ;# pio28
set_property -dict { PACKAGE_PIN T1  IOSTANDARD LVCMOS33 } [get_ports {cam_d[2]}] ;# pio29
set_property -dict { PACKAGE_PIN T2  IOSTANDARD LVCMOS33 } [get_ports {cam_d[3]}] ;# pio30
set_property -dict { PACKAGE_PIN U1  IOSTANDARD LVCMOS33 } [get_ports {cam_d[4]}] ;# pio31
set_property -dict { PACKAGE_PIN W2  IOSTANDARD LVCMOS33 } [get_ports {cam_d[5]}] ;# pio32
# Nick's XDC comment says D6/D7 go to DIP 33/34, but the pins it assigns
# (V3, W5) are pio35/pio36. The pins are kept; check the wire on the bench.
set_property -dict { PACKAGE_PIN V3  IOSTANDARD LVCMOS33 } [get_ports {cam_d[6]}] ;# pio35
set_property -dict { PACKAGE_PIN W5  IOSTANDARD LVCMOS33 } [get_ports {cam_d[7]}] ;# pio36

## Camera pixel clock (<= 24 MHz). Constrained at 24 MHz to be safe.
create_clock -name cam_pclk -period 41.667 [get_ports cam_pclk]

## The camera domain only talks to the system domain through the Gray-code
## FIFO and 2-flop synchronizers.
set_clock_groups -asynchronous \
  -group [get_clocks -include_generated_clocks sys_clk_pin] \
  -group [get_clocks cam_pclk]

## Asynchronous inputs (synchronised in the fabric)
set_false_path -from [get_ports {btn[*] uart_txd_in}]
