# build.tcl -- builds the bitstream (version s80).  History of the versions: (s80: 82574 interrupt auto-mask CTRL_EXT.IAME + IAM on ICR read when INT_ASSERTED, ICS write re-sends an MSI (e1000e/Linux Tx timeouts); s79: release candidate -- s78 without the ILA (FCS counters kept); s78: MIG reset held until a valid temperature is on device_temp_i (drift-tracking reference); s77: MIG reference clock back to the maker's setting (system clock) after a single-bit DDR error was captured; s76: diagnosis build -- FCS checkers before/after the RX emulator (status word 106) and ILA ila_emu on it; s75: DDR read only behind a 2.5..5 us old commit pointer, FIFO overflow/underflow counters in status words 104/105; s74: network emulator buffer in the board DDR2 via MIG (2 x 128 MB), status words 102..104; s73: no built-in presets, no browser pop-ups, RESET STATS also resets graphs + XADC min/max; s71: aligned grid layout, emulator queue cap per direction; s70: stats clear GET /r, balanced layout, editable presets, emulator per direction, kbit/s limit, presets, header badge, /h retry; s69: ABOUT without port rows; s68: svc IP checksum flag registered (timing), quieter cable test, mix 2x2, button labels swapped; s67: ABOUT tile, RX/TX direction labels; s66: range buttons in LIVE, emulator ON/OFF + RESET, fits full screen; s65: wide dashboard layout; s64: network emulator + traffic mix + /s settings; s63: total traffic RX/TX wrap words fixed; s62: PHY error total ignores unanswered polls; s61: English labels, LIVE/DEVICE split, no uptime; s61: packets/errors/totals/uptime/partner, linear traffic axis; s59: log axis; s58: history ring + /h; s57: cable test once at start-up, log traffic graph, unit labels; s56: wire byte counters + live graphs, up to 6 segments; s55 redesign; s54 web page; s53 XADC) -- the 82574L compatible NIC of s13 plus the MAC layer
# (e1000_gmii_mac.v): GMII framing in both directions and the asynchronous bridge between
# the PCIe user clock (62.5 MHz) and the SFP userclk2 (125 MHz).
# VIO gained probe_out3 (MAC control) and probe_in18..24 (MAC observations).
# paths are relative to this repository
set ROOT [file normalize [file join [file dirname [info script]] ..]]
set OSS  "$ROOT/third_party/pcie_7x"
set OUT  "$ROOT/build"
file mkdir $OUT
set wd [pwd]
cd $OUT

create_project -part xc7k70tfbg676-2 -force pcie7x_mon $OUT/proj
set_property target_language Verilog [current_project]
set_param general.maxThreads 8
# keep synthesized IP (vio, pcs) between builds: the project itself is recreated every time
config_ip_cache -use_cache_location $ROOT/build/ip_cache

