# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# run_synth.tcl
# Out-of-context synthesis of the top wrapper.

source [file join [file dirname [info script]] create_project.tcl]
source [file join [file dirname [info script]] package_score_ip.tcl]

puts "\[run_synth\] starting synth_design (OOC) for $::TOP"

set generic_args [list \
  USE_HLS_EXPORT=$::PARAM_USE_HLS_EXPORT \
  USE_AMD_DIV_IP=$::PARAM_USE_AMD_DIV_IP \
  SIM_FORCE_TIMESTAMP=$::PARAM_SIM_FORCE_TIMESTAMP \
]

synth_design \
  -top $::TOP \
  -part $::PART \
  -mode out_of_context \
  -flatten_hierarchy rebuilt \
  -generic $generic_args

write_checkpoint -force $::DCP_POST_SYNTH

report_utilization     -file [file join $::REPORT_DIR utilization_post_synth.rpt]
report_timing_summary  -file [file join $::REPORT_DIR timing_post_synth.rpt] \
                        -no_pr_attribute

puts "\[run_synth\] done. checkpoint=$::DCP_POST_SYNTH"
