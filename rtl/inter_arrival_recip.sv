// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// inter_arrival_recip
//
// Computes pkt_rate_norm = sat8( (1 << 16) / max(min_inter_arrival, 1) )
// with a fixed 16-cycle latency. Two implementations are selectable by
// the USE_AMD_DIV_IP parameter:
//
//   0 (default for Phase 2 sim): behavioral. Pure SV divider, output
//     pipelined through a 16-deep shift register so simulation timing
//     mirrors the synthesis IP. Sim and synth produce identical values.
//
//   1 (Phase 3 synth): instantiates div_gen_v5_1 with dividend 17,
//     divisor 16, no fractional bits, fully pipelined II=1, latency 16.
//
// The valid signal travels alongside data through the same delay so
// downstream can latch on rising valid.
// -----------------------------------------------------------------------------

`ifndef INTER_ARRIVAL_RECIP_SV
`define INTER_ARRIVAL_RECIP_SV

module inter_arrival_recip #(
  parameter int IA_W            = 16,
  parameter int LATENCY         = 16,
  parameter bit USE_AMD_DIV_IP  = 1'b0
) (
  input  logic               aclk,
  input  logic               aresetn,

  input  logic [IA_W-1:0]    min_inter_arrival_in,
  input  logic               valid_in,

  output logic [7:0]         pkt_rate_norm_out,
  output logic               valid_out
);

  // sat8 helper.
  function automatic logic [7:0] sat8_local(input logic [16:0] x);
    return (x > 17'd255) ? 8'hFF : x[7:0];
  endfunction

  // Behavioral: divide then sat8, then push through a LATENCY-deep
  // shift register. This faithfully models the AMD div_gen_v5_1 IP at
  // the value level; gate-level timing is approximate.
  generate
    if (!USE_AMD_DIV_IP) begin : g_behavioral
      // The 65536 / divisor reciprocal is computed by the fully-pipelined
      // pipe_divu (II=1) rather than a combinational '/'. 65536 = 1<<16 is a
      // 17-bit dividend, so the divider has 17 stages -> the module latency is
      // fixed at 17. The caller's LATENCY parameter must therefore be 17 (the
      // top sets DIVIDER_LATENCY = 17); the value produced is bit-identical to
      // the previous combinational divide.
      // synthesis translate_off
      initial if (LATENCY != 17)
        $error("inter_arrival_recip behavioral path requires LATENCY=17, got %0d", LATENCY);
      // synthesis translate_on
      logic [16:0] divisor;
      assign divisor = (min_inter_arrival_in == '0)
                       ? 17'd1
                       : {1'b0, min_inter_arrival_in};

      logic [16:0] quotient_full;
      logic        quotient_valid;
      logic        unused_pld;

      pipe_divu #(
        .DIVIDEND_W (17),
        .DIVISOR_W  (17),
        .PAYLOAD_W  (1)
      ) u_recip_div (
        .aclk        (aclk),
        .aresetn     (aresetn),
        .in_valid    (valid_in),
        .dividend    (17'd65536),
        .divisor     (divisor),
        .payload_in  (1'b0),
        .out_valid   (quotient_valid),
        .quotient    (quotient_full),
        .payload_out (unused_pld)
      );

      assign pkt_rate_norm_out = sat8_local(quotient_full);
      assign valid_out         = quotient_valid;
    end else begin : g_amd_div
      // Phase 3 instantiation of div_gen_v5_1 goes here. Tie-off in
      // Phase 2 so behavioral elaborates cleanly.
      assign pkt_rate_norm_out = '0;
      assign valid_out         = 1'b0;
      // TODO: Phase 3 — instantiate div_gen_v5_1 IP wrapper.
    end
  endgenerate

endmodule : inter_arrival_recip

`endif