create_ip -name vio -version 3.0 -vendor xilinx.com -library ip -module_name vio_pcie
set ip [get_ips vio_pcie]
puts "MB: ipdef=[get_property IPDEF $ip]"
set_property -dict [list \
  CONFIG.C_NUM_PROBE_IN {29} \
  CONFIG.C_PROBE_IN28_WIDTH {32} \
  CONFIG.C_PROBE_IN17_WIDTH {4} \
  CONFIG.C_PROBE_IN15_WIDTH {32} \
  CONFIG.C_PROBE_IN16_WIDTH {32} \
  CONFIG.C_PROBE_IN14_WIDTH {32} \
  CONFIG.C_PROBE_IN13_WIDTH {32} \
  CONFIG.C_PROBE_IN11_WIDTH {32} \
  CONFIG.C_PROBE_IN12_WIDTH {32} \
  CONFIG.C_PROBE_IN8_WIDTH {32} \
  CONFIG.C_PROBE_IN9_WIDTH {32} \
  CONFIG.C_PROBE_IN10_WIDTH {32} \
  CONFIG.C_PROBE_IN6_WIDTH {64} \
  CONFIG.C_PROBE_IN7_WIDTH {11} \
  CONFIG.C_PROBE_IN18_WIDTH {32} \
  CONFIG.C_PROBE_IN19_WIDTH {32} \
  CONFIG.C_PROBE_IN20_WIDTH {32} \
  CONFIG.C_PROBE_IN21_WIDTH {32} \
  CONFIG.C_PROBE_IN22_WIDTH {32} \
  CONFIG.C_PROBE_IN23_WIDTH {32} \
  CONFIG.C_PROBE_IN24_WIDTH {32} \
  CONFIG.C_PROBE_IN25_WIDTH {32} \
  CONFIG.C_PROBE_IN26_WIDTH {32} \
  CONFIG.C_PROBE_IN27_WIDTH {32} \
  CONFIG.C_NUM_PROBE_OUT {4} \
  CONFIG.C_PROBE_OUT2_WIDTH {4} \
  CONFIG.C_PROBE_OUT1_WIDTH {32} \
  CONFIG.C_PROBE_OUT1_INIT_VAL {0x00200010} \
  CONFIG.C_PROBE_OUT3_INIT_VAL {0x00000211} \
  CONFIG.C_PROBE_OUT0_WIDTH {16} \
  CONFIG.C_PROBE_OUT3_WIDTH {32} \
  CONFIG.C_PROBE_IN0_WIDTH {32} \
  CONFIG.C_PROBE_IN1_WIDTH {32} \
  CONFIG.C_PROBE_IN2_WIDTH {32} \
  CONFIG.C_PROBE_IN3_WIDTH {32} \
  CONFIG.C_PROBE_IN4_WIDTH {64} \
  CONFIG.C_PROBE_IN5_WIDTH {8} \
] $ip
puts "MB: num_in=[get_property CONFIG.C_NUM_PROBE_IN $ip] num_out=[get_property CONFIG.C_NUM_PROBE_OUT $ip]"
puts "MB: init out1=[get_property CONFIG.C_PROBE_OUT1_INIT_VAL $ip] out3=[get_property CONFIG.C_PROBE_OUT3_INIT_VAL $ip] out0=[get_property CONFIG.C_PROBE_OUT0_INIT_VAL $ip]"

create_ip -name gig_ethernet_pcs_pma -vendor xilinx.com -library ip -module_name pcs_sfp
set_property -dict [list \
  CONFIG.Standard {BOTH} \
  CONFIG.Physical_Interface {Transceiver} \
  CONFIG.SupportLevel {Include_Shared_Logic_in_Core} \
  CONFIG.RefClkRate {156.25} \
  CONFIG.Management_Interface {false} \
  CONFIG.Auto_Negotiation {true} \
  CONFIG.MaxDataRate {1G} \
  CONFIG.TransceiverControl {true} \
] [get_ips pcs_sfp]
puts "MB: pcs refclk=[get_property CONFIG.RefClkRate [get_ips pcs_sfp]] std=[get_property CONFIG.Standard [get_ips pcs_sfp]]"

# s50: second PCS/PMA for cage A (site X0Y3), shared clocking from pcs_sfp
create_ip -name gig_ethernet_pcs_pma -vendor xilinx.com -library ip -module_name pcs_sfpb
set_property -dict [list \
  CONFIG.Standard {BOTH} \
  CONFIG.Physical_Interface {Transceiver} \
  CONFIG.SupportLevel {Include_Shared_Logic_in_Example_Design} \
  CONFIG.RefClkRate {156.25} \
  CONFIG.Management_Interface {false} \
  CONFIG.Auto_Negotiation {true} \
  CONFIG.MaxDataRate {1G} \
  CONFIG.TransceiverControl {true} \
] [get_ips pcs_sfpb]
puts "MB: pcsb support=[get_property CONFIG.SupportLevel [get_ips pcs_sfpb]]"

