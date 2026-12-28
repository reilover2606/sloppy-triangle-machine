# Builds everything for a KV260 board: build/vivado/sloppy.bit, which goes on the
# chip, and build/vivado/sloppy.xsa, which tells software tools what is in it.
#
#   vivado -mode batch -source vivado/build.tcl
#   vivado -mode batch -source vivado/build.tcl -tclargs mhz 100 texture 1 jobs 4
#   vivado -mode batch -source vivado/build.tcl -tclargs mhz 150 recipes 1
#
# Run timing.tcl first, and choose an mhz below what it finds. The settings are the same.
# How it went, also when it didn't fit, is in build/vivado/build.txt.
#
#   processor, HPM0_LPD ---> registers, at 0x80000000
#   machine, drawing    ---> memory, HP1        machine, screen ---> memory, HP3
#   video               ---> the chip's DisplayPort, which also feeds the HDMI socket
source [file join [file dirname [file normalize [info script]]] common.tcl]
set s [settings {mhz 100 texture 1 width 1008 height 672 layers 2 pipes 2 recipes 0 cooks 8 jobs 4}]
need_part $part
set out [file join $root build vivado]
file mkdir $out
file delete [file join $out build.txt]

set board [lindex [get_board_parts -quiet "*:kv260_som:*" -latest_file_version] 0]
if {$board eq ""} {
  error "This Vivado doesn't know the KV260 board. In Vivado, open Tools > Vivado Store > Boards, and install\
         the Kria KV260 files."
}
create_project -force sloppy [file join $out project] -part $part
set_property board_part $board [current_project]
# the board the chip's module sits on, which has the display, network and card sockets
set_property board_connections {som240_1_connector xilinx.com:kv260_carrier:som240_1_connector:1.3} [current_project]

add_files -norecurse [glob [file join $root rtl *.v]] [file join $here kv260_glue.v]
add_files -fileset constrs_1 -norecurse [file join $here kv260.xdc] [file join $here crossings.xdc]
set crossings [get_files crossings.xdc]
set_property used_in_synthesis false $crossings
set_property processing_order LATE $crossings
update_compile_order -fileset sources_1

# --------------------------------------------------------------------- the blocks
create_bd_design board
proc ip {name kind args} {
  set cell [create_bd_cell -type ip -vlnv [lindex [lsort -dictionary [get_ipdefs "xilinx.com:ip:$kind:*"]] end] $name]
  if {[llength $args]} { set_property -dict $args $cell }
  return $cell
}
set ps [ip ps zynq_ultra_ps_e]
apply_bd_automation -rule xilinx.com:bd_rule:zynq_ultra_ps_e -config {apply_board_preset "1"} $ps
set_property -dict {
  CONFIG.PSU__FPGA_PL0_ENABLE 1
  CONFIG.PSU__CRL_APB__PL0_REF_CTRL__FREQMHZ 100
  CONFIG.PSU__NUM_FABRIC_RESETS 1
  CONFIG.PSU__USE__M_AXI_GP0 0
  CONFIG.PSU__USE__M_AXI_GP1 0
  CONFIG.PSU__USE__M_AXI_GP2 1
  CONFIG.PSU__MAXIGP2__DATA_WIDTH 32
  CONFIG.PSU__USE__S_AXI_GP3 1
  CONFIG.PSU__SAXIGP3__DATA_WIDTH 128
  CONFIG.PSU__USE__S_AXI_GP5 1
  CONFIG.PSU__SAXIGP5__DATA_WIDTH 128
  CONFIG.PSU__USE__IRQ0 1
  CONFIG.PSU__USE__VIDEO 1
  CONFIG.PSU__TTC0__WAVEOUT__ENABLE 1
  CONFIG.PSU__TTC0__WAVEOUT__IO EMIO
} $ps
if {[get_property CONFIG.PSU__DISPLAYPORT__PERIPHERAL__ENABLE $ps] != 1} {
  puts "WARNING: the board files didn't turn on the DisplayPort. Drawing will work, but the screen won't."
}

