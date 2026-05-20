// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// packet_metadata_parser
//
// Single-cycle Ethernet + IPv4 parser. The first 64-byte beat carries
// the full Ethernet header (14B) + IPv4 header (20B) + L4 header start
// (4..8B) in deterministic byte offsets. We extract the 5-tuple, ECN,
// and total packet length on SOP and emit parsed_meta_t once per packet.
//
// IPv6 detection: ethertype 0x86DD sets is_ipv6=1 in parsed_meta and
// is_tcp_or_udp=0; downstream stages skip flow-table updates on this
// packet path (Phase 3 will add full IPv6 walk).
//
// Egress packet stream is a direct passthrough of s_axis (no in-band
// rewrite). The SOP-beat tuser rewrite for action_code is performed in
// the top wrapper, not here.
// -----------------------------------------------------------------------------

`include "packet_metadata_pkg.sv"

module packet_metadata_parser
  import packet_metadata_pkg::*;
#(
  parameter int DATA_W  = 512,
  parameter int TUSER_W = 32
) (
  input  logic                  aclk_data,
  input  logic                  aresetn_data,

  input  logic [DATA_W-1:0]     s_axis_tdata,
  input  logic [DATA_W/8-1:0]   s_axis_tkeep,
  input  logic [TUSER_W-1:0]    s_axis_tuser,
  input  logic                  s_axis_tvalid,
  output logic                  s_axis_tready,
  input  logic                  s_axis_tlast,

  output logic [DATA_W-1:0]     m_axis_tdata,
  output logic [DATA_W/8-1:0]   m_axis_tkeep,
  output logic [TUSER_W-1:0]    m_axis_tuser,
  output logic                  m_axis_tvalid,
  input  logic                  m_axis_tready,
  output logic                  m_axis_tlast,

  output parsed_meta_t          parsed_meta,
  output logic                  parsed_meta_valid,

  input  logic [TIMESTAMP_W-1:0] timestamp_in,
  output logic                   parse_overflow,
  input  logic                   enable
);

  // Direct passthrough of the packet stream. Backpressure is just a wire.
  assign m_axis_tdata  = s_axis_tdata;
  assign m_axis_tkeep  = s_axis_tkeep;
  assign m_axis_tuser  = s_axis_tuser;
  assign m_axis_tvalid = s_axis_tvalid;
  assign m_axis_tlast  = s_axis_tlast;
  assign s_axis_tready = m_axis_tready & enable;

  // ---------------------------------------------------------------------------
  // SOP detection
  // ---------------------------------------------------------------------------
  logic is_sop_beat;
  assign is_sop_beat = s_axis_tvalid && m_axis_tready && s_axis_tuser[0];

  // Byte-extract helpers (tdata is MSB-first: bit 511 = byte 0's MSB).
  function automatic logic [7:0] byte_at(input logic [DATA_W-1:0] d, input int unsigned idx);
    return d[(DATA_W-1) - 8*idx -: 8];
  endfunction

  function automatic logic [15:0] half_at(input logic [DATA_W-1:0] d, input int unsigned idx);
    return d[(DATA_W-1) - 8*idx -: 16];
  endfunction

  function automatic logic [31:0] word_at(input logic [DATA_W-1:0] d, input int unsigned idx);
    return d[(DATA_W-1) - 8*idx -: 32];
  endfunction

  logic [15:0] ethertype;
  logic [7:0]  ihl_byte;
  logic [7:0]  dscp_ecn_byte;
  logic [15:0] total_length_field;
  logic [7:0]  protocol_byte;
  logic [31:0] src_ip_v4;
  logic [31:0] dst_ip_v4;
  logic [15:0] src_port_field;
  logic [15:0] dst_port_field;
  logic        is_ipv4, is_ipv6_local, is_tcp_or_udp;
  logic        parse_err_this_pkt;

  assign ethertype          = half_at(s_axis_tdata, 12);
  assign ihl_byte           = byte_at(s_axis_tdata, 14);
  assign dscp_ecn_byte      = byte_at(s_axis_tdata, 15);
  assign total_length_field = half_at(s_axis_tdata, 16);
  assign protocol_byte      = byte_at(s_axis_tdata, 23);
  assign src_ip_v4          = word_at(s_axis_tdata, 26);
  assign dst_ip_v4          = word_at(s_axis_tdata, 30);
  assign src_port_field     = half_at(s_axis_tdata, 34);
  assign dst_port_field     = half_at(s_axis_tdata, 36);

  assign is_ipv4       = (ethertype == 16'h0800);
  assign is_ipv6_local = (ethertype == 16'h86DD);
  assign is_tcp_or_udp = is_ipv4 && ((protocol_byte == 8'd6) || (protocol_byte == 8'd17));
  assign parse_err_this_pkt = (is_sop_beat && !is_ipv4 && !is_ipv6_local);

  // ---------------------------------------------------------------------------
  // SOP-cycle decode, registered output.
  // ---------------------------------------------------------------------------
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      parsed_meta       <= '0;
      parsed_meta_valid <= 1'b0;
      parse_overflow    <= 1'b0;
    end else begin
      parsed_meta_valid <= is_sop_beat;
      if (is_sop_beat) begin
        parsed_meta.valid             <= is_ipv4;
        parsed_meta.is_ipv6           <= is_ipv6_local;
        parsed_meta.is_tcp_or_udp     <= is_tcp_or_udp;
        parsed_meta.ecn_in            <= dscp_ecn_byte[1:0];
        parsed_meta.queue_id          <= s_axis_tuser[15:8];
        parsed_meta.src_ip            <= {96'h0, src_ip_v4};
        parsed_meta.dst_ip            <= {96'h0, dst_ip_v4};
        parsed_meta.src_port          <= src_port_field;
        parsed_meta.dst_port          <= dst_port_field;
        parsed_meta.proto             <= protocol_byte;
        parsed_meta.pkt_length_bytes  <= total_length_field + 16'd14;  // IP total + Ethernet header
        parsed_meta.timestamp_cycles  <= timestamp_in;
      end
      if (parse_err_this_pkt) parse_overflow <= 1'b1;
    end
  end

endmodule : packet_metadata_parser
