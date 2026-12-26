# Signals between the machine's clock and the screen's pass through registers made
# for that. They only have to arrive within one clock.
set machine_clock [get_clocks -of_objects [get_pins board_i/machine/aclk]]
set screen_clock  [get_clocks -of_objects [get_pins board_i/machine/pclk]]
set_max_delay -datapath_only -from $machine_clock -to $screen_clock 6.000
set_max_delay -datapath_only -from $screen_clock -to $machine_clock 6.000
