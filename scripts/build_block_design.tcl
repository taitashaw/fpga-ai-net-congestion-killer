# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# build_block_design.tcl
# PS + DMA + IP + AXIS FIFOs + dwidth converters. Uses
# apply_bd_automation for the PS AXI connections so Vivado handles
# clock/reset/sideband width matching automatically.
#
# No board file installed for Ultra96 / ZU3EG. PS is configured by
# hand with HPM0_FPD + HP0 enabled, PL_CLK0 = 100 MHz, PL_CLK1 = 400
# MHz. DDR is at Vivado defaults — the resulting bitstream is a
# synthesis demonstration; booting on real hardware would need a DDR
# config override matched to the actual board's LPDDR4 chip.

source [file join [file dirname [info script]] create_bd_project.tcl]

set bd_name ai_congestion_bd
create_bd_design $bd_name

# ---------------------------------------------------------------------------
# 1. Zynq UltraScale+ MPSoC PS (manual config; no board preset)
# ---------------------------------------------------------------------------
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:zynq_ultra_ps_e zynq_ps]
set_property -dict [list \
  CONFIG.PSU__USE__M_AXI_GP0           {1} \
  CONFIG.PSU__USE__S_AXI_GP2           {1} \
  CONFIG.PSU__USE__M_AXI_GP1           {0} \
  CONFIG.PSU__USE__M_AXI_GP2           {0} \
  CONFIG.PSU__USE__IRQ0                {1} \
  CONFIG.PSU__FPGA_PL0_ENABLE          {1} \
  CONFIG.PSU__FPGA_PL1_ENABLE          {1} \
  CONFIG.PSU__CRL_APB__PL0_REF_CTRL__FREQMHZ {100} \
  CONFIG.PSU__CRL_APB__PL1_REF_CTRL__FREQMHZ {400} \
  CONFIG.PSU__MAXIGP0__DATA_WIDTH      {32} \
  CONFIG.PSU__SAXIGP2__DATA_WIDTH      {64} \
] $ps

# ---------------------------------------------------------------------------
# 2. AXI DMA (full duplex)
# ---------------------------------------------------------------------------
set dma [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_dma axi_dma]
set_property -dict [list \
  CONFIG.c_include_sg              {0} \
  CONFIG.c_sg_length_width         {16} \
  CONFIG.c_include_mm2s_dre        {0} \
  CONFIG.c_include_s2mm_dre        {0} \
  CONFIG.c_mm2s_burst_size         {16} \
  CONFIG.c_s2mm_burst_size         {16} \
  CONFIG.c_m_axis_mm2s_tdata_width {64} \
  CONFIG.c_s_axis_s2mm_tdata_width {64} \
  CONFIG.c_m_axi_mm2s_data_width   {64} \
  CONFIG.c_m_axi_s2mm_data_width   {64} \
] $dma

# ---------------------------------------------------------------------------
# 3. AXI Stream FIFOs
# ---------------------------------------------------------------------------
set in_fifo  [create_bd_cell -type ip -vlnv xilinx.com:ip:axis_data_fifo in_fifo]
set act_fifo [create_bd_cell -type ip -vlnv xilinx.com:ip:axis_data_fifo act_fifo]
set_property -dict [list CONFIG.FIFO_DEPTH {1024} CONFIG.TDATA_NUM_BYTES {8}]  $in_fifo
set_property -dict [list CONFIG.FIFO_DEPTH {1024} CONFIG.TDATA_NUM_BYTES {8}]  $act_fifo

# ---------------------------------------------------------------------------
# 4. Our IP
# ---------------------------------------------------------------------------
set ckr [create_bd_cell -type ip -vlnv user.org:user:ai_net_congestion_killer:1.0 ai_killer]

# ---------------------------------------------------------------------------
# 5. Width converters (DMA is 64-bit AXIS; IP expects 512-bit)
# ---------------------------------------------------------------------------
set up_conv   [create_bd_cell -type ip -vlnv xilinx.com:ip:axis_dwidth_converter dwidth_up]
set_property -dict [list CONFIG.S_TDATA_NUM_BYTES {8} CONFIG.M_TDATA_NUM_BYTES {64}] $up_conv

