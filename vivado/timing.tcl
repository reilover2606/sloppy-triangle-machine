# How fast can the machine run on a Kria K26, and how much of it does it take? Builds frame_machine by itself, with nothing around it, and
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
synth_design -top frame_machine -part $part -mode out_of_context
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
# The slowest paths. Many are the same but for one bit, so first a line for each of the 300 slowest, by where they start and end, and then the ten slowest in full
catch {
  set seen [dict create]
  foreach p [get_timing_paths -delay_type max -max_paths 300 -nworst 1] {
    set name "[regsub -all {[0-9]+} [get_property STARTPOINT_PIN $p] #] -> [regsub -all {[0-9]+} [get_property ENDPOINT_PIN $p] #]"
    if {![dict exists $seen $name]} { dict set seen $name 1; puts $f [format "%.3f ns left: %s" [get_property SLACK $p] $name] }
  }
}
puts $f [report_timing -delay_type max -max_paths 10 -nworst 1 -unique_pins -return_string]
close $f
puts "\n==================================================\n[join $lines \n]"
puts "Details: [file join $root build vivado timing.txt]"
puts "=================================================="
