# TEMPLATE ONLY: Do not use as a completed constraints file.
# Confirm the exact physical Cmod A7 revision, OV7670 breakout voltage and
# pin names, then consult the official Digilent Cmod A7 master XDC.
# No package pins are assumed in this package.
# Example once a PACKAGE_PIN has been independently verified:
# set_property -dict { PACKAGE_PIN <verified_pin> IOSTANDARD LVCMOS33 } [get_ports { cam_data[0] }]
# SIGNAL / BOARD DIP PIN / FPGA PACKAGE PIN / VOLTAGE CHECK
# XCLK       _____ _____ _____
# PCLK       _____ _____ _____   (prefer clock-capable input)
# VSYNC      _____ _____ _____
# HREF       _____ _____ _____
# D0         _____ _____ _____
# D1         _____ _____ _____
# D2         _____ _____ _____
# D3         _____ _____ _____
# D4         _____ _____ _____
# D5         _____ _____ _____
# D6         _____ _____ _____
# D7         _____ _____ _____
# SIOC       _____ _____ _____
# SIOD       _____ _____ _____   (pull-up to appropriate camera I/O VCC)
# GND        _____ n/a   _____
# VCC        _____ n/a   _____
# Camera RESET/PWDN if present: explicitly connect to valid inactive levels.
