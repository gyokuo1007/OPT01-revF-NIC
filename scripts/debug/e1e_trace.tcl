# e1e_trace.tcl -- attach-only JTAG/VIO access for the e1000 builds.  Never programs the device.
#   env E1E_BUILD : build directory name (default build_e1e_s4)
#   env E1E_LINK  : 0/1  value driven on the VIO link_up bit (default 0).  KEEP IT CONSISTENT between
#                   calls: every index write also rewrites this bit.
#   env E1E_SEL   : 0 = register-access trace (default), 1 = transmit-frame capture, none = status only
#   env E1E_MAX   : cap on the number of entries dumped
# VIO out word (16 bit): [9:0] index, [11:10] source select, [15] link_up
set B "build_e1e_s9"
if {[info exists ::env(E1E_BUILD)]} { set B $::env(E1E_BUILD) }
set LINK 0
if {[info exists ::env(E1E_LINK)]} { set LINK $::env(E1E_LINK) }
set CLR 0
if {[info exists ::env(E1E_CLR)]} { set CLR $::env(E1E_CLR) }
set RESP 0
if {[info exists ::env(E1E_RESP)]} { set RESP $::env(E1E_RESP) }
set SEL 0
if {[info exists ::env(E1E_SEL)]} { set SEL $::env(E1E_SEL) }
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
catch {set_property OUTPUT_VALUE_RADIX HEX $pidx} e0
proc setidx {i} {
  global pidx vio LINK SEL RESP CLR
  set s $SEL
  if {$s eq "none"} { set s 0 }
  set v [expr {($LINK << 15) | ($RESP << 14) | ($CLR << 13) | ($s << 10) | $i}]
  set_property OUTPUT_VALUE [format %04X $v] $pidx
  commit_hw_vio $pidx
}
setidx 0
after 300
refresh_hw_vio $vio
foreach n {e1k_dbg_s2 irq_dbg_s2 fl_s2 /st_word txr_dbg_s2 txr1_dbg_s2 dma_dbg_s2 dmm_dbg_s2 rxr_dbg_s2 rsp_dbg_s2 csum_dbg_s2 tso_dbg_s2} {
  set p [P $n]
  if {$p ne ""} { puts "TR: [string trimleft $n /] = [get_property INPUT_VALUE $p]" }
}
set cnt 0
scan [get_property INPUT_VALUE $pcnt] %x cnt
puts "TR: link_bit=$LINK resp_bit=$RESP sel=$SEL trace_count=$cnt"
if {$SEL ne "none"} {
  set n $cnt
  if {$SEL == 1} {
    set w 0
    set pd [P dma_dbg_s2]
    scan [get_property INPUT_VALUE $pd] %x w
    set n [expr {($w >> 16) & 0x3ff}]
    puts "TR: capture_words=$n frames=[expr {$w & 0xffff}]"
  }
  if {[info exists ::env(E1E_MAX)] && $n > $::env(E1E_MAX)} { set n $::env(E1E_MAX) }
  for {set i 0} {$i < $n} {incr i} {
    setidx $i
    after 20
    refresh_hw_vio $vio
    puts "TR: [format %4d $i] [get_property INPUT_VALUE $pdat]"
  }
  setidx 0
}
puts "TR: end"
exit 0
