# e1e_mac.tcl -- attach only: set the MAC control word (probe_out3) and read the MAC
# observations plus the SFP link status.
#   env E1E_BUILD  : build directory (default build_e1e_s15)
#   env E1E_MACCTL : hex value for probe_out3 (omit to leave it unchanged)
#        [0] bridge enable        [1] accept every destination   [2] reverse FCS byte order
#        [3] force link up        [4] accept multicast/broadcast  [5] drop frames with rx_er
#   env E1E_SFPCTL : hex value for probe_out1 (omit to leave it unchanged); see e1e_sfp.tcl
#   env E1E_N      : number of samples (default 4), 1 s apart
set B "build_e1e_s15"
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
puts "MC: nprobes=[llength [get_hw_probes -quiet]]"
proc P {n} { return [lindex [get_hw_probes -quiet *$n] 0] }

set pctl [P mac_ctl]
set sctl [P sfp_ctl]
foreach p [list $pctl $sctl] { catch {set_property OUTPUT_VALUE_RADIX HEX $p} e }

if {[info exists ::env(E1E_SFPCTL)] && $::env(E1E_SFPCTL) ne ""} {
  set_property OUTPUT_VALUE [format %08X [expr 0x$::env(E1E_SFPCTL)]] $sctl
  commit_hw_vio $sctl
  puts "MC: sfp_ctl set to [format %08X [expr 0x$::env(E1E_SFPCTL)]]"
  after 1500
}
if {[info exists ::env(E1E_MACCTL)] && $::env(E1E_MACCTL) ne ""} {
  set_property OUTPUT_VALUE [format %08X [expr 0x$::env(E1E_MACCTL)]] $pctl
  commit_hw_vio $pctl
  puts "MC: mac_ctl set to [format %08X [expr 0x$::env(E1E_MACCTL)]]"
  after 1000
}
puts "MC: mac_ctl now = [get_property OUTPUT_VALUE $pctl]   sfp_ctl now = [get_property OUTPUT_VALUE $sctl]"

proc hx {p} { set v [get_property INPUT_VALUE $p]; if {[catch {scan $v %x x}]} { set x 0 }; return $x }

for {set i 0} {$i < $N} {incr i} {
  refresh_hw_vio $vio
  set o0 [hx [P mac_obs0]]; set o1 [hx [P mac_obs1]]; set o2 [hx [P mac_obs2]]
  set o3 [hx [P mac_obs3]]; set o4 [hx [P mac_obs4]]; set o5 [hx [P mac_obs5]]; set o6 [hx [P mac_obs6]]
  set o7 -1; set o8 -1; set o9 -1
  catch { set o7 [hx [P mac_obs7]]; set o8 [hx [P mac_obs8]]; set o9 [hx [P mac_obs9]] }
  set st [hx [P sfp_st_s2]]; set cn [hx [P sfp_cnt_s2]]
  set sv [expr {($st >> 16) & 0xffff}]
  set gw [expr {$o6 & 0xfff}]; set uw [expr {($o6 >> 12) & 0xfff}]
  puts [format "MC: tx_wire=%d rx_pub=%d rx_seen=%d ring_deliv=%d | crc_bad=%d code_drop=%d short=%d long=%d | filt=%d noslot=%d tx_lost=%d" \
        [expr {($o0>>24)&0xff}] [expr {($o0>>16)&0xff}] [expr {($o0>>8)&0xff}] [expr {$o0&0xff}] \
        [expr {($o1>>24)&0xff}] [expr {($o1>>16)&0xff}] [expr {($o1>>8)&0xff}] [expr {$o1&0xff}] \
        [expr {($o2>>24)&0xff}] [expr {($o2>>16)&0xff}] [expr {($o2>>8)&0xff}]]
  puts [format "MC: first8=%08X %08X | pay_len=%d raw_len=%d" $o3 $o4 [expr {($o5>>12)&0xfff}] [expr {$o5&0xfff}]]
  puts [format "MC: tail=%08X %08X crc_end=%08X | ever_ok=%d ever_crc=%d ever_filt=%d ever_len=%d ever_code=%d ever_slot=%d last_ok=%d" $o7 $o8 $o9  [expr {($o5>>31)&1}] [expr {($o5>>30)&1}] [expr {($o5>>29)&1}] [expr {($o5>>28)&1}] [expr {($o5>>27)&1}] [expr {($o5>>26)&1}] [expr {($o5>>25)&1}]]
  puts [format "MC: diag take=%d valid=%d rxack=%d rxpub_ub=%d tx_skip=%d | tpend_g=%d tcon=%d" [expr {($uw>>6)&1}] [expr {($uw>>5)&1}] [expr {($uw>>3)&3}] [expr {($uw>>1)&3}] [expr {$uw&1}] [expr {($gw>>2)&3}] [expr {$gw&3}]]
  puts [format "MC: tx_st=%d ract=%d rerr=%d rfull=%d rpre=%d en_g=%d | del_st=%d link_seen=%d force=%d en_u=%d | pcs_link=%d sync=%d hb=%02X rx_er=%d rx_frames=%d" \
        [expr {($gw>>9)&7}] [expr {($gw>>8)&1}] [expr {($gw>>7)&1}] [expr {($gw>>6)&1}] [expr {($gw>>5)&1}] [expr {($gw>>4)&1}] \
        [expr {($uw>>10)&3}] [expr {($uw>>9)&1}] [expr {($uw>>8)&1}] [expr {($uw>>7)&1}] \
        [expr {$sv&1}] [expr {($sv>>1)&1}] [expr {($cn>>24)&0xff}] [expr {($cn>>16)&0xff}] [expr {$cn&0xffff}]]
  after 1000
}
puts "MC: end"
exit 0
