// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// microburst_detector
//
// 2-stage pipeline.
//   S0: register inputs, compute burst_ratio_th * ewma_rate_slow.
//   S1: compare ewma_rate_fast to that product, compare min_inter_arrival
//       to ia_compress_th, register outputs.
//
// Bit-exact match: matches the golden_model condition
//   burst_flag = (ewma_rate_fast > burst_ratio_th * ewma_rate_slow)
//                && (ewma_rate_slow > 0)
//   ia_compress_flag = (min_inter_arrival < ia_compress_th)
// -----------------------------------------------------------------------------

`include "packet_metadata_pkg.sv"

module microburst_detector
  import packet_metadata_pkg::*;
(
  input  logic                  aclk_data,
  input  logic                  aresetn_data,

  input  logic [RATE_W-1:0]     ewma_rate_fast,
  input  logic [RATE_W-1:0]     ewma_rate_slow,
  input  logic [IA_W-1:0]       min_inter_arrival,
  input  logic                  valid_in,

  input  logic [3:0]            burst_ratio_th,
  input  logic [IA_W-1:0]       ia_compress_th,

  output logic                  burst_flag,
  output logic                  ia_compress_flag,
  output logic [15:0]           rate_fast_truncated,
  output logic                  valid_out
);

  // S0: register inputs, compute product (ratio * slow).
  logic [RATE_W-1:0]   s0_rate_fast;
  logic [RATE_W-1:0]   s0_rate_slow;
  logic [IA_W-1:0]     s0_min_ia;
  logic [IA_W-1:0]     s0_ia_th;
  logic                s0_valid;
  logic [RATE_W+3:0]   s0_product;

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      s0_valid <= 1'b0;
    end else begin
      s0_rate_fast <= ewma_rate_fast;
      s0_rate_slow <= ewma_rate_slow;
      s0_min_ia    <= min_inter_arrival;
      s0_ia_th     <= ia_compress_th;
      s0_valid     <= valid_in;
      s0_product   <= burst_ratio_th * ewma_rate_slow;
    end
  end

  // S1: compares, outputs.
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      valid_out        <= 1'b0;
      burst_flag       <= 1'b0;
      ia_compress_flag <= 1'b0;
    end else begin
      valid_out           <= s0_valid;
      burst_flag          <= (s0_rate_slow != 0) && ({4'h0, s0_rate_fast} > s0_product);
      ia_compress_flag    <= (s0_min_ia < s0_ia_th);
      rate_fast_truncated <= s0_rate_fast[15:0];
    end
  end

endmodule : microburst_detector