set down_conv [create_bd_cell -type ip -vlnv xilinx.com:ip:axis_dwidth_converter dwidth_down]
set_property -dict [list CONFIG.S_TDATA_NUM_BYTES {64} CONFIG.M_TDATA_NUM_BYTES {8}] $down_conv

# ---------------------------------------------------------------------------
# 6. Clocking Wizard — derive clean 100 MHz + 400 MHz from a PS clock.
#    The PS PLL alone gave 96.97 / 355.55 MHz at the requested settings;
#    routing through an MMCM produces the spec'd 100 / 400 MHz exactly.
# ---------------------------------------------------------------------------
set clkw [create_bd_cell -type ip -vlnv xilinx.com:ip:clk_wiz clk_wiz]
# Phase 3b note: PS S_AXI_HP0_FPD is capped at 333 MHz on ZU3EG, so the
# system bitstream runs the entire fabric at 100 MHz. The IP itself
# is designed for 400 MHz (and was verified bit-exact at that rate in
# Phase 1 / 2); a higher-frequency system bitstream would need a wider
# PS HP port option or a deeper CDC FIFO between the 100 MHz HP0 side
# and the 400 MHz IP-internal clock.
set_property -dict [list \
  CONFIG.PRIM_IN_FREQ                 {96.968727} \
  CONFIG.CLKOUT1_REQUESTED_OUT_FREQ   {100.000} \
  CONFIG.CLKOUT2_USED                 {true} \
  CONFIG.CLKOUT2_REQUESTED_OUT_FREQ   {100.000} \
  CONFIG.NUM_OUT_CLKS                 {2} \
  CONFIG.RESET_TYPE                   {ACTIVE_LOW} \
  CONFIG.RESET_PORT                   {resetn} \
] $clkw

# ---------------------------------------------------------------------------
# 7. Reset generators (one per clock domain)
# ---------------------------------------------------------------------------
set rst_axi  [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset rst_axi]
set rst_data [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset rst_data]

# ---------------------------------------------------------------------------
# 8. Clocks
# ---------------------------------------------------------------------------
# PS PL clock feeds the clocking wizard.
connect_bd_net [get_bd_pins $ps/pl_clk0]       [get_bd_pins $clkw/clk_in1]
connect_bd_net [get_bd_pins $ps/pl_resetn0]    [get_bd_pins $clkw/resetn]

# aclk_axi (clkw clk_out1 = 100 MHz)
connect_bd_net [get_bd_pins $clkw/clk_out1]    [get_bd_pins $rst_axi/slowest_sync_clk]
connect_bd_net [get_bd_pins $clkw/locked]      [get_bd_pins $rst_axi/dcm_locked]
connect_bd_net [get_bd_pins $ps/pl_resetn0]    [get_bd_pins $rst_axi/ext_reset_in]
connect_bd_net [get_bd_pins $clkw/clk_out1]    [get_bd_pins $ps/maxihpm0_fpd_aclk]
connect_bd_net [get_bd_pins $clkw/clk_out1]    [get_bd_pins $dma/s_axi_lite_aclk]
connect_bd_net [get_bd_pins $clkw/clk_out1]    [get_bd_pins $ckr/aclk_axi]

