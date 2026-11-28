# jtag.tcl -- load the built bitstream into the FPGA (SRAM, not flash).  A power cycle brings back the flash image.
# After this, restart Windows (not shut down): a warm restart keeps the SRAM image and re-trains PCIe.
set ROOT [file normalize [file join [file dirname [info script]] ..]]
set BIT "$ROOT/build/proj/pcie7x_mon.runs/impl_1/pcie_7x_top_aximm_hvs_70t.bit"
puts "VX: bit=[file exists $BIT] size=[file size $BIT]"
open_hw_manager
connect_hw_server
open_hw_target
set d [lindex [get_hw_devices xc7k70t_0] 0]
current_hw_device $d
refresh_hw_device -update_hw_probes false $d
set_property PROBES.FILE {} $d
set_property FULL_PROBES.FILE {} $d
set_property PROGRAM.FILE $BIT $d
if {[catch {program_hw_devices $d} e]} { puts "VX: program_err={$e}"; exit 1 }
refresh_hw_device -update_hw_probes false $d
puts "VX: done=[get_property REGISTER.CONFIG_STATUS.BIT14_DONE_PIN $d]"
puts "VX: end"
exit 0


