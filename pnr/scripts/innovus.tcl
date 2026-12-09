# Place & Route of riscv_core in SKY130 with Cadence Innovus (Legacy UI).
#
# Run through the Makefile (from the repo root):
#   make pnr TECH_LEF=/path/to/sky130_fd_sc_hd.tlef \
#            CELL_LEF=/path/to/sky130_fd_sc_hd.lef \
#            SKY130_LIB=/path/to/sky130_fd_sc_hd__tt_025C_1v80.lib
#
# Optional environment overrides (also settable via Make variables):
#   NETLIST          post-synthesis Verilog netlist
#   SDC              post-synthesis SDC constraints
#   SKY130_LIB_SLOW  slow/SS .lib for setup (defaults to SKY130_LIB)
#   SKY130_LIB_FAST  fast/FF .lib for hold  (defaults to SKY130_LIB)
#   QRC_TECH         QRC techfile (.tch)
#   CAP_TABLE        capTable file (if QRC_TECH is not set)
#   GDS_MAP          GDS layer map file for streamOut
#   CORE_UTIL        target core utilization (default 0.60)
#   ASPECT_RATIO     core H/W aspect ratio    (default 1.0)
#   CORE_MARGIN      core-to-die margin in um (default 10)
#   PWR_NET          power net name           (default VPWR)
#   GND_NET          ground net name          (default VGND)
#   SITE             LEF site name            (auto-detected: unithd)
#
# Outputs go to build/pnr/: db/, reports/, outputs/

proc get_env {name default} {
    if {[info exists ::env($name)] && $::env($name) ne ""} {
        return $::env($name)
    }
    return $default
}

set ROOT         $::env(ROOT)
set DESIGN       riscv_core
set NETLIST      $::env(NETLIST)
set SDC          $::env(SDC)
set TECH_LEF     [get_env TECH_LEF     ""]
set CELL_LEF     $::env(CELL_LEF)
set VIEW_DEF     $ROOT/pnr/scripts/viewDefinition.tcl
set GDS_MAP      [get_env GDS_MAP      ""]
set CORE_UTIL    [get_env CORE_UTIL    0.60]
set ASPECT_RATIO [get_env ASPECT_RATIO 1.0]
set CORE_MARGIN  [get_env CORE_MARGIN  10]
set PWR_NET      [get_env PWR_NET      VPWR]
set GND_NET      [get_env GND_NET      VGND]

file mkdir db reports outputs

# -----------------------------
# Design Initialization
# -----------------------------
set lef_files {}
if {$TECH_LEF ne ""} {
    foreach f $TECH_LEF { lappend lef_files $f }
}
foreach f $CELL_LEF { lappend lef_files $f }

set init_verilog       $NETLIST
set init_design_settop 1
set init_top_cell      $DESIGN
set init_lef_file      $lef_files
set init_mmmc_file     $VIEW_DEF
set init_pwr_net       $PWR_NET
set init_gnd_net       $GND_NET

init_design
setDesignMode -process 130

# -----------------------------
# Detect SKY130 Layers & Site
# -----------------------------
set all_routing [dbGet [dbGet -p head.layers.type routing].name]
set sig_layers {}
foreach lyr $all_routing {
    if {$lyr ne "li1"} {
        lappend sig_layers $lyr
    }
}
if {[llength $sig_layers] < 2} {
    set sig_layers $all_routing
}

set bot_sig [lindex $sig_layers 0]
set top_sig [lindex $sig_layers end]
set pg_h    $top_sig
set pg_v    [lindex $sig_layers end-1]
set pin_h   [expr {[lsearch -exact $sig_layers "met3"] >= 0 ? "met3" : $pg_v}]
set pin_v   [expr {[lsearch -exact $sig_layers "met2"] >= 0 ? "met2" : $bot_sig}]

set all_sites [dbGet head.sites.name]
set default_site [expr {[lsearch -exact $all_sites "unithd"] >= 0 ? "unithd" : [lindex $all_sites 0]}]
set SITE [get_env SITE $default_site]

