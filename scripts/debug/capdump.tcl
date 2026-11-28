# capdump.tcl -- dump the whole transmit capture log (512 x 64 bit) over the VIO, without clearing it.
#   env E1E_BUILD : build directory
# Header words are {F00D, frame_no, length, tag}; s47 tag = {txsm, ixsm, 6'd0, ipcss}.
set B $::env(E1E_BUILD)
set ROOT [file normalize [file join [file dirname [info script]] ..]]
set DIR "$ROOT/build/proj/pcie7x_mon.runs/impl_1/pcie_7x_top_aximm_hvs_70t"
open_hw_manager
connect_hw_server
open_hw_target
set d [lindex [get_hw_devices xc7k70t_0] 0]
current_hw_device $d
set_property PROBES.FILE "$DIR.ltx" $d
set_property FULL_PROBES.FILE "$DIR.ltx" $d
refresh_hw_device $d
set vio [lindex [get_hw_vios -of_objects $d] 0]
proc P {n} { return [lindex [get_hw_probes -quiet *$n] 0] }
set pidx [P tr_idx_m]
set pdat [P tr_data_s2]
catch {set_property OUTPUT_VALUE_RADIX HEX $pidx} e0
refresh_hw_vio $vio
puts "CD: svc_dbg=[get_property INPUT_VALUE [P svc_dbg_s2]] dma_dbg=[get_property INPUT_VALUE [P dma_dbg_s2]]"
for {set i 0} {$i < 512} {incr i} {
  set_property OUTPUT_VALUE [format %04X [expr {(1 << 10) | $i}]] $pidx
  commit_hw_vio $pidx
  after 5
  refresh_hw_vio $vio
  puts "CD: [format %3d $i] [get_property INPUT_VALUE $pdat]"
}
set_property OUTPUT_VALUE 0000 $pidx
commit_hw_vio $pidx
puts "CD: end"
exit 0
