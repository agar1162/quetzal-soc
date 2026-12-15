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

# I/O is timed against a virtual clock with the same period, assuming the
# outside world uses 20% of the cycle on each side. Keeping it on its own
# clock separates internal (clk -> clk) paths, which set Fmax, from I/O
# paths, whose numbers depend on that 20% guess.
create_clock -name vclk -period $period
set io_ports [delete_from_list [all_inputs] [get_ports clk]]
set_input_delay  [expr {0.2 * $period}] -clock vclk $io_ports
set_output_delay [expr {0.2 * $period}] -clock vclk [all_outputs]
set_driving_cell -lib_cell sky130_fd_sc_hd__buf_2 -pin X $io_ports
set_load 0.01 [all_outputs]

# Reset is synchronous and reaches every flip-flop; in a real layout it gets
# its own buffer tree (and often extra cycles), so it is not a logic path.
set_false_path -from [get_ports rst_n]

set_power_activity -input -activity $::env(ACTIVITY)
set activity_source vectorless
if {[info exists ::env(ACTIVITY_TCL)] && $::env(ACTIVITY_TCL) ne ""} {
    source $::env(ACTIVITY_TCL)
    set activity_source simulation
}

# --- timing --------------------------------------------------------------
proc worst {args} {
    set paths [find_timing_paths {*}$args -group_path_count 1]
    if {[llength $paths] == 0} { return "" }
    return [lindex $paths 0]
}

report_checks -path_delay max -from [get_clocks clk] -to [get_clocks clk] \
    -fields {fanout cap slew} -digits 3 > timing.rpt
report_checks -path_delay max -from [get_clocks vclk] -digits 3 >> timing.rpt
report_checks -path_delay max -to [get_clocks vclk] -digits 3 >> timing.rpt
report_checks -path_delay min -digits 3 >> timing.rpt

# Machine-readable summary for perf_report.py.
set f [open sta_metrics.txt w]
puts $f "clock_period_ns $period"
puts $f "activity $::env(ACTIVITY)"
puts $f "activity_source $activity_source"

set p [worst -path_delay max]
if {$p ne ""} { puts $f "wns_ns [get_property $p slack]" }
set p [worst -path_delay max -from [get_clocks clk] -to [get_clocks clk]]
if {$p ne ""} {
    puts $f "internal_wns_ns [get_property $p slack]"
    puts $f "critical_start [get_full_name [get_property $p startpoint]]"
    puts $f "critical_end [get_full_name [get_property $p endpoint]]"
}
set p [worst -path_delay max -from [get_clocks vclk]]
if {$p ne ""} { puts $f "input_wns_ns [get_property $p slack]" }
set p [worst -path_delay max -to [get_clocks vclk]]
if {$p ne ""} { puts $f "output_wns_ns [get_property $p slack]" }
set p [worst -path_delay min]
if {$p ne ""} { puts $f "whs_ns [get_property $p slack]" }
close $f

report_tns -digits 3 >> timing.rpt
report_worst_slack -max -digits 3 >> timing.rpt
report_worst_slack -min -digits 3 >> timing.rpt

# --- power ---------------------------------------------------------------
report_power -digits 6 > power.rpt
# How much of the design got measured activity (kept for checking; older
# OpenSTA builds lack this command).
catch {report_activity_annotation > activity_annotation.rpt}
