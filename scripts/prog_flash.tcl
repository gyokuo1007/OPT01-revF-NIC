# prog_flash_mon.tcl -- program the instrumented image (build/e1e_flash.mcs) into the
# on-board n25q64, using the sequence proven in earlier experiments:
#   PROGRAM.ADDRESS_RANGE use_file, PROGRAM.FILES (.mcs), PROGRAM.PRM_FILE,
#   UNUSED_PIN_TERMINATION pull-none, ERASE/CFG_PROGRAM/VERIFY on,
#   then startgroup -> create_hw_bitstream (SPI helper) -> program_hw_devices ->
#   refresh_hw_device -> program_hw_cfgmem -> endgroup
set ROOT [file normalize [file join [file dirname [info script]] ..]]
set MCS "$ROOT/build/e1e_flash.mcs"
set PRM "$ROOT/build/e1e_flash.prm"
puts "FM: mcs=[file exists $MCS] size=[file size $MCS] prm=[file exists $PRM]"
open_hw_manager
connect_hw_server
open_hw_target
set d [lindex [get_hw_devices xc7k70t_0] 0]
current_hw_device $d
refresh_hw_device -update_hw_probes false $d
puts "FM: before_done=[get_property REGISTER.CONFIG_STATUS.BIT14_DONE_PIN $d] boot=[get_property REGISTER.BOOT_STATUS $d]"
foreach c [get_hw_cfgmems] { catch {delete_hw_cfgmem $c} }
if {[catch {create_hw_cfgmem -hw_device $d [lindex [get_cfgmem_parts {n25q64-3.3v-spi-x1_x2_x4}] 0]} ec]} {
  puts "FM: create_err={$ec}"
  exit 1
}
set cm [get_property PROGRAM.HW_CFGMEM $d]
if {$cm eq ""} { set cm [lindex [get_hw_cfgmems] 0] }
set_property PROGRAM.ADDRESS_RANGE {use_file} $cm
set_property PROGRAM.FILES [list $MCS] $cm
catch {set_property PROGRAM.PRM_FILE $PRM $cm} ep
set_property PROGRAM.UNUSED_PIN_TERMINATION {pull-none} $cm
set_property PROGRAM.BLANK_CHECK 0 $cm
set_property PROGRAM.ERASE 1 $cm
set_property PROGRAM.CFG_PROGRAM 1 $cm
set_property PROGRAM.VERIFY 1 $cm
catch {set_property PROGRAM.CHECKSUM 0 $cm} ecs
puts "FM: files=[get_property PROGRAM.FILES $cm] prm_now=[get_property PROGRAM.PRM_FILE $cm] unused=[get_property PROGRAM.UNUSED_PIN_TERMINATION $cm]"
refresh_hw_device $d
startgroup
if {[catch {create_hw_bitstream -hw_device $d [get_property PROGRAM.HW_CFGMEM_BITFILE $d]} e1]} { puts "FM: helper_err={$e1}" } else { puts "FM: helper_created" }
if {[catch {program_hw_devices $d} e2]} { puts "FM: helper_prog_err={$e2}" } else { puts "FM: helper_programmed" }
refresh_hw_device $d
if {[catch {program_hw_cfgmem -hw_cfgmem $cm} e3]} { puts "FM: program_err={$e3}" } else { puts "FM: program_ok" }
endgroup
puts "FM: end"
exit 0


