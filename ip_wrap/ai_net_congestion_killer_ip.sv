// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// ai_net_congestion_killer_ip.sv
//
// Thin IP-packaging wrapper for top_ai_net_congestion_killer.
//
// Why this file exists:
//   The Vivado IP packager cannot resolve SystemVerilog package
//   localparam references inside port declarations of the RTL top
//   (ACTION_BUS_W, TIMESTAMP_W, BUCKET_IDX_W, WAY_IDX_W). This wrapper
//   re-exposes every production port with literal widths so the
//   packager produces clean port maps.
//
// What it also does:
//   - Ties off the simulation-only ports (sim_timestamp_in,
//     burst_flow_bucket, burst_flow_way) so the IP has no
//     debug-only pins in the integrated system.
//   - Forces the synth-time parameter selection
//     (USE_HLS_EXPORT=0, USE_AMD_DIV_IP=0, SIM_FORCE_TIMESTAMP=0).
//
// This file is NOT a modification of rtl/. It lives in ip_wrap/ and
// is the top of the packaged IP (user.org:user:ai_net_congestion_killer:1.0).
// The underlying top_ai_net_congestion_killer in rtl/ is unchanged.
// -----------------------------------------------------------------------------

`timescale 1ns / 1ps

module ai_net_congestion_killer_ip (
  // --- Clocks and resets
  input  wire         aclk_data,       // 400 MHz datapath
  input  wire         aresetn_data,
  input  wire         aclk_axi,        // 100 MHz AXI-Lite
  input  wire         aresetn_axi,

  // --- Ingress packet AXI4-Stream (512-bit @ aclk_data)
  input  wire [511:0] s_axis_tdata,
  input  wire [63:0]  s_axis_tkeep,
  input  wire [31:0]  s_axis_tuser,
  input  wire         s_axis_tvalid,
  output wire         s_axis_tready,
  input  wire         s_axis_tlast,

  // --- Egress packet AXI4-Stream (512-bit @ aclk_data)
  output wire [511:0] m_axis_tdata,
  output wire [63:0]  m_axis_tkeep,
  output wire [31:0]  m_axis_tuser,
  output wire         m_axis_tvalid,
  input  wire         m_axis_tready,
  output wire         m_axis_tlast,

  // --- Action AXI4-Stream (64-bit @ aclk_data, PFC hints)
  output wire [63:0]  m_action_axis_tdata,
  output wire         m_action_axis_tvalid,
  input  wire         m_action_axis_tready,
  output wire         m_action_axis_tlast,

  // --- AXI-Lite slave (32-bit @ aclk_axi)
  input  wire [11:0]  s_axil_awaddr,
  input  wire [2:0]   s_axil_awprot,
  input  wire         s_axil_awvalid,
  output wire         s_axil_awready,
  input  wire [31:0]  s_axil_wdata,
  input  wire [3:0]   s_axil_wstrb,
  input  wire         s_axil_wvalid,
  output wire         s_axil_wready,
  output wire [1:0]   s_axil_bresp,
  output wire         s_axil_bvalid,
  input  wire         s_axil_bready,
  input  wire [11:0]  s_axil_araddr,
  input  wire [2:0]   s_axil_arprot,
  input  wire         s_axil_arvalid,
  output wire         s_axil_arready,
  output wire [31:0]  s_axil_rdata,
  output wire [1:0]   s_axil_rresp,
  output wire         s_axil_rvalid,
  input  wire         s_axil_rready
);

  top_ai_net_congestion_killer #(
    .BOARD_PART          ("xczu3eg-sbva484-2-e"),
    .DATA_W              (512),
    .TUSER_W             (32),
    .AXIL_ADDR_W         (12),
    .USE_HLS_EXPORT      (1'b0),
    .USE_AMD_DIV_IP      (1'b0),
    .SIM_FORCE_TIMESTAMP (1'b0),
    .DIVIDER_LATENCY     (16)
  ) u_top (
    .aclk_data            (aclk_data),
    .aresetn_data         (aresetn_data),
    .aclk_axi             (aclk_axi),
    .aresetn_axi          (aresetn_axi),

    .s_axis_tdata         (s_axis_tdata),
    .s_axis_tkeep         (s_axis_tkeep),
    .s_axis_tuser         (s_axis_tuser),
    .s_axis_tvalid        (s_axis_tvalid),
    .s_axis_tready        (s_axis_tready),
    .s_axis_tlast         (s_axis_tlast),

    .m_axis_tdata         (m_axis_tdata),
    .m_axis_tkeep         (m_axis_tkeep),
    .m_axis_tuser         (m_axis_tuser),
    .m_axis_tvalid        (m_axis_tvalid),
    .m_axis_tready        (m_axis_tready),
    .m_axis_tlast         (m_axis_tlast),

    .m_action_axis_tdata  (m_action_axis_tdata),
    .m_action_axis_tvalid (m_action_axis_tvalid),
    .m_action_axis_tready (m_action_axis_tready),
    .m_action_axis_tlast  (m_action_axis_tlast),

    .s_axil_awaddr        (s_axil_awaddr),
    .s_axil_awprot        (s_axil_awprot),
    .s_axil_awvalid       (s_axil_awvalid),
    .s_axil_awready       (s_axil_awready),
    .s_axil_wdata         (s_axil_wdata),
    .s_axil_wstrb         (s_axil_wstrb),
    .s_axil_wvalid        (s_axil_wvalid),
    .s_axil_wready        (s_axil_wready),
    .s_axil_bresp         (s_axil_bresp),
    .s_axil_bvalid        (s_axil_bvalid),
    .s_axil_bready        (s_axil_bready),
    .s_axil_araddr        (s_axil_araddr),
    .s_axil_arprot        (s_axil_arprot),
    .s_axil_arvalid       (s_axil_arvalid),
    .s_axil_arready       (s_axil_arready),
    .s_axil_rdata         (s_axil_rdata),
    .s_axil_rresp         (s_axil_rresp),
    .s_axil_rvalid        (s_axil_rvalid),
    .s_axil_rready        (s_axil_rready),

    // --- Tie off simulation-only ports.
    .sim_timestamp_in     (32'h0),
    .burst_flow_bucket    (12'h0),
    .burst_flow_way       (2'h0)
  );

endmodule : ai_net_congestion_killer_ip
