# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# run_impl.tcl
# opt → place → phys_opt → route → (optional post-route phys_opt)

source [file join [file dirname [info script]] setup_env.tcl]

if {![file exists $::DCP_POST_SYNTH]} {
  error "post_synth.dcp not found; run scripts/run_synth.tcl first"
}

open_checkpoint $::DCP_POST_SYNTH

puts "\[run_impl\] opt_design"
opt_design

write_checkpoint -force $::DCP_POST_OPT

puts "\[run_impl\] place_design"
place_design

puts "\[run_impl\] phys_opt_design (pre-route)"
phys_opt_design

write_checkpoint -force $::DCP_POST_PLACE

puts "\[run_impl\] route_design"
route_design

# Re-evaluate WNS; if marginal, run post-route phys_opt to recover.
set tg [get_timing_paths -max_paths 1 -nworst 1 -setup]
set wns_post_route 0.0
if {[llength $tg] > 0} {
  set wns_post_route [get_property SLACK [lindex $tg 0]]
}
puts "\[run_impl\] post-route WNS = $wns_post_route ns"

if {$wns_post_route < 0.150} {
  puts "\[run_impl\] WNS marginal — running post-route phys_opt"
  phys_opt_design -directive AggressiveExplore
  set tg2 [get_timing_paths -max_paths 1 -nworst 1 -setup]
  if {[llength $tg2] > 0} {
    set wns_post_route [get_property SLACK [lindex $tg2 0]]
    puts "\[run_impl\] post-physopt WNS = $wns_post_route ns"
  }
}

write_checkpoint -force $::DCP_POST_ROUTE

puts "\[run_impl\] generating post-route reports"
report_utilization        -file [file join $::REPORT_DIR utilization_post_route.rpt]
report_timing_summary     -delay_type max -max_paths 25 -nworst 10 \
                          -file [file join $::REPORT_DIR timing_post_route.rpt]
report_methodology        -file [file join $::REPORT_DIR methodology_post_route.rpt]
report_drc                -file [file join $::REPORT_DIR drc_post_route.rpt]
report_power              -file [file join $::REPORT_DIR power_post_route.rpt]

puts "\[run_impl\] done. checkpoint=$::DCP_POST_ROUTE"
