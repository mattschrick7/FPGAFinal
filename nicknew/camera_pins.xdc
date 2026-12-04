# Digilent Cmod A7-35T (xc7a35tcpg236-1) pin assignments.
# DIP number is the PHYSICAL side header number printed on the module,
# NOT the FPGA package pin name. Confirm board rev before use.
# Source: https://github.com/Digilent/CmodA7/blob/master/Resources/XDC/CmodA7_Master.xdc
# IMPORTANT: only ONE active XDC should assign each physical port.

set_property -dict { PACKAGE_PIN L17 IOSTANDARD LVCMOS33 } [get_ports {clk_sys}]
create_clock -period 83.333 -name clk_sys_12m [get_ports {clk_sys}]
set_property -dict { PACKAGE_PIN A18 IOSTANDARD LVCMOS33 } [get_ports {rst_sys}]
set_property -dict { PACKAGE_PIN A17 IOSTANDARD LVCMOS33 } [get_ports {led_init}]
set_property -dict { PACKAGE_PIN C16 IOSTANDARD LVCMOS33 } [get_ports {led_frame}]
set_property -dict { PACKAGE_PIN J18 IOSTANDARD LVCMOS33 } [get_ports {uart_tx_out}]

# Camera: DIP17 clock to camera XLK; DIP18 is MRCC-capable PCLK input.
set_property -dict { PACKAGE_PIN M1 IOSTANDARD LVCMOS33 } [get_ports {xclk_out}]
set_property -dict { PACKAGE_PIN N3 IOSTANDARD LVCMOS33 } [get_ports {cam_pclk}]
set_property -dict { PACKAGE_PIN P3 IOSTANDARD LVCMOS33 } [get_ports {cam_href}]
set_property -dict { PACKAGE_PIN M2 IOSTANDARD LVCMOS33 } [get_ports {cam_vsync}]
set_property -dict { PACKAGE_PIN N1 IOSTANDARD LVCMOS33 PULLUP false } [get_ports {cam_sioc}]
set_property -dict { PACKAGE_PIN N2 IOSTANDARD LVCMOS33 PULLUP false } [get_ports {cam_siod}]
set_property -dict { PACKAGE_PIN P1 IOSTANDARD LVCMOS33 } [get_ports {cam_reset_n}]
set_property -dict { PACKAGE_PIN R3 IOSTANDARD LVCMOS33 } [get_ports {cam_pwdn}]

# Camera D0..D7 -> DIP27..34
set_property -dict { PACKAGE_PIN T3 IOSTANDARD LVCMOS33 } [get_ports {cam_data[0]}]
set_property -dict { PACKAGE_PIN R2 IOSTANDARD LVCMOS33 } [get_ports {cam_data[1]}]
set_property -dict { PACKAGE_PIN T1 IOSTANDARD LVCMOS33 } [get_ports {cam_data[2]}]
set_property -dict { PACKAGE_PIN T2 IOSTANDARD LVCMOS33 } [get_ports {cam_data[3]}]
set_property -dict { PACKAGE_PIN U1 IOSTANDARD LVCMOS33 } [get_ports {cam_data[4]}]
set_property -dict { PACKAGE_PIN W2 IOSTANDARD LVCMOS33 } [get_ports {cam_data[5]}]
set_property -dict { PACKAGE_PIN V3 IOSTANDARD LVCMOS33 } [get_ports {cam_data[6]}]
set_property -dict { PACKAGE_PIN W5 IOSTANDARD LVCMOS33 } [get_ports {cam_data[7]}]

# Pixel capture is clocked by the camera-generated PCLK, fed through a clock-capable input.
# No create_clock on PCLK here: configure an appropriate PCLK input constraint after
# confirming the sensor clock divider and timing in the actual configuration.
# Conservative maximum 24MHz PCLK assumption; actual sensor output may be slower.
create_clock -period 41.667 -name camera_pclk [get_ports {cam_pclk}]
