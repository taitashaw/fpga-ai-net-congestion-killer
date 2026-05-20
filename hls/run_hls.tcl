# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# Vitis HLS run script for the congestion_score_engine IP.
#
# Usage:
#   cd hls && vitis_hls -f run_hls.tcl
#
# Outputs:
#   score_engine_proj/sol1/syn/verilog/*.v   exported Verilog IP
#   score_engine_proj/sol1/sim/report/*.rpt  C-sim report

open_project -reset score_engine_proj

set_top congestion_score_engine
add_files score_engine.cpp
add_files -tb tb_score_engine.cpp

# Target: Zynq UltraScale+ on ZCU102.
open_solution -reset sol1
set_part {xczu9eg-ffvb1156-2-e}
create_clock -period 2.5 -name aclk_data
set_clock_uncertainty 0.4

config_export -format ip_catalog -rtl verilog -display_name "Congestion Score Engine"

# C-sim against test vectors (sets the env var so tb sees them).
set ::env(SCORE_VECTORS) [file normalize "../score_test_vectors.csv"]
csim_design

# C synthesis to RTL.
csynth_design

# Optional co-sim (off by default to keep the run fast).
# cosim_design -trace_level all

# Export IP for Vivado IP catalog use.
export_design -format ip_catalog -version 1.0.0 -display_name "Congestion Score Engine"

exit