# aclk_data (clkw clk_out2 = 400 MHz)
connect_bd_net [get_bd_pins $clkw/clk_out2]    [get_bd_pins $rst_data/slowest_sync_clk]
connect_bd_net [get_bd_pins $clkw/locked]      [get_bd_pins $rst_data/dcm_locked]
connect_bd_net [get_bd_pins $ps/pl_resetn0]    [get_bd_pins $rst_data/ext_reset_in]
connect_bd_net [get_bd_pins $clkw/clk_out2]    [get_bd_pins $ckr/aclk_data]
connect_bd_net [get_bd_pins $clkw/clk_out2]    [get_bd_pins $in_fifo/s_axis_aclk]
connect_bd_net [get_bd_pins $clkw/clk_out2]    [get_bd_pins $act_fifo/s_axis_aclk]
connect_bd_net [get_bd_pins $clkw/clk_out2]    [get_bd_pins $up_conv/aclk]
connect_bd_net [get_bd_pins $clkw/clk_out2]    [get_bd_pins $down_conv/aclk]
connect_bd_net [get_bd_pins $clkw/clk_out2]    [get_bd_pins $dma/m_axi_mm2s_aclk]
connect_bd_net [get_bd_pins $clkw/clk_out2]    [get_bd_pins $dma/m_axi_s2mm_aclk]
connect_bd_net [get_bd_pins $clkw/clk_out2]    [get_bd_pins $ps/saxihp0_fpd_aclk]

# ---------------------------------------------------------------------------
# 8. Resets
# ---------------------------------------------------------------------------
connect_bd_net [get_bd_pins $rst_axi/peripheral_aresetn]  [get_bd_pins $dma/axi_resetn]
connect_bd_net [get_bd_pins $rst_axi/peripheral_aresetn]  [get_bd_pins $ckr/aresetn_axi]

connect_bd_net [get_bd_pins $rst_data/peripheral_aresetn] [get_bd_pins $ckr/aresetn_data]
connect_bd_net [get_bd_pins $rst_data/peripheral_aresetn] [get_bd_pins $in_fifo/s_axis_aresetn]
connect_bd_net [get_bd_pins $rst_data/peripheral_aresetn] [get_bd_pins $act_fifo/s_axis_aresetn]
connect_bd_net [get_bd_pins $rst_data/peripheral_aresetn] [get_bd_pins $up_conv/aresetn]
connect_bd_net [get_bd_pins $rst_data/peripheral_aresetn] [get_bd_pins $down_conv/aresetn]

# ---------------------------------------------------------------------------
# 9. AXI interconnects — created and wired manually so we control all
#    sideband signals and address paths.
# ---------------------------------------------------------------------------
# Control AXI interconnect: PS HPM0_FPD master -> 2 slaves (DMA + IP S_AXIL).
# axi_interconnect (legacy IP) is more forgiving of sideband mismatches
# than the newer SmartConnect for this PS-PL bridge configuration.
set sc_ctrl [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect sc_ctrl]
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {2}] $sc_ctrl
connect_bd_net [get_bd_pins $clkw/clk_out1]            [get_bd_pins $sc_ctrl/ACLK]
connect_bd_net [get_bd_pins $clkw/clk_out1]            [get_bd_pins $sc_ctrl/S00_ACLK]
connect_bd_net [get_bd_pins $clkw/clk_out1]            [get_bd_pins $sc_ctrl/M00_ACLK]
connect_bd_net [get_bd_pins $clkw/clk_out1]            [get_bd_pins $sc_ctrl/M01_ACLK]
connect_bd_net [get_bd_pins $rst_axi/peripheral_aresetn] [get_bd_pins $sc_ctrl/ARESETN]
connect_bd_net [get_bd_pins $rst_axi/peripheral_aresetn] [get_bd_pins $sc_ctrl/S00_ARESETN]
connect_bd_net [get_bd_pins $rst_axi/peripheral_aresetn] [get_bd_pins $sc_ctrl/M00_ARESETN]
connect_bd_net [get_bd_pins $rst_axi/peripheral_aresetn] [get_bd_pins $sc_ctrl/M01_ARESETN]

connect_bd_intf_net [get_bd_intf_pins $ps/M_AXI_HPM0_FPD]   [get_bd_intf_pins $sc_ctrl/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins $sc_ctrl/M00_AXI]     [get_bd_intf_pins $dma/S_AXI_LITE]
connect_bd_intf_net [get_bd_intf_pins $sc_ctrl/M01_AXI]     [get_bd_intf_pins $ckr/s_axil]