# s50: Xilinx 7 Series Integrated Block for PCI Express, Gen2 x4, presented as the 82574L
create_ip -name pcie_7x -vendor xilinx.com -library ip -module_name pcie_x4
set_property -dict [list \
  CONFIG.Maximum_Link_Width {X4} CONFIG.Link_Speed {5.0_GT/s} CONFIG.Trgt_Link_Speed {4'h2} \
  CONFIG.Interface_Width {64_bit} CONFIG.User_Clk_Freq {250} CONFIG.Ref_Clk_Freq {100_MHz} \
  CONFIG.Vendor_ID {8086} CONFIG.Device_ID {10D3} CONFIG.Revision_ID {00} \
  CONFIG.Subsystem_Vendor_ID {8086} CONFIG.Subsystem_ID {A01F} \
  CONFIG.Class_Code_Base {02} CONFIG.Class_Code_Sub {00} CONFIG.Class_Code_Interface {00} \
  CONFIG.Bar0_Enabled {true} CONFIG.Bar0_Type {Memory} CONFIG.Bar0_64bit {false} CONFIG.Bar0_Prefetchable {false} \
  CONFIG.Bar0_Scale {Kilobytes} CONFIG.Bar0_Size {128} \
  CONFIG.Max_Payload_Size {256_bytes} \
] [get_ips pcie_x4]
foreach p {Vendor_ID Device_ID Subsystem_ID Class_Code_Base Class_Code_Sub Bar0_Size Bar0_Scale Bar0_64bit Link_Speed Maximum_Link_Width User_Clk_Freq Max_Payload_Size MSI_Enabled} { catch { puts "MB: pcie $p=[get_property CONFIG.$p [get_ips pcie_x4]]" } }

# s74: MIG 7 Series DDR2 controller, settings from the board maker's example (e1000/mig_ddr2.prj: 32-bit DDR2-800,
# 400 MHz no-buffer system clock, XADC off -> device_temp_i, strict ordering)
create_ip -name mig_7series -vendor xilinx.com -library ip -version 4.2 -module_name mig_ddr2
set ip [get_ips mig_ddr2]
file copy -force $ROOT/rtl/mig_ddr2.prj [get_property IP_DIR $ip]/mig_ddr2.prj
set_property -dict [list CONFIG.XML_INPUT_FILE {mig_ddr2.prj} CONFIG.RESET_BOARD_INTERFACE {Custom} CONFIG.MIG_DONT_TOUCH_PARAM {Custom} CONFIG.BOARD_MIG_PARAM {Custom}] $ip
puts "MB: mig ipdir=[get_property IP_DIR $ip]"
foreach f [list \
  $OSS/src/xilinx_pcie_mmcm.v \
  $OSS/src/pipe_clock.v \
  $OSS/src/pipe_wrapper.v \
  $OSS/src/pipe_wrapper_gtx.v \
  $OSS/src/pcie_block.v \
  $OSS/src/pcie_7x.v \
  $OSS/src/pcie_brams.v \
  $OSS/src/pcie_axi_rx.v \
  $OSS/src/pcie_axi_tx.v \
  $OSS/src/pcie_tx_thrtl_ctl.v \
  $OSS/src/axil_to_al.v \
  $OSS/src/axis_pcie_to_al_us.v \
  $ROOT/rtl/e1000_regs.v \
  $ROOT/rtl/e1000_irq.v \
  $ROOT/rtl/e1000_dma.v \
  $ROOT/rtl/e1000_rx.v \
  $ROOT/rtl/e1000_csum.v \
  $ROOT/rtl/e1000_tso.v \
$ROOT/rtl/e1000_evlog.v \
$ROOT/rtl/e1000_txcdc.v \
  $ROOT/rtl/e1000_gmii_mac.v \
  $ROOT/rtl/e1000_xip.v \
  $ROOT/rtl/e1000_svc54.v \
  $ROOT/rtl/e1000_sfpmgmt.v \
  $ROOT/rtl/e1000_sysmon.v \
  $ROOT/rtl/e1000_hist.v \
  $ROOT/rtl/e1000_fstats.v \
  $ROOT/rtl/e1000_impair_ddr.v \
  $ROOT/rtl/e1000_ddrq.v \
  $ROOT/rtl/e1000_crcchk.v \
  $ROOT/rtl/xip/pcie_x4_support.v \
  $ROOT/rtl/xip/pcie_x4_pipe_clock.v \
  $ROOT/rtl/pcie_7x_top_e1000e.v \
  $ROOT/rtl/hvs_e1000_top_sfp.v ] {
  if {[file exists $f]} { add_files -fileset sources_1 $f } else { puts "MB: MISSING $f" }
}
add_files -fileset constrs_1 $ROOT/constr/pcie_xip.xdc
add_files -fileset constrs_1 $ROOT/constr/cfg_flash_r22.xdc
add_files -fileset constrs_1 $ROOT/constr/rst.xdc
add_files -fileset constrs_1 $ROOT/constr/sfp.xdc
add_files -fileset constrs_1 $ROOT/constr/sfp_gt.xdc
add_files -fileset constrs_1 $ROOT/constr/mac_clk_s74.xdc
set_property USED_IN_SYNTHESIS false [get_files $ROOT/constr/sfp_gt.xdc]
set_property USED_IN_SYNTHESIS false [get_files $ROOT/constr/mac_clk_s74.xdc]
set_property include_dirs [list $ROOT/rtl] [current_fileset]
set_property top pcie_7x_top_aximm_hvs_70t [current_fileset]
update_compile_order -fileset sources_1

set_property STEPS.SYNTH_DESIGN.TCL.PRE $ROOT/scripts/fast_pre.tcl [get_runs synth_1]
set_property strategy Flow_RuntimeOptimized [get_runs synth_1]
reset_run synth_1
launch_runs synth_1 -jobs 16
wait_on_run synth_1
puts "MB: synth=[get_property STATUS [get_runs synth_1]]"
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} { puts "MB_BUILD_ABORT_SYNTH"; exit 1 }

# catch a RAM that did not infer as block RAM before wasting four minutes in implementation:
# a dissolved 1024 x 32 array shows up as tens of thousands of extra LUTs and registers.
set ur "$OUT/proj/pcie7x_mon.runs/synth_1/pcie_7x_top_aximm_hvs_70t_utilization_synth.rpt"
set lutn 0; set ffn 0
if {[file exists $ur]} {
  set fh [open $ur r]
  while {[gets $fh line] >= 0} {
    if {[regexp {Slice LUTs\* +\| +([0-9]+)} $line -> n]} { set lutn $n }
    if {[regexp {Slice Registers +\| +([0-9]+)} $line -> n]} { set ffn $n }
  }
  close $fh
}
puts "MB: SYNTH_LUTS $lutn  SYNTH_FF $ffn"
if {$lutn > 40000 || $ffn > 78000} { puts "MB_BUILD_ABORT_UTILIZATION"; exit 1 }

set_property strategy Flow_RuntimeOptimized [get_runs impl_1]
set_property STEPS.OPT_DESIGN.TCL.PRE $ROOT/scripts/fast_pre.tcl [get_runs impl_1]
reset_run impl_1
launch_runs impl_1 -to_step write_bitstream -jobs 16
wait_on_run impl_1
puts "MB: impl=[get_property STATUS [get_runs impl_1]]"
set bit "$OUT/proj/pcie7x_mon.runs/impl_1/pcie_7x_top_aximm_hvs_70t.bit"
if {![file exists $bit]} { puts "MB_BUILD_ABORT_NO_BIT"; exit 1 }
puts "MB: BIT_OK $bit [file size $bit]"
# (GT attribute check via open_run removed for speed; see sfp_gt.xdc)
set rpt "$OUT/proj/pcie7x_mon.runs/impl_1/pcie_7x_top_aximm_hvs_70t_timing_summary_routed.rpt"
if {[file exists $rpt]} {
  set fh [open $rpt r]
  set n 0
  while {[gets $fh line] >= 0 && $n < 400} { incr n; if {[string match "*WNS*" $line] || [string match "*Timing constraints are not met*" $line] || [string match "*All user specified timing constraints are met*" $line]} { puts "MB: TIM $line" } }
  close $fh
}
# clock pairs that must never be timed: the MAC crosses them through BRAMs and gray counters
foreach f [glob -nocomplain $OUT/e1e.*] { puts "MB: out=$f size=[file size $f]" }
set rpt [glob -nocomplain $OUT/proj/pcie7x_mon.runs/impl_1/*clock_utilization_routed.rpt]
puts "MB: clkrpt=$rpt"
puts "MB_BUILD_DONE"
cd $wd
exit 0









