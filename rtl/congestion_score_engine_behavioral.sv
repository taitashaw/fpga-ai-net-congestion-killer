// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// congestion_score_engine_behavioral
//
// Pure SystemVerilog reference implementation of the congestion score
// formula. Used by tb_top in Phase 2 when USE_HLS_EXPORT=0 on the
// congestion_score_engine wrapper. Bit-exact to the Phase 1 golden
// model's compute_score() function.
//
// Latency: 6 cycles. II=1.
// Stages: S0 input register; S1 multiplies; S2 sum lo; S3 sum hi;
//         S4 shift-and-sat; S5 output register.
// -----------------------------------------------------------------------------

`ifndef CONGESTION_SCORE_ENGINE_BEHAVIORAL_SV
`define CONGESTION_SCORE_ENGINE_BEHAVIORAL_SV

`include "packet_metadata_pkg.sv"

module congestion_score_engine_behavioral
  import packet_metadata_pkg::*;
#(
  parameter int LATENCY = 6
) (
  input  logic                  aclk,
  input  logic                  aresetn,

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

  output logic [SCORE_W-1:0]    score,
  output logic                  valid_out
);

  // S0: input register.
  logic [7:0] s0_byte_rate_norm, s0_pkt_rate_norm, s0_queue_depth;
  logic       s0_ecn_flag, s0_burst_flag, s0_ia_compress_flag;
  logic [7:0] s0_w_byte, s0_w_pkt, s0_w_qd, s0_w_ecn, s0_w_burst, s0_w_ia;
  logic       s0_valid;

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      s0_valid <= 1'b0;
    end else begin
      s0_byte_rate_norm    <= byte_rate_norm;
      s0_pkt_rate_norm     <= pkt_rate_norm;
      s0_queue_depth       <= queue_depth;
      s0_ecn_flag          <= ecn_flag;
      s0_burst_flag        <= burst_flag;
      s0_ia_compress_flag  <= ia_compress_flag;
      s0_w_byte  <= w_byte;
      s0_w_pkt   <= w_pkt;
      s0_w_qd    <= w_qd;
      s0_w_ecn   <= w_ecn;
      s0_w_burst <= w_burst;
      s0_w_ia    <= w_ia;
      s0_valid   <= valid_in;
    end
  end

  // S1: products. Each w[7:0] * input[7:0] (or flag*255/192/128) fits
  // in 16 bits.
  logic [15:0] s1_p_byte, s1_p_pkt, s1_p_qd, s1_p_ecn, s1_p_burst, s1_p_ia;
  logic        s1_valid;

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      s1_valid <= 1'b0;
    end else begin
      s1_p_byte  <= s0_w_byte  * s0_byte_rate_norm;
      s1_p_pkt   <= s0_w_pkt   * s0_pkt_rate_norm;
      s1_p_qd    <= s0_w_qd    * s0_queue_depth;
      s1_p_ecn   <= s0_w_ecn   * (s0_ecn_flag         ? 8'd255 : 8'd0);
      s1_p_burst <= s0_w_burst * (s0_burst_flag       ? 8'd192 : 8'd0);
      s1_p_ia    <= s0_w_ia    * (s0_ia_compress_flag ? 8'd128 : 8'd0);
      s1_valid   <= s0_valid;
    end
  end

  // S2: sum the lower three products.
  logic [17:0] s2_sum_lo;
  logic [15:0] s2_p_ecn, s2_p_burst, s2_p_ia;
  logic        s2_valid;

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      s2_valid <= 1'b0;
    end else begin
      s2_sum_lo  <= s1_p_byte + s1_p_pkt + s1_p_qd;
      s2_p_ecn   <= s1_p_ecn;
      s2_p_burst <= s1_p_burst;
      s2_p_ia    <= s1_p_ia;
      s2_valid   <= s1_valid;
    end
  end

  // S3: full sum.
  logic [19:0] s3_sum_full;
  logic        s3_valid;

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      s3_valid <= 1'b0;
    end else begin
      s3_sum_full <= s2_sum_lo + s2_p_ecn + s2_p_burst + s2_p_ia;
      s3_valid    <= s2_valid;
    end
  end

  // S4: shift right 8 and saturate to 8 bits.
  logic [11:0] s4_shifted;
  logic [7:0]  s4_score;
  logic        s4_valid;

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      s4_valid <= 1'b0;
    end else begin
      s4_shifted <= s3_sum_full[19:8];
      s4_score   <= (s3_sum_full[19:8] > 12'd255) ? 8'hFF : s3_sum_full[15:8];
      s4_valid   <= s3_valid;
    end
  end

  // S5: output register.
  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      valid_out <= 1'b0;
    end else begin
      score     <= s4_score;
      valid_out <= s4_valid;
    end
  end

endmodule : congestion_score_engine_behavioral

`endif
