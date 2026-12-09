# MMMC view definition for Innovus (Legacy UI) — riscv_core on SKY130.
#
# Environment variables (set by Makefile / innovus.tcl):
#   SDC              path to post-synthesis SDC
#   SKY130_LIB       default Liberty (.lib) — used if SLOW/FAST are not set
#   SKY130_LIB_SLOW  optional slow/SS .lib for setup analysis
#   SKY130_LIB_FAST  optional fast/FF .lib for hold analysis
#   QRC_TECH         optional QRC techfile (.tch) for RC extraction
#   CAP_TABLE        optional capTable file (used if QRC_TECH is empty)

set SDC      $::env(SDC)
set LIB_DEF  $::env(SKY130_LIB)
set LIB_SLOW [expr {[info exists ::env(SKY130_LIB_SLOW)] && $::env(SKY130_LIB_SLOW) ne "" ? $::env(SKY130_LIB_SLOW) : $LIB_DEF}]
set LIB_FAST [expr {[info exists ::env(SKY130_LIB_FAST)] && $::env(SKY130_LIB_FAST) ne "" ? $::env(SKY130_LIB_FAST) : $LIB_DEF}]
set QRC_TECH [expr {[info exists ::env(QRC_TECH)]        && $::env(QRC_TECH)        ne "" ? $::env(QRC_TECH)        : ""}]
set CAP_TBL  [expr {[info exists ::env(CAP_TABLE)]       && $::env(CAP_TABLE)       ne "" ? $::env(CAP_TABLE)       : ""}]

# ---- Library sets ----------------------------------------------------------
create_library_set -name lib_max -timing [list $LIB_SLOW]
create_library_set -name lib_min -timing [list $LIB_FAST]

# ---- RC corners ------------------------------------------------------------
set rc_cmd_max [list create_rc_corner -name rc_max]
set rc_cmd_min [list create_rc_corner -name rc_min]
if {$QRC_TECH ne ""} {
    lappend rc_cmd_max -qx_tech_file $QRC_TECH
    lappend rc_cmd_min -qx_tech_file $QRC_TECH
} elseif {$CAP_TBL ne ""} {
    lappend rc_cmd_max -cap_table $CAP_TBL
    lappend rc_cmd_min -cap_table $CAP_TBL
}
eval $rc_cmd_max
eval $rc_cmd_min

# ---- Delay corners ---------------------------------------------------------
create_delay_corner -name dc_max -library_set lib_max -rc_corner rc_max
create_delay_corner -name dc_min -library_set lib_min -rc_corner rc_min

# ---- Constraint modes ------------------------------------------------------
create_constraint_mode -name func_mode -sdc_files [list $SDC]

# ---- Analysis views --------------------------------------------------------
create_analysis_view -name view_setup -constraint_mode func_mode -delay_corner dc_max
create_analysis_view -name view_hold  -constraint_mode func_mode -delay_corner dc_min

set_analysis_view -setup [list view_setup] -hold [list view_hold]