set machine [create_bd_cell -type module -reference sloppy_system machine]
set_property -dict [list CONFIG.WIDTH [dict get $s width] CONFIG.HEIGHT [dict get $s height] \
  CONFIG.K [dict get $s layers] CONFIG.PIPES [dict get $s pipes] CONFIG.TEXTURE [dict get $s texture] \
  CONFIG.RECIPES [dict get $s recipes] CONFIG.COOKS_LOG [cooks_log $s]] $machine
create_bd_cell -type module -reference kv260_glue glue

# One clock generator each: together, they couldn't both hit their speed exactly.
ip clock_a clk_wiz CONFIG.CLKOUT1_REQUESTED_OUT_FREQ [dict get $s mhz] CONFIG.PRIM_SOURCE Global_buffer CONFIG.USE_RESET false CONFIG.USE_LOCKED true
ip clock_p clk_wiz CONFIG.CLKOUT1_REQUESTED_OUT_FREQ 74.25 CONFIG.PRIM_SOURCE Global_buffer CONFIG.USE_RESET false CONFIG.USE_LOCKED true
ip reset proc_sys_reset
foreach name {to_registers to_memory to_screen_memory} { ip $name smartconnect CONFIG.NUM_SI 1 CONFIG.NUM_MI 1 }

# ---------------------------------------------------------------------- the wires
proc wire {from args} {
  foreach to $args { connect_bd_net [get_bd_pins $from] [get_bd_pins $to] }
}
proc bus {from to} { connect_bd_intf_net [get_bd_intf_pins $from] [get_bd_intf_pins $to] }
wire ps/pl_clk0        clock_a/clk_in1 clock_p/clk_in1
wire clock_a/clk_out1  machine/aclk reset/slowest_sync_clk to_registers/aclk to_memory/aclk to_screen_memory/aclk \
                       ps/maxihpm0_lpd_aclk ps/saxihp1_fpd_aclk ps/saxihp3_fpd_aclk
wire clock_p/clk_out1  machine/pclk glue/pclk ps/dp_video_in_clk
wire clock_a/locked    glue/locked_a
wire clock_p/locked    glue/locked_p
wire glue/locked       reset/dcm_locked
wire ps/pl_resetn0     reset/ext_reset_in
wire reset/peripheral_aresetn  machine/aresetn to_registers/aresetn to_memory/aresetn to_screen_memory/aresetn
wire machine/irq       ps/pl_ps_irq0
foreach name {vid_de vid_hsync vid_vsync vid_rgb} { wire machine/$name glue/$name }
wire glue/dp_de        ps/dp_live_video_in_de
wire glue/dp_hsync     ps/dp_live_video_in_hsync
wire glue/dp_vsync     ps/dp_live_video_in_vsync
wire glue/dp_pixel     ps/dp_live_video_in_pixel1
wire ps/emio_ttc0_wave_o glue/timer
create_bd_port -dir O fan
connect_bd_net [get_bd_pins glue/fan] [get_bd_ports fan]

bus ps/M_AXI_HPM0_LPD         to_registers/S00_AXI
bus to_registers/M00_AXI      machine/s_axi
bus machine/m_axi             to_memory/S00_AXI
bus to_memory/M00_AXI         ps/S_AXI_HP1_FPD
bus machine/v_axi             to_screen_memory/S00_AXI
bus to_screen_memory/M00_AXI  ps/S_AXI_HP3_FPD

