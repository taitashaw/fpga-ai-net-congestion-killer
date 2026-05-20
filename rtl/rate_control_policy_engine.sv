// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// rate_control_policy_engine
//
// 1-stage combinational compare + registered output.
// -----------------------------------------------------------------------------

`include "packet_metadata_pkg.sv"

module rate_control_policy_engine
  import packet_metadata_pkg::*;
(
  input  logic                       aclk_data,
  input  logic                       aresetn_data,

  input  logic [SCORE_W-1:0]         score,
  input  logic [7:0]                 queue_id,
  input  logic                       valid_in,

  input  logic [7:0]                 th_mark,
  input  logic [7:0]                 th_rate_limit,
  input  logic [7:0]                 th_drop,

  input  logic [255:0]               pfc_enable_bmp,

  output logic [ACTION_W-1:0]        action_code,
  output logic                       drop_mark,
  output logic                       valid_out,

  output logic [ACTION_BUS_W-1:0]    m_action_axis_tdata,
  output logic                       m_action_axis_tvalid,
  input  logic                       m_action_axis_tready,
  output logic                       m_action_axis_tlast,

  output logic [31:0]                mark_count,
  output logic [31:0]                rate_limit_count,
  output logic [31:0]                drop_count,
  output logic [31:0]                pfc_count,

  input  logic                       clear_stats
);

  // Combinational decode.
  logic [ACTION_W-1:0]  action_comb;
  logic                 drop_mark_comb;
  logic                 pfc_enabled_for_qid;
  logic                 pfc_emit_comb;

  assign pfc_enabled_for_qid = pfc_enable_bmp[queue_id];

  always_comb begin
    if (score >= th_drop) begin
      action_comb     = ACTION_DROP;
      drop_mark_comb  = 1'b1;
    end else if (score >= th_rate_limit) begin
      action_comb     = ACTION_RATE_LIMIT_HINT;
      drop_mark_comb  = 1'b0;
    end else if (score >= th_mark) begin
      action_comb     = ACTION_ECN_MARK;
      drop_mark_comb  = 1'b0;
    end else begin
      action_comb     = ACTION_PASS;
      drop_mark_comb  = 1'b0;
    end
    pfc_emit_comb = (action_comb == ACTION_DROP) && pfc_enabled_for_qid;
  end

  // Registered outputs.
  logic [7:0] qid_r;
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      valid_out             <= 1'b0;
      m_action_axis_tvalid  <= 1'b0;
      m_action_axis_tlast   <= 1'b0;
    end else begin
      action_code <= action_comb;
      drop_mark   <= drop_mark_comb;
      valid_out   <= valid_in;
      qid_r       <= queue_id;
      m_action_axis_tdata  <= {48'h0, queue_id, {2'h0, action_comb}};
      m_action_axis_tvalid <= valid_in && pfc_emit_comb;
      m_action_axis_tlast  <= valid_in && pfc_emit_comb;
    end
  end

  // Saturating global counters.
  function automatic logic [31:0] inc_sat(input logic [31:0] x);
    return (x == 32'hFFFFFFFF) ? x : (x + 32'h1);
  endfunction

  logic [31:0] mark_r, rl_r, drop_r, pfc_r;
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data || clear_stats) begin
      mark_r <= 32'h0;
      rl_r   <= 32'h0;
      drop_r <= 32'h0;
      pfc_r  <= 32'h0;
    end else if (valid_in) begin
      case (action_comb)
        ACTION_ECN_MARK:        mark_r <= inc_sat(mark_r);
        ACTION_RATE_LIMIT_HINT: rl_r   <= inc_sat(rl_r);
        ACTION_DROP:            drop_r <= inc_sat(drop_r);
        default: ;
      endcase
      if (pfc_emit_comb) pfc_r <= inc_sat(pfc_r);
    end
  end
  assign mark_count       = mark_r;
  assign rate_limit_count = rl_r;
  assign drop_count       = drop_r;
  assign pfc_count        = pfc_r;

endmodule : rate_control_policy_engine
