# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# synth_impl_bitstream_bd.tcl
# Full project-mode run: synth -> opt -> place -> phys_opt -> route ->
# (optional aggressive phys_opt) -> bitstream + .xsa export.

source [file join [file dirname [info script]] setup_env.tcl]

set bd_proj_xpr [file join $::BUILD_DIR bd_proj ai_congestion_bd_proj.xpr]
if {![file exists $bd_proj_xpr]} {
  error "BD project not found — run build_block_design.tcl first"
}

if {[get_projects -quiet] ne ""} { close_project -quiet }
open_project $bd_proj_xpr

# ---------------------------------------------------------------------------
# Resolve top: wrapper of the only block design in the project.
# ---------------------------------------------------------------------------
set bd_files [get_files -filter "FILE_TYPE == \"Block Designs\""]
set bd_path  [lindex $bd_files 0]
set bd_name  [file rootname [file tail $bd_path]]
set top_name "${bd_name}_wrapper"
set_property top $top_name [current_fileset]
puts "\[synth_impl\] top = $top_name"

# ---------------------------------------------------------------------------
# Synthesis (project-managed)
# ---------------------------------------------------------------------------
reset_run synth_1
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property STATUS [get_runs synth_1]] ne "synth_design Complete!"} {
  error "synth_1 did not complete: [get_property STATUS [get_runs synth_1]]"
}

open_run synth_1 -name synth_1
write_checkpoint -force [file join $::BUILD_DIR bd_post_synth.dcp]
report_utilization     -file [file join $::REPORT_DIR bd_synth_utilization.rpt]
report_timing_summary  -file [file join $::REPORT_DIR bd_synth_timing.rpt] -no_pr_attribute

# Sanity gate on post-synth WNS for aclk_data.
set tg [get_timing_paths -max_paths 1 -nworst 1 -setup]
set wns_post_synth "n/a"
if {[llength $tg] > 0} { set wns_post_synth [get_property SLACK [lindex $tg 0]] }
puts "\[synth_impl\] post-synth WNS = $wns_post_synth"
if {$wns_post_synth ne "n/a" && [expr {double($wns_post_synth) < -1.0}]} {
  error "post-synth WNS $wns_post_synth ns is unrecoverable; stop and review."
}

close_design

# ---------------------------------------------------------------------------
# Implementation (project-managed run)
# ---------------------------------------------------------------------------
reset_run impl_1
launch_runs impl_1 -to_step route_design -jobs 4
wait_on_run impl_1
set impl_status [get_property STATUS [get_runs impl_1]]
if {$impl_status ne "route_design Complete!"} {
  error "impl_1 did not complete route: $impl_status"
}

open_run impl_1 -name impl_1
write_checkpoint -force [file join $::BUILD_DIR bd_post_route.dcp]

# Check post-route WNS; if marginal, run aggressive phys_opt.
set tg [get_timing_paths -max_paths 1 -nworst 1 -setup]
set wns_post_route "n/a"
if {[llength $tg] > 0} { set wns_post_route [get_property SLACK [lindex $tg 0]] }
puts "\[synth_impl\] post-route WNS = $wns_post_route"

if {$wns_post_route ne "n/a" && \
    [expr {double($wns_post_route) > -0.200 && double($wns_post_route) < 0.0}]} {
  puts "\[synth_impl\] marginal — running aggressive phys_opt"
  phys_opt_design -directive AggressiveExplore
  set tg2 [get_timing_paths -max_paths 1 -nworst 1 -setup]
  if {[llength $tg2] > 0} { set wns_post_route [get_property SLACK [lindex $tg2 0]] }
  write_checkpoint -force [file join $::BUILD_DIR bd_post_route.dcp]
}

# ---------------------------------------------------------------------------
# Post-route reports
# ---------------------------------------------------------------------------
report_utilization        -file [file join $::REPORT_DIR bd_post_route_utilization.rpt]
report_utilization        -file [file join $::REPORT_DIR bd_post_route_utilization_hier.rpt] -hierarchical
report_timing_summary     -delay_type max -max_paths 25 -nworst 10 \
                          -file [file join $::REPORT_DIR bd_post_route_timing.rpt]
report_methodology        -file [file join $::REPORT_DIR bd_methodology.rpt]
report_drc                -file [file join $::REPORT_DIR bd_drc.rpt]
report_power              -file [file join $::REPORT_DIR bd_power.rpt]

# ---------------------------------------------------------------------------
# Bitstream + XSA
# ---------------------------------------------------------------------------
write_bitstream -force [file join $::BUILD_DIR ${top_name}.bit]

if {[catch {write_hw_platform -fixed -force -file [file join $::BUILD_DIR ${top_name}.xsa]} msg]} {
  puts "\[synth_impl\] note: write_hw_platform skipped ($msg)"
}

puts "\[synth_impl\] done. bitstream = [file join $::BUILD_DIR ${top_name}.bit]"