# Data AXI interconnect: 2 DMA MM masters -> PS HP0 slave.
set sc_data [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect sc_data]
set_property -dict [list CONFIG.NUM_SI {2} CONFIG.NUM_MI {1}] $sc_data
connect_bd_net [get_bd_pins $clkw/clk_out2]            [get_bd_pins $sc_data/ACLK]
connect_bd_net [get_bd_pins $clkw/clk_out2]            [get_bd_pins $sc_data/S00_ACLK]
connect_bd_net [get_bd_pins $clkw/clk_out2]            [get_bd_pins $sc_data/S01_ACLK]
connect_bd_net [get_bd_pins $clkw/clk_out2]            [get_bd_pins $sc_data/M00_ACLK]
connect_bd_net [get_bd_pins $rst_data/peripheral_aresetn] [get_bd_pins $sc_data/ARESETN]
connect_bd_net [get_bd_pins $rst_data/peripheral_aresetn] [get_bd_pins $sc_data/S00_ARESETN]
connect_bd_net [get_bd_pins $rst_data/peripheral_aresetn] [get_bd_pins $sc_data/S01_ARESETN]
connect_bd_net [get_bd_pins $rst_data/peripheral_aresetn] [get_bd_pins $sc_data/M00_ARESETN]

connect_bd_intf_net [get_bd_intf_pins $dma/M_AXI_MM2S]      [get_bd_intf_pins $sc_data/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins $dma/M_AXI_S2MM]      [get_bd_intf_pins $sc_data/S01_AXI]
connect_bd_intf_net [get_bd_intf_pins $sc_data/M00_AXI]     [get_bd_intf_pins $ps/S_AXI_HP0_FPD]

# Streaming: built by hand (no PS-side bridge needed).
connect_bd_intf_net [get_bd_intf_pins $dma/M_AXIS_MM2S]    [get_bd_intf_pins $in_fifo/S_AXIS]
connect_bd_intf_net [get_bd_intf_pins $in_fifo/M_AXIS]     [get_bd_intf_pins $up_conv/S_AXIS]
connect_bd_intf_net [get_bd_intf_pins $up_conv/M_AXIS]     [get_bd_intf_pins $ckr/s_axis]
connect_bd_intf_net [get_bd_intf_pins $ckr/m_axis]         [get_bd_intf_pins $down_conv/S_AXIS]
connect_bd_intf_net [get_bd_intf_pins $down_conv/M_AXIS]   [get_bd_intf_pins $dma/S_AXIS_S2MM]
connect_bd_intf_net [get_bd_intf_pins $ckr/m_action_axis]  [get_bd_intf_pins $act_fifo/S_AXIS]

# Interrupt
connect_bd_net [get_bd_pins $dma/mm2s_introut] [get_bd_pins $ps/pl_ps_irq0]

# ---------------------------------------------------------------------------
# 10. Address assignment
# ---------------------------------------------------------------------------
assign_bd_address

# ---------------------------------------------------------------------------
# 11. Layout + validation
# ---------------------------------------------------------------------------
regenerate_bd_layout

set bd_dir [file join $::ROOT bd]
file mkdir $bd_dir
save_bd_design

set bd_file [get_files -filter "FILE_TYPE == \"Block Designs\""]
puts "\[build_block_design\] saved BD: $bd_file"

make_wrapper -files [get_files $bd_file] -top -import -force
set wrapper_top [file rootname [file tail $bd_file]]_wrapper
set_property top $wrapper_top [current_fileset]
puts "\[build_block_design\] wrapper top set to $wrapper_top"

set rep [file join $::REPORT_DIR bd_validation.rpt]
set fp [open $rep w]
puts $fp "[clock format [clock seconds]]"
if {[catch {validate_bd_design -force} msg]} {
  puts $fp "validate_bd_design ERRORS:"
  puts $fp $msg
  close $fp
  error "validate_bd_design failed — see $rep"
}
puts $fp "validate_bd_design: OK"
close $fp
puts "\[build_block_design\] validation OK"
