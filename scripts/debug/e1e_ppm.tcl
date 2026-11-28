# e1e_ppm.tcl -- attach-only: read the clock offset meter (tr_data source 2 = {rx_edges, tx_edges}).
#   env E1E_BUILD : build directory (default build_e1e_s21)   env E1E_N : samples (default 4), 1.5 s apart
# Leaves link / responder / clear bits at 0.
set B "build_e1e_s21"
if {[info exists ::env(E1E_BUILD)]} { set B $::env(E1E_BUILD) }
set N 4
if {[info exists ::env(E1E_N)]} { set N $::env(E1E_N) }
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
set_property OUTPUT_VALUE 0800 $pidx
commit_hw_vio $pidx
for {set i 0} {$i < $N} {incr i} {
  after 1500
  refresh_hw_vio $vio
  puts "PPM: [get_property INPUT_VALUE $pdat]"
}
set_property OUTPUT_VALUE 0000 $pidx
commit_hw_vio $pidx
puts "PPM: end"
exit 0
