# How fast can the machine run on a Kria K26, and how much of it does it take? Builds square_machine by itself, with nothing around it, and
# writes the answer to build/vivado/timing.txt. No board needed.
#
#   vivado -mode batch -source vivado/timing.tcl
#   vivado -mode batch -source vivado/timing.tcl -tclargs mhz 200
#
# mhz is the speed to aim for. Vivado stops trying once it gets there, so if the answer is above it, aim higher to find the limit.
source [file join [file dirname [file normalize [info script]]] common.tcl]
set s [settings {mhz 150 jobs 4}]
need_part $part
set out [file join $root build vivado timing]
file mkdir $out
set_param general.maxThreads [expr {min(8, max(1, int([dict get $s jobs])))}]
set f [open [file join $out clocks.xdc] w]
puts $f "create_clock -name clk -period [format %.3f [expr {1000.0 / [dict get $s mhz]}]] \[get_ports clk\]"
close $f

create_project -in_memory -part $part
read_verilog [glob [file join $root rtl *.v]]
read_xdc [file join $out clocks.xdc]
synth_design -top square_machine -part $part -mode out_of_context
opt_design
report_utilization -file [file join $out size.txt]
catch {report_ram_utilization -file [file join $out memories.txt]}
place_design
phys_opt_design
route_design

set machine [fastest [get_clocks clk]]
set lines [list "Vivado [version -short], $part, settings: $s" [format "Machine: up to %.1f MHz (aimed for %s)" $machine [dict get $s mhz]]]
if {$machine >= [dict get $s mhz]} { lappend lines "It reached the goal, so the real limit is higher. Try again with a larger mhz." }
set f [open [file join $root build vivado timing.txt] w]
puts $f [join $lines \n]
puts $f "\n[report_utilization -return_string]"
puts $f [report_timing -delay_type max -max_paths 10 -nworst 1 -unique_pins -return_string]
close $f
puts "\n==================================================\n[join $lines \n]"
puts "Details: [file join $root build vivado timing.txt]"
puts "=================================================="
