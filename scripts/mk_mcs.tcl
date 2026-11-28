# mk_mcs.tcl -- make the SPI flash image (N25Q64, x1) from the built bitstream
set ROOT [file normalize [file join [file dirname [info script]] ..]]
write_cfgmem -format mcs -size 8 -interface SPIx1 -loadbit "up 0x00000000 $ROOT/build/proj/pcie7x_mon.runs/impl_1/pcie_7x_top_aximm_hvs_70t.bit" -force -file "$ROOT/build/e1e_flash"
puts "CFG: done"
exit 0


