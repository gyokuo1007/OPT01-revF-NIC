# PERST# (vendor 7_pcie_xdma_x4 pin.xdc line 16: C19 LVCMOS33)
set_property -dict {PACKAGE_PIN C19 IOSTANDARD LVCMOS33 PULLUP true} [get_ports sys_rst_n]
set_false_path -from [get_ports sys_rst_n]
