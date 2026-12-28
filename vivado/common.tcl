# Shared by timing.tcl and build.tcl.
set here [file dirname [file normalize [info script]]]
set root [file dirname $here]
set part xck26-sfvc784-2LV-c

# Settings come in pairs after -tclargs, like: mhz 100 texture 0. Not mhz=100, which
# Windows would split at the equals sign.
proc settings {defaults} {
  global argv
  foreach {name value} $argv {
    if {![dict exists $defaults $name] || ![string is double -strict $value] || $value < 0} {
      error "Don't know what to do with \"$name $value\". The settings are: [dict keys $defaults], written like mhz 100"
    }
    dict set defaults $name $value
  }
  return $defaults
}

proc cooks_log {s} {
  set i [lsearch -exact {2 4 8} [dict get $s cooks]]
  if {$i < 0} { error "There can be 8, 4 or 2 cooks" }
  return [expr {$i + 1}]
}

proc need_part {part} {
  if {[llength [get_parts -quiet $part]] == 0} {
    error "This Vivado doesn't have the Kria's chip ($part). Run \"Add Design Tools or Devices\" from Vivado's\
           Help menu, and tick Zynq UltraScale+ MPSoCs, and Kria SOMs if it is listed."
  }
}

# The fastest clock a placed and routed design allows, from its slowest path.
proc fastest {clock} {
  set path [lindex [get_timing_paths -quiet -delay_type max -from $clock -to $clock -max_paths 1] 0]
  if {$path eq ""} { error "Found no paths on [get_property NAME $clock]" }
  return [expr {1000.0 / ([get_property PERIOD $clock] - [get_property SLACK $path])}]
}