# The machine's addresses are 32 bits, so it sees the first 2 GB of memory, at the
# addresses the processor uses for it.
assign_bd_address -offset 0x80000000 -range 4K -target_address_space [get_bd_addr_spaces ps/Data] \
  [get_bd_addr_segs machine/s_axi/*]
foreach {space group low} {machine/m_axi SAXIGP3 HP1_DDR_LOW machine/v_axi SAXIGP5 HP3_DDR_LOW} {
  set space [get_bd_addr_spaces $space]
  assign_bd_address -offset 0x00000000 -range 2G -target_address_space $space [get_bd_addr_segs ps/$group/$low]
  foreach other [get_bd_addr_segs ps/$group/*] {
    if {![string match *$low $other]} { exclude_bd_addr_seg -quiet -target_address_space $space $other }
  }
}
validate_bd_design
save_bd_design

# --------------------------------------------------------------------------- build
add_files -norecurse [make_wrapper -files [get_files board.bd] -top]
set_property top board_wrapper [current_fileset]
update_compile_order -fileset sources_1
set jobs [expr {max(1, int([dict get $s jobs]))}]
# one more try at the slowest paths once everything has its place
set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]

# Everything there is to know about the open design, in one file
proc describe {lines} {
  global out
  set f [open [file join $out build.txt] w]
  puts $f [join $lines \n]
  catch {puts $f "\n[report_utilization -return_string]"}
  catch {puts $f [report_utilization -hierarchical -hierarchical_depth 5 -return_string]}
  catch {puts $f [report_timing -delay_type max -max_paths 10 -nworst 1 -unique_pins -return_string]}
  close $f
}
set title "Vivado [version -short], $part, the whole board, settings: $s"
foreach {run step} {synth_1 {} impl_1 {-to_step write_bitstream}} {
  launch_runs $run {*}$step -jobs $jobs
  wait_on_run $run
  if {[get_property PROGRESS [get_runs $run]] ne "100%"} {
    set stopped [get_property STATUS [get_runs $run]]
    set log [file join [get_property DIRECTORY [get_runs $run]] runme.log]
    set lines [list $title "$run stopped: $stopped"]
    catch {
      set f [open $log]
      foreach line [split [read $f] \n] { if {[string match "ERROR:*" $line]} { lappend lines $line } }
      close $f
    }
    # how full the chip would have been, and with what
    if {$run eq "impl_1"} {
      catch {open_run synth_1}
      if {[dict get $s recipes] && [dict get $s cooks] > 4} { puts "If it didn't fit: cooks 4 makes it smaller." }
    }
    describe $lines
    error "[join [lrange $lines 1 end] \n]\nMore is in [file join $out build.txt] and in $log"
  }
}
open_run impl_1
report_timing_summary -file [file join $out build_timing.txt]
report_utilization -file [file join $out build_size.txt]
file copy -force [file join [get_property DIRECTORY [get_runs impl_1]] board_wrapper.bit] [file join $out sloppy.bit]
write_hw_platform -fixed -include_bit -force -file [file join $out sloppy.xsa]
set slack [expr {min([get_property STATS.WNS [get_runs impl_1]], [get_property STATS.WHS [get_runs impl_1]])}]
set machine [fastest [get_clocks -of_objects [get_pins board_i/machine/aclk]]]
set screen  [fastest [get_clocks -of_objects [get_pins board_i/machine/pclk]]]
set lines [list $title \
  [format "Machine: up to %.1f MHz (runs at %s)" $machine [dict get $s mhz]] \
  [format "Screen:  up to %.1f MHz (needs 74.25)" $screen]]
if {$slack < 0} {
  lappend lines [format "Built, but it is too slow by %.3f ns, so it may draw wrong pixels or hang. Build again with a smaller mhz." [expr {-$slack}]]
  if {$machine < [dict get $s mhz]} { lappend lines "mhz [expr {int($machine) / 5 * 5}] should work." }
} else {
  lappend lines "Built, and every signal arrives in time at [dict get $s mhz] MHz."
}
describe $lines
puts "\n==================================================\n[join $lines \n]"
puts "[file join $out sloppy.bit]\n[file join $out sloppy.xsa]\nDetails: [file join $out build.txt]"
puts "=================================================="
