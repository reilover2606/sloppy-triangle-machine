# Puts the design and the program on a KV260, over its USB cable (the micro-USB
# socket), and starts it. Nothing is stored: turning the power off undoes it. Run
# it in the repository's folder:
#
#   xsdb software/kv260/run.tcl
foreach file {build/vivado/sloppy.bit build/board/sloppy.elf build/board/psu_init.tcl} {
  if {![file exists $file]} { error "There is no $file. Run vivado/build.tcl, then software/kv260/program.py, in this folder." }
}
connect
if {[catch {targets -set -nocase -filter {name =~ "PSU"}}]} {
  error "Found no board. Check that it has power, that the USB cable is in, and that no other program is using it."
}
# start over, but wait for us instead of starting what is stored on the board
mwr 0xffca0010 0x0
mwr 0xff5e0200 0x0100
rst -system
after 3000

puts "Loading the design..."
targets -set -nocase -filter {name =~ "PSU"}
fpga -file build/vivado/sloppy.bit
targets -set -nocase -filter {name =~ "APU*"}
configparams force-mem-access 1
source build/board/psu_init.tcl
psu_init
after 1000
psu_ps_pl_isolation_removal
after 1000
psu_ps_pl_reset_config

puts "Loading the program..."
targets -set -nocase -filter {name =~ "*A53*#0"}
rst -processor -clear-registers
dow build/board/sloppy.elf
configparams force-mem-access 0
con
puts "Running. The results are in the serial window (115200 baud)."
disconnect
