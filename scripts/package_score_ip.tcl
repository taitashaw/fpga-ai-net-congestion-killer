# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# package_score_ip.tcl
# Register the HLS-exported congestion_score_engine IP into a local Vivado
# IP repository.
#
# Pre-condition: Vitis HLS has been run on hls/run_hls.tcl, producing
#   hls/score_engine_proj/sol1/impl/ip/xilinx_com_hls_*.zip
# (or equivalent export_design output).
#
# This script does NOT modify rtl/. It only adds the IP repo path. The
# wrapper in rtl/congestion_score_engine.sv selects the HLS export when
# USE_HLS_EXPORT=1 (currently 0 for this Phase 3 first-pass — the wrapper
# uses the behavioral SV reference instead).

source [file join [file dirname [info script]] setup_env.tcl]

set hls_export_dir [file join $::ROOT hls score_engine_proj sol1 impl ip]
if {![file isdirectory $hls_export_dir]} {
  puts "\[package_score_ip\] WARNING: HLS export not found at $hls_export_dir"
  puts "\[package_score_ip\] Phase 3 first-pass uses behavioral score engine."
  puts "\[package_score_ip\] To enable USE_HLS_EXPORT=1: cd hls && vitis_hls -f run_hls.tcl"
  return 0
}

set_property ip_repo_paths $hls_export_dir [current_project]
update_ip_catalog -rebuild
puts "\[package_score_ip\] registered HLS IP repo: $hls_export_dir"
