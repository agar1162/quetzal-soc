# OpenSTA timing and power analysis of the synthesized netlist.
# `make sta` runs this from build/syn/ after `make syn`, with these
# environment variables set:
#   LIBERTY          standard-cell Liberty file (one corner)
#   MACRO_LIBS       space-separated Liberty files of the SRAM macros
#   NETLIST, TOP     the Yosys netlist and its top module
#   CLOCK_PERIOD_NS  target clock period
#   ACTIVITY         switching activity assumed where nothing is measured
#   ACTIVITY_TCL     optional: measured activity from an RTL simulation
#                    (saif_activity.py output), applied per driving pin
#
# There is no placement, clock tree or wiring here: the clock is ideal and
# wire load is ignored, so timing is optimistic. With ACTIVITY_TCL, power
# uses the toggle rates measured in simulation on almost every flip-flop
# and propagates them through the logic in between; without it, power is
# vectorless (ACTIVITY at every input).

foreach lib [concat [list $::env(LIBERTY)] $::env(MACRO_LIBS)] {
    read_liberty $lib
}
read_verilog $::env(NETLIST)
link_design $::env(TOP)

set period $::env(CLOCK_PERIOD_NS)
create_clock -name clk -period $period [get_ports clk]

# I/O: assume the outside world uses 20% of the cycle on each side.
set io_ports [delete_from_list [all_inputs] [get_ports clk]]
set_input_delay  [expr {0.2 * $period}] -clock clk $io_ports
set_output_delay [expr {0.2 * $period}] -clock clk [all_outputs]
set_driving_cell -lib_cell sky130_fd_sc_hd__buf_2 -pin X $io_ports
set_load 0.01 [all_outputs]

set_power_activity -input -activity $::env(ACTIVITY)
set activity_source vectorless
if {[info exists ::env(ACTIVITY_TCL)] && $::env(ACTIVITY_TCL) ne ""} {
    source $::env(ACTIVITY_TCL)
    set activity_source simulation
}

# --- timing --------------------------------------------------------------
report_checks -path_delay max -fields {fanout cap slew} -digits 3 > timing.rpt
report_checks -path_delay min -digits 3 >> timing.rpt

# Machine-readable summary for perf_report.py.
set f [open sta_metrics.txt w]
puts $f "clock_period_ns $period"
puts $f "activity $::env(ACTIVITY)"
puts $f "activity_source $activity_source"

set setup [find_timing_paths -path_delay max -group_path_count 1]
if {[llength $setup] > 0} {
    set p [lindex $setup 0]
    puts $f "wns_ns [get_property $p slack]"
    puts $f "critical_start [get_full_name [get_property $p startpoint]]"
    puts $f "critical_end [get_full_name [get_property $p endpoint]]"
}
set hold [find_timing_paths -path_delay min -group_path_count 1]
if {[llength $hold] > 0} {
    puts $f "whs_ns [get_property [lindex $hold 0] slack]"
}
close $f

report_tns -digits 3 >> timing.rpt
report_worst_slack -max -digits 3 >> timing.rpt
report_worst_slack -min -digits 3 >> timing.rpt

# --- power ---------------------------------------------------------------
report_power -digits 6 > power.rpt
