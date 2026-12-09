# Logic synthesis of riscv_core in SKY130 with Cadence Genus.
#
# Run through the Makefile (from the repo root):
#   make syn SKY130_LIB=/path/to/sky130_fd_sc_hd__ss_100C_1v60.lib CLK_PERIOD=10
#
# Environment (set by the Makefile):
#   ROOT        repo root
#   SKY130_LIB  standard-cell Liberty file (.lib) — SS corner recommended for setup margin
#   CLK_PERIOD  clock period in ns
#   IO_PCT      fraction of the period budgeted for logic outside the core
#               on every input and output (memories / SRAM macros)
#   SYN_EFFORT  low | medium | high (default: high)
#   TNS_OPTO    true | false (default: true, optimize all violating paths)
#   TECH_LEF    optional technology LEF for physical-aware (PLE) synthesis
#   CELL_LEF    optional standard-cell LEF(s) for physical-aware (PLE) synthesis
#   CAP_TABLE   optional capTable for PLE RC estimation
#   QRC_TECH    optional QRC techfile for PLE RC estimation
#
# Outputs go to build/syn/: reports/, netlist/riscv_core.v, netlist/riscv_core.sdc

proc get_env {name default} {
    if {[info exists ::env($name)] && $::env($name) ne ""} {
        return $::env($name)
    }
    return $default
}

set ROOT       $::env(ROOT)
set LIB        $::env(SKY130_LIB)
set CLK_PERIOD $::env(CLK_PERIOD)
set IO_PCT     $::env(IO_PCT)
set SYN_EFFORT [get_env SYN_EFFORT high]
set TNS_OPTO   [get_env TNS_OPTO   true]
set TECH_LEF   [get_env TECH_LEF   ""]
set CELL_LEF   [get_env CELL_LEF   ""]
set CAP_TABLE  [get_env CAP_TABLE  ""]
set QRC_TECH   [get_env QRC_TECH   ""]
set DESIGN     riscv_core

file mkdir reports netlist

# -----------------------------
# Library & Optional Physical (PLE) Collateral
# -----------------------------
set_db library $LIB

set lef_files {}
if {$TECH_LEF ne ""} {
    foreach f $TECH_LEF { lappend lef_files $f }
}
if {$CELL_LEF ne ""} {
    foreach f $CELL_LEF { lappend lef_files $f }
}
if {[llength $lef_files] > 0} {
    puts "=== Loading LEFs for physical-aware (PLE) synthesis ==="
    set_db lef_library $lef_files
    if {$QRC_TECH ne ""} {
        set_db qrc_tech_file $QRC_TECH
    } elseif {$CAP_TABLE ne ""} {
        set_db cap_table_file $CAP_TABLE
    }
}

# Avoid scan-FF / low-power isolation cells during non-DFT synthesis
foreach pat {*sdf* *lpflow*} {
    set cells [get_db lib_cells $pat]
    if {[llength $cells] > 0} {
        set_db $cells .dont_use true
    }
}

# -----------------------------
# RTL (file list shared with other tools)
# -----------------------------
set rtl_files {}
set fh [open $ROOT/rtl/core/core.f r]
foreach line [split [read $fh] "\n"] {
    set line [string trim $line]
    if {$line eq "" || [string match "//*" $line]} { continue }
    lappend rtl_files $ROOT/$line
}
close $fh

read_hdl $rtl_files
elaborate $DESIGN
check_design -unresolved

# -----------------------------
# Constraints
# -----------------------------
set io_delay [expr {$IO_PCT * $CLK_PERIOD}]

create_clock -name clk -period $CLK_PERIOD [get_ports clk]
set_clock_uncertainty 0.2 [get_clocks clk]
set_clock_transition  0.15 [get_clocks clk]

# Memories sit outside the core: their clock-to-q eats into input paths,
# their setup time into output paths. IO_PCT models that budget.
set in_ports [get_ports {rst imem_rdata* dmem_rdata*}]
set_input_delay  $io_delay -clock clk $in_ports
set_output_delay $io_delay -clock clk [all_outputs]
catch { set_driving_cell -lib_cell sky130_fd_sc_hd__buf_2 -pin X $in_ports }
set_load 0.02 [all_outputs]

# -----------------------------
# Synthesis
# -----------------------------
set_db syn_generic_effort $SYN_EFFORT
set_db syn_map_effort     $SYN_EFFORT
set_db syn_opt_effort     $SYN_EFFORT
set_db tns_opto           $TNS_OPTO

syn_generic
syn_map
syn_opt
if {$SYN_EFFORT eq "high"} {
    syn_opt -incremental
}

# -----------------------------
# Reports & Outputs
# -----------------------------
report_qor                                       > reports/qor.rpt
report_area                                      > reports/area.rpt
report_gates                                     > reports/gates.rpt
report_power                                     > reports/power.rpt
report_timing -max_paths 10                      > reports/timing_worst.rpt
report_timing -from [all_registers] -to [all_registers] -max_paths 10 > reports/timing_reg2reg.rpt
report_timing -from [all_inputs]    -to [all_registers] -max_paths 5  > reports/timing_in2reg.rpt
report_timing -from [all_registers] -to [all_outputs]   -max_paths 5  > reports/timing_reg2out.rpt
report_timing -from [all_inputs]    -to [all_outputs]   -max_paths 5  > reports/timing_in2out.rpt

write_hdl > netlist/$DESIGN.v
write_sdc > netlist/$DESIGN.sdc

puts "\n=== Synthesis done: CLK_PERIOD=$CLK_PERIOD ns, effort=$SYN_EFFORT, PLE=[expr {[llength $lef_files] > 0}] ==="
puts "Reports in build/syn/reports, netlist in build/syn/netlist"
exit
