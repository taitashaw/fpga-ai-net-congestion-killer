# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# top_timing.xdc — exception constraints (false / multicycle).

# --- Reset deassertion (asynchronous edge, synchronized internally) ---------
# aresetn_data and aresetn_axi assert asynchronously and deassert into the
# domain's synchronous reset chain. The deassert edge is not timing-critical.
set_false_path -from [get_ports aresetn_data]
set_false_path -from [get_ports aresetn_axi]

# --- Reserved-bit / scratch register multicycles ----------------------------
# The simulation-only sim_timestamp_in port is tied off when
# SIM_FORCE_TIMESTAMP=0 (the Phase 3 build), so the port itself is unused.
# Mark it false-path defensively in case the tool retains the port.
set_false_path -from [get_ports sim_timestamp_in*]
set_false_path -from [get_ports burst_flow_bucket*]
set_false_path -from [get_ports burst_flow_way*]
