# mac_clk_s74.xdc -- s74 clock domains, all mutually asynchronous (implementation only).
# Same as mac_clk_s39.xdc plus the DDR2 tree: the 400 MHz MMCM on mon_clk (ddr_mmcm) and every clock the
# MIG core derives from it (memory clocks and ui_clk 100 MHz).  The emulator crosses into it only through
# XPM async FIFOs and two-flop synchronisers.
set_clock_groups -asynchronous \
  -group [get_clocks -include_generated_clocks -of_objects [get_pins -hierarchical -filter {NAME =~ *xip_i/pcie_x4_support_i/* && REF_PIN_NAME == TXOUTCLK}]] \
  -group [get_clocks sys_clk] \
  -group [get_clocks -include_generated_clocks -of_objects [get_pins -hierarchical -filter {NAME =~ *pcs_sfp*gtxe2_i/* && (REF_PIN_NAME == TXOUTCLK || REF_PIN_NAME == RXOUTCLK)}]] \
  -group [get_clocks sfp_refclk] \
  -group [get_clocks mon_clk_p] \
  -group [get_clocks -of_objects [get_pins -hierarchical -filter {NAME =~ *xip_i/nic_mmcm/CLKOUT0}]] \
  -group [get_clocks -include_generated_clocks -of_objects [get_pins -hierarchical -filter {NAME =~ *ddr_mmcm/CLKOUT0}]]
