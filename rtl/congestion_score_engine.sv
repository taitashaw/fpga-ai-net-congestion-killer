// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// congestion_score_engine
//
// Wrapper around the score engine. USE_HLS_EXPORT selects between:
//
//   0 (Phase 2 sim, default): instantiate the behavioral SV reference
//     implementation in rtl/congestion_score_engine_behavioral.sv. Pure
//     SV, no IP dependency, 6-cycle latency.
//   1 (Phase 3 synth): instantiate the HLS-exported score_engine_hls
//     module. Stub for Phase 2.
// -----------------------------------------------------------------------------

`include "packet_metadata_pkg.sv"

module congestion_score_engine
  import packet_metadata_pkg::*;
#(
  parameter bit USE_HLS_EXPORT = 1'b0
) (
  input  logic                  aclk_data,
  input  logic                  aresetn_data,

  input  logic [7:0]            byte_rate_norm,
  input  logic [7:0]            pkt_rate_norm,
  input  logic [7:0]            queue_depth,
  input  logic                  ecn_flag,
  input  logic                  burst_flag,
  input  logic                  ia_compress_flag,
  input  logic                  valid_in,

  input  logic [7:0]            w_byte,
  input  logic [7:0]            w_pkt,
  input  logic [7:0]            w_qd,
  input  logic [7:0]            w_ecn,
  input  logic [7:0]            w_burst,
  input  logic [7:0]            w_ia,

  output logic [SCORE_W-1:0]    score_out,
  output logic                  valid_out
);

  generate
    if (!USE_HLS_EXPORT) begin : g_behavioral
      congestion_score_engine_behavioral u_score (
        .aclk             (aclk_data),
        .aresetn          (aresetn_data),
        .byte_rate_norm   (byte_rate_norm),
        .pkt_rate_norm    (pkt_rate_norm),
        .queue_depth      (queue_depth),
        .ecn_flag         (ecn_flag),
        .burst_flag       (burst_flag),
        .ia_compress_flag (ia_compress_flag),
        .valid_in         (valid_in),
        .w_byte           (w_byte),
        .w_pkt            (w_pkt),
        .w_qd             (w_qd),
        .w_ecn            (w_ecn),
        .w_burst          (w_burst),
        .w_ia             (w_ia),
        .score            (score_out),
        .valid_out        (valid_out)
      );
    end else begin : g_hls
      // TODO: Phase 3 — instantiate score_engine_hls (exported from
      // hls/score_engine.cpp via Vitis HLS) as a black box here.
      assign score_out = '0;
      assign valid_out = 1'b0;
    end
  endgenerate

endmodule : congestion_score_engine