puts "=== PnR Config: site=$SITE sig_layers=($bot_sig..$top_sig) pg=($pg_h/$pg_v) ==="

# -----------------------------
# Power / Ground Connectivity
# -----------------------------
globalNetConnect $PWR_NET -type pgpin -pin $PWR_NET -inst * -override
globalNetConnect $GND_NET -type pgpin -pin $GND_NET -inst * -override
catch { globalNetConnect $PWR_NET -type pgpin -pin VPB -inst * -override }
catch { globalNetConnect $GND_NET -type pgpin -pin VNB -inst * -override }
globalNetConnect $PWR_NET -type tiehi -inst * -override
globalNetConnect $GND_NET -type tielo -inst * -override

# Prevent optDesign from picking low-power isolation / probe / scan cells
foreach pat {*lpflow* *probe* *sdf*} {
    catch { setDontUse $pat true }
}

# -----------------------------
# Floorplan & Pin Placement
# -----------------------------
floorPlan -site $SITE -r $ASPECT_RATIO $CORE_UTIL $CORE_MARGIN $CORE_MARGIN $CORE_MARGIN $CORE_MARGIN

setPinAssignMode -pinEditInBatch true
editPin -fixOverlap 1 -spreadType SIDE -side LEFT   -layer $pin_h -pin {clk rst}
editPin -fixOverlap 1 -spreadType SIDE -side TOP    -layer $pin_v -pin {imem_addr* imem_rdata*}
editPin -fixOverlap 1 -spreadType SIDE -side BOTTOM -layer $pin_v -pin {dmem_addr* dmem_wdata*}
editPin -fixOverlap 1 -spreadType SIDE -side RIGHT  -layer $pin_h -pin {dmem_re dmem_we* dmem_rdata*}
setPinAssignMode -pinEditInBatch false

# -----------------------------
# Power Grid (Ring + Follow Pins + Stripes + Power Vias)
# -----------------------------
addRing -nets [list $PWR_NET $GND_NET] \
        -type core_rings -follow core \
        -layer [list top $pg_h bottom $pg_h left $pg_v right $pg_v] \
        -width 2.0 -spacing 2.0 -offset 2.0 -center 1

sroute -connect { blockPin padPin padRing corePin floatingStripe } \
       -layerChangeRange [list $bot_sig $top_sig] \
       -blockPinTarget { nearestTarget } \
       -corePinTarget { firstAfterRowEnd } \
       -allowJogging 1 \
       -crossoverViaLayerRange [list $bot_sig $top_sig] \
       -nets [list $PWR_NET $GND_NET] \
       -allowLayerChange 1

addStripe -nets [list $PWR_NET $GND_NET] \
          -layer $pg_v -direction vertical \
          -width 1.0 -spacing 1.0 \
          -set_to_set_distance 40 -start_offset 10 -stop_offset 10

catch { editPowerVia -add_vias 1 -nets [list $PWR_NET $GND_NET] }

# -----------------------------
# Well-Tap Cells (SKY130 latch-up rule)
# -----------------------------
set lib_cells [dbGet head.libCells.name]
set tap_cell ""
foreach cand {sky130_fd_sc_hd__tapvpwrvgnd_1 sky130_fd_sc_hd__tap_2 sky130_fd_sc_hd__tap_1} {
    if {[lsearch -exact $lib_cells $cand] >= 0} {
        set tap_cell $cand
        break
    }
}
if {$tap_cell ne ""} {
    addWellTap -cell $tap_cell -cellInterval 14 -checkerBoard
} else {
    puts "WARNING: No SKY130 well-tap cell found in LEF; skipping addWellTap."
}

saveDesign db/${DESIGN}_floorplan.enc

# -----------------------------
# Placement & Pre-CTS Timing
# -----------------------------
setPlaceMode -fp false
setOptMode -usefulSkew true
place_opt_design
saveDesign db/${DESIGN}_placed.enc

