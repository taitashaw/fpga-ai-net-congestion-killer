# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# setup_env.tcl
# Common paths, device, part, and source-file lists for every Phase 3 script.
# Sourced first by every other script (no side effects beyond setting vars).

# --- Repository root: this script lives in <repo>/scripts ---
set ::ROOT [file normalize [file join [file dirname [info script]] ..]]
set ::RTL_DIR    [file join $::ROOT rtl]
set ::TB_DIR     [file join $::ROOT tb]
set ::XDC_DIR    [file join $::ROOT constraints]
set ::REPORT_DIR [file join $::ROOT reports]
set ::BUILD_DIR  [file join $::ROOT build]
file mkdir $::BUILD_DIR
file mkdir $::REPORT_DIR

# --- Target ---
set ::PART        "xczu3eg-sbva484-2-e"
set ::TOP         "top_ai_net_congestion_killer"

# --- Phase 2 verified parameter values for the top wrapper ---
# Phase 3 (this pass): use behavioral score engine + behavioral divider,
# both bit-exact-verified in Phase 2. The HLS-export and div_gen IP
# branches in rtl/congestion_score_engine.sv and rtl/inter_arrival_recip.sv
# are stubbed TODOs and would optimize to constants — see Phase 3 README
# note on the parameter choice.
set ::PARAM_USE_HLS_EXPORT       0
set ::PARAM_USE_AMD_DIV_IP       0
set ::PARAM_SIM_FORCE_TIMESTAMP  0

# --- RTL file list (lexical, package first, top last) ---
set ::RTL_SOURCES [list \
  [file join $::RTL_DIR packet_metadata_pkg.sv] \
  [file join $::RTL_DIR axi_lite_if.sv] \
  [file join $::RTL_DIR axi_stream_if.sv] \
  [file join $::RTL_DIR axis_packet_fifo.sv] \
  [file join $::RTL_DIR axis_pipeline_register.sv] \
  [file join $::RTL_DIR pipe_divu.sv] \
  [file join $::RTL_DIR inter_arrival_recip.sv] \
  [file join $::RTL_DIR packet_metadata_parser.sv] \
  [file join $::RTL_DIR flow_hash_engine.sv] \
  [file join $::RTL_DIR flow_table_stats_engine.sv] \
  [file join $::RTL_DIR microburst_detector.sv] \
  [file join $::RTL_DIR congestion_score_engine_behavioral.sv] \
  [file join $::RTL_DIR congestion_score_engine.sv] \
  [file join $::RTL_DIR rate_control_policy_engine.sv] \
  [file join $::RTL_DIR axi_lite_regs.sv] \
  [file join $::RTL_DIR top_ai_net_congestion_killer.sv] \
]

# --- XDC file list ---
set ::XDC_SOURCES [list \
  [file join $::XDC_DIR top_ooc.xdc] \
  [file join $::XDC_DIR top_timing.xdc] \
]

# --- Checkpoint paths ---
set ::DCP_POST_SYNTH [file join $::BUILD_DIR post_synth.dcp]
set ::DCP_POST_OPT   [file join $::BUILD_DIR post_opt.dcp]
set ::DCP_POST_PLACE [file join $::BUILD_DIR post_place.dcp]
set ::DCP_POST_ROUTE [file join $::BUILD_DIR post_route.dcp]

puts "\[setup_env\] ROOT       = $::ROOT"
puts "\[setup_env\] PART       = $::PART"
puts "\[setup_env\] TOP        = $::TOP"
puts "\[setup_env\] USE_HLS    = $::PARAM_USE_HLS_EXPORT"
puts "\[setup_env\] USE_DIV_IP = $::PARAM_USE_AMD_DIV_IP"
