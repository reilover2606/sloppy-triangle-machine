# How fast can the machine run on a Kria K26? Builds sloppy_system by itself, with
# nothing around it, and writes the answer to build/vivado/timing.txt. No board needed.
#
#   vivado -mode batch -source vivado/timing.tcl
#   vivado -mode batch -source vivado/timing.tcl -tclargs mhz 150 texture 0
#
# pipes is how many pixels it works on at once, 1 or 2; 1 is smaller.
# recipes 1 adds the cooks, so that a triangle's color can be a program. cooks is how many,
# 8, 4 or 2; fewer are smaller and slower. How full the chip gets is in
# build/vivado/timing/size.txt, and where each memory went in memories.txt, even if it doesn't fit.
# mhz is the speed to aim for. Vivado stops trying once it gets there, so if the
# answer is above it, aim higher to find the limit.
source [file join [file dirname [file normalize [info script]]] common.tcl]
set s [settings {mhz 150 texture 1 width 1008 height 672 layers 2 pipes 2 recipes 0 cooks 8 jobs 4}]
need_part $part
set out [file join $root build vivado timing]
file mkdir $out
set_param general.maxThreads [expr {min(8, max(1, int([dict get $s jobs])))}]

# The screen's clock is 74.25 MHz. Signals between the two clocks pass through
# registers made for that; they only have to arrive within one clock.
set f [open [file join $out clocks.xdc] w]
puts $f "create_clock -name aclk -period [format %.3f [expr {1000.0 / [dict get $s mhz]}]] \[get_ports aclk\]"
puts $f "create_clock -name pclk -period 13.468 \[get_ports pclk\]"
puts $f "set_max_delay -datapath_only -from \[get_clocks aclk\] -to \[get_clocks pclk\] 6.000"
puts $f "set_max_delay -datapath_only -from \[get_clocks pclk\] -to \[get_clocks aclk\] 6.000"
close $f

create_project -in_memory -part $part
read_verilog [glob [file join $root rtl *.v]]
read_xdc [file join $out clocks.xdc]
synth_design -top sloppy_system -part $part -mode out_of_context \
  -generic WIDTH=[dict get $s width] -generic HEIGHT=[dict get $s height] \
  -generic K=[dict get $s layers] -generic PIPES=[dict get $s pipes] -generic TEXTURE=[dict get $s texture] \
  -generic RECIPES=[dict get $s recipes] \
  -generic COOKS_LOG=[cooks_log $s]
opt_design
report_utilization -file [file join $out size.txt]
catch {report_ram_utilization -file [file join $out memories.txt]}
place_design
phys_opt_design
route_design
write_checkpoint -force [file join $out routed.dcp]

set machine [fastest [get_clocks aclk]]
set screen  [fastest [get_clocks pclk]]
set lines [list \
  "Vivado [version -short], $part, settings: $s" \
  [format "Machine: up to %.1f MHz (aimed for %s)" $machine [dict get $s mhz]] \
  [format "Screen:  up to %.1f MHz (needs 74.25)" $screen]]
if {$machine >= [dict get $s mhz]} { lappend lines "It reached the goal, so the real limit is higher. Try again with a larger mhz." }
set f [open [file join $root build vivado timing.txt] w]
puts $f [join $lines \n]
puts $f "\n[report_utilization -return_string]"
puts $f [report_timing -delay_type max -from [get_clocks aclk] -to [get_clocks aclk] -max_paths 10 -nworst 1 -unique_pins -return_string]
puts $f [report_cdc -return_string]
close $f
puts "\n==================================================\n[join $lines \n]"
puts "Details: [file join $root build vivado timing.txt]"
puts "=================================================="
