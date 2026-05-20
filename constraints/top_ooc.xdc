# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# top_ooc.xdc — clock + async-group constraints for OOC synthesis.

# --- Clocks -----------------------------------------------------------------
create_clock -period 2.500  -name aclk_data [get_ports aclk_data]   ;# 400 MHz
create_clock -period 10.000 -name aclk_axi  [get_ports aclk_axi]    ;# 100 MHz

# --- Async clock groups (CDC handled in RTL via xpm_cdc_* in Phase 3.5).
# Phase 3 first-pass uses a single tied clock in simulation, but the OOC
# constraint declares the two domains async so the implementation tool
# correctly treats inter-domain paths.
set_clock_groups -name async_data_axi -asynchronous \
  -group [get_clocks aclk_data] \
  -group [get_clocks aclk_axi]

# --- OOC I/O delays. 60%% / 40%% split of the source clock period is the
# standard heuristic for OOC blocks where the integrating context is not
# yet fixed.
set_input_delay  -clock aclk_data -max 1.500 [all_inputs]
set_input_delay  -clock aclk_data -min 0.300 [all_inputs]
set_output_delay -clock aclk_data -max 1.500 [all_outputs]
set_output_delay -clock aclk_data -min 0.300 [all_outputs]

# AXI-Lite I/O follows aclk_axi.
set_input_delay  -clock aclk_axi -max 6.000 \
  [get_ports {s_axil_* aresetn_axi}]
set_input_delay  -clock aclk_axi -min 1.200 \
  [get_ports {s_axil_* aresetn_axi}]
set_output_delay -clock aclk_axi -max 6.000 \
  [get_ports {s_axil_awready s_axil_wready s_axil_bvalid s_axil_bresp \
              s_axil_arready s_axil_rvalid s_axil_rdata s_axil_rresp}]
set_output_delay -clock aclk_axi -min 1.200 \
  [get_ports {s_axil_awready s_axil_wready s_axil_bvalid s_axil_bresp \
              s_axil_arready s_axil_rvalid s_axil_rdata s_axil_rresp}]
