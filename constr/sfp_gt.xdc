# sfp_gt.xdc -- implementation-only overrides for the PCS/PMA core's GTX.
# gig_ethernet_pcs_pma 16.2 leaves the 7-series GTX CPLL at x20 (CPLL_FBDIV 4 * CPLL_FBDIV_45 5), i.e. it assumes a
# 125 MHz reference even with RefClkRate = 156.25.  With the board's 156.25 MHz that gives 1.5625 Gb/s.
# x16 (4 * 4) gives a 2.5 GHz VCO and 1.25 Gb/s with TXOUT_DIV = RXOUT_DIV = 4.
set sfp_gt [get_cells -hierarchical -filter {NAME =~ *pcs_sfp_i*gtxe2_i && REF_NAME == GTXE2_CHANNEL}]
set_property CPLL_FBDIV_45 4 $sfp_gt
set_property RX_CLK25_DIV 7 $sfp_gt
set_property TX_CLK25_DIV 7 $sfp_gt
# The core also derives its user clocks from the reference: TXOUTCLKSEL = 3'b100 (refclk / 2) feeds an MMCM that is
# hard-wired for 62.5 MHz in (x16, /8 -> 125 MHz userclk2, /16 -> 62.5 MHz userclk).  With 156.25 MHz the MMCM input is
# 78.125 MHz and the user clocks come out at 156.25 / 78.125 MHz (measured 2026-11-12: userclk2 = 156.2515 MHz).
# The TX datapath then runs 25 % faster than the 1.25 Gb/s serializer: idles survive, frames and /C/ do not.
# VCO stays 1250 MHz; /10 -> 125 MHz, /20 -> 62.5 MHz.
set sfp_mmcm [get_cells -hierarchical -filter {NAME =~ *pcs_sfp_i*mmcm_adv_inst && REF_NAME == MMCME2_ADV}]
set_property CLKIN1_PERIOD 12.800 $sfp_mmcm
set_property CLKOUT0_DIVIDE_F 10.000 $sfp_mmcm
set_property CLKOUT1_DIVIDE 20 $sfp_mmcm
create_clock -period 12.800 [get_pins -of_objects $sfp_gt -filter {REF_PIN_NAME == TXOUTCLK}]
# s38: the cage A GTX (pcs_sfpb_i, site X0Y3) needs the same CPLL setting.  Its TXOUTCLK is not used (the
# shared userclk/userclk2 from pcs_sfp_i drive it); its RXOUTCLK clock comes from the IP's own constraints.
set sfp_gtb [get_cells -hierarchical -filter {NAME =~ *pcs_sfpb_i*gtxe2_i && REF_NAME == GTXE2_CHANNEL}]
set_property CPLL_FBDIV_45 4 $sfp_gtb
set_property RX_CLK25_DIV 7 $sfp_gtb
set_property TX_CLK25_DIV 7 $sfp_gtb