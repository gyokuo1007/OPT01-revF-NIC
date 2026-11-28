# pcie_xip.xdc -- s39: Xilinx 7 Series PCIe (Gen2 x4) on the HVS K70T card
# lanes: placed by the IP on GTXE2_CHANNEL_X0Y7..X0Y4 = B6/A4, C4/B2, E4/D2, G4/F2 (vendor pin.xdc)
set_property PACKAGE_PIN D6 [get_ports sys_clk_p]
set_property PACKAGE_PIN D5 [get_ports sys_clk_n]
create_clock -name sys_clk -period 10 [get_ports sys_clk_p]
# monitor clock (200 MHz board oscillator), as in probe/mon.xdc but without its OSS clock groups
set_property PACKAGE_PIN AA10 [get_ports mon_clk_p]
set_property PACKAGE_PIN AB10 [get_ports mon_clk_n]
set_property IOSTANDARD DIFF_SSTL18_I [get_ports mon_clk_p]
set_property IOSTANDARD DIFF_SSTL18_I [get_ports mon_clk_n]
create_clock -period 5.000 -name mon_clk_p [get_ports mon_clk_p]
# LEDs
set_property -dict {PACKAGE_PIN E15 IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN E16 IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN E17 IOSTANDARD LVCMOS33} [get_ports {led[2]}]
set_property -dict {PACKAGE_PIN E18 IOSTANDARD LVCMOS33} [get_ports {led[3]}]
# from the Xilinx example design (pipe clock select)
set_false_path -to [get_pins -hierarchical -filter {NAME =~ *xip_i/pcie_x4_support_i/pipe_clock_i/pclk_i1_bufgctrl.pclk_i1/S0}]
set_false_path -to [get_pins -hierarchical -filter {NAME =~ *xip_i/pcie_x4_support_i/pipe_clock_i/pclk_i1_bufgctrl.pclk_i1/S1}]
set_case_analysis 1 [get_pins -hierarchical -filter {NAME =~ *xip_i/pcie_x4_support_i/pipe_clock_i/pclk_i1_bufgctrl.pclk_i1/S0}]
set_case_analysis 0 [get_pins -hierarchical -filter {NAME =~ *xip_i/pcie_x4_support_i/pipe_clock_i/pclk_i1_bufgctrl.pclk_i1/S1}]
set_property DONT_TOUCH true [get_cells -of [get_nets -of [get_pins -hierarchical -filter {NAME =~ *xip_i/pcie_x4_support_i/pipe_clock_i/pclk_i1_bufgctrl.pclk_i1/S0}]]]
