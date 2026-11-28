# e1e_evlog.tcl -- arm / dump the timestamped event log (s27 and later).  Attach-only.
#   env E1E_BUILD : build dir (default build_e1e_s27)
#   env EV_MODE   : arm | dump   (arm: mac_ctl[8] 0->1 restarts the log; dump: read all entries)
# VIO out1 = sfp_ctl, out3 = mac_ctl.  mac_ctl keeps its current value, only bit 8 changes.
# entry: {mask[15:0], info[15:0], ts[31:0]} ts in 16 ns ticks (user_clk 62.5 MHz)
set B "build_e1e_s27"
if {[info exists ::env(E1E_BUILD)]} { set B $::env(E1E_BUILD) }
set MODE dump
if {[info exists ::env(EV_MODE)]} { set MODE $::env(EV_MODE) }
set LINK 1
if {[info exists ::env(E1E_LINK)]} { set LINK $::env(E1E_LINK) }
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
set pcnt [P tr_cnt_s2]
set pmc [lindex [get_hw_probes -quiet {pcie_7x_top_aximm_i/mac_ctl}] 0]
catch {set_property OUTPUT_VALUE_RADIX HEX $pidx}
catch {set_property OUTPUT_VALUE_RADIX HEX $pmc}
proc setidx {i src} {
  global pidx LINK
  set v [expr {($LINK << 15) | ($src << 10) | $i}]
  set_property OUTPUT_VALUE [format %04X $v] $pidx
  commit_hw_vio $pidx
}
refresh_hw_vio $vio
set cur 0
scan [get_property OUTPUT_VALUE $pmc] %x cur
puts "EV: mac_ctl now = [format %08X $cur]"
if {$MODE eq "arm"} {
  set_property OUTPUT_VALUE [format %08X [expr {$cur & ~0x100}]] $pmc
  commit_hw_vio $pmc
  after 200
  set_property OUTPUT_VALUE [format %08X [expr {$cur | 0x100}]] $pmc
  commit_hw_vio $pmc
  puts "EV: armed"
  exit 0
}
setidx 0 3
after 300
refresh_hw_vio $vio
set cnt 0
scan [get_property INPUT_VALUE $pcnt] %x cnt
puts "EV: count=$cnt"
for {set i 0} {$i < $cnt} {incr i} {
  setidx $i 3
  after 15
  refresh_hw_vio $vio
  puts "EV: [format %4d $i] [get_property INPUT_VALUE $pdat]"
}
setidx 0 0
puts "EV: end"
exit 0
