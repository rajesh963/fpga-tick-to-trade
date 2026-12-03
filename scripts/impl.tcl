# Out-of-context synthesis, place and route. Run from the build/ directory.
set part [expr {[info exists ::env(PART)] ? $::env(PART) : "xc7a100tcsg324-1"}]
set period [expr {[info exists ::env(PERIOD)] ? $::env(PERIOD) : 8.000}]
read_verilog -sv [glob ../rtl/*.sv]
synth_design -top tick_to_trade -part $part -mode out_of_context
create_clock -name clk -period $period [get_ports clk]
opt_design
place_design
phys_opt_design
route_design
report_timing_summary -file timing.rpt
report_utilization -file util.rpt
set wns [get_property SLACK [get_timing_paths -max_paths 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -hold]]
puts "RESULT part=$part period=$period WNS=$wns WHS=$whs"
