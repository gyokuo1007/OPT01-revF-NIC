# Flash-boot settings.  CONFIGRATE 22 (SPI x1): the NIC image is 2 MB; at the default 3 MHz it takes 5-6 s to load and
# the slot's root port has already given up on the card by then (it stops the port and refclk when nothing answers at POST).
# 22 MHz loads in about 1 s.  Higher rates together with SPI x4 (50/66 MHz) did not boot on this card.
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 22 [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]