timeDesign -preCTS -outDir reports/preCTS

# -----------------------------
# Clock Tree Synthesis (CCOpt)
# -----------------------------
set clk_bufs {}
set clk_invs {}
foreach c $lib_cells {
    if {[string match "sky130_fd_sc_hd__clkbuf_*" $c]} { lappend clk_bufs $c }
    if {[string match "sky130_fd_sc_hd__clkinv_*" $c]} { lappend clk_invs $c }
}
if {[llength $clk_bufs] > 0} { set_ccopt_property buffer_cells $clk_bufs }
if {[llength $clk_invs] > 0} { set_ccopt_property inverter_cells $clk_invs }
set_ccopt_property target_skew 0.2
set_ccopt_property target_max_trans 0.5

ccopt_design
saveDesign db/${DESIGN}_cts.enc

timeDesign -postCTS       -outDir reports/postCTS
timeDesign -postCTS -hold -outDir reports/postCTS_hold
optDesign  -postCTS -hold

# -----------------------------
# Routing & Post-Route Optimization
# -----------------------------
# Keep regular signal tracks on met1+ so wires do not short li1 shapes inside decap/fill cells
set bot_sig_idx [expr {[lsearch -exact $all_routing $bot_sig] + 1}]
setNanoRouteMode -routeWithTimingDriven true -routeBottomRoutingLayer $bot_sig_idx
if {[lsearch -exact $lib_cells "sky130_fd_sc_hd__diode_2"] >= 0} {
    setNanoRouteMode -drouteFixAntenna true -routeInsertAntennaDiode true -routeAntennaCellName sky130_fd_sc_hd__diode_2
}
routeDesign

setAnalysisMode -analysisType onChipVariation -cppr both
optDesign -postRoute -setup -hold

# -----------------------------
# Filler Cells (largest first) + ECO route cleanup
# -----------------------------
set filler_cells {}
foreach cand {
    sky130_fd_sc_hd__decap_12 sky130_fd_sc_hd__decap_8 sky130_fd_sc_hd__decap_6
    sky130_fd_sc_hd__decap_4  sky130_fd_sc_hd__decap_3
    sky130_fd_sc_hd__fill_8   sky130_fd_sc_hd__fill_4
    sky130_fd_sc_hd__fill_2   sky130_fd_sc_hd__fill_1
} {
    if {[lsearch -exact $lib_cells $cand] >= 0} {
        lappend filler_cells $cand
    }
}
if {[llength $filler_cells] > 0} {
    addFiller -cell $filler_cells -prefix FILLER
    ecoRoute -fix_drc
} else {
    puts "WARNING: No SKY130 filler/decap cells found in LEF; skipping addFiller."
}

# -----------------------------
# Signoff Checks & Outputs
# -----------------------------
verify_drc          -report reports/drc.rpt
verifyConnectivity  -type all -report reports/connectivity.rpt

timeDesign -postRoute       -outDir reports/postRoute
timeDesign -postRoute -hold -outDir reports/postRoute_hold
report_area  > reports/area.rpt
report_power > reports/power.rpt

saveDesign  db/${DESIGN}_routed.enc
saveNetlist outputs/${DESIGN}_pnr.v
saveNetlist -includePowerGround outputs/${DESIGN}_pnr_pg.v
rcOut -spef outputs/${DESIGN}.spef
write_sdf   outputs/${DESIGN}.sdf

if {$GDS_MAP ne ""} {
    streamOut outputs/${DESIGN}.gds -mapFile $GDS_MAP -mode ALL
} elseif {[catch { streamOut outputs/${DESIGN}.gds -mode ALL } gds_err]} {
    puts "WARNING: streamOut skipped ($gds_err); pass GDS_MAP=... if GDS is needed."
}

puts "\n=== Innovus PnR done: outputs in build/pnr/outputs, reports in build/pnr/reports ==="
exit
