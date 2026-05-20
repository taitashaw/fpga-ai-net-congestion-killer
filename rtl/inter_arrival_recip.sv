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
      logic [16:0] divisor;
      logic [16:0] quotient_full;
      logic [7:0]  quotient_sat;

      assign divisor = (min_inter_arrival_in == '0)
                       ? 17'd1
                       : {1'b0, min_inter_arrival_in};

      // Combinational compute. The /-operator on a 17-bit dividend
      // (1<<16) by a 17-bit divisor matches the golden model exactly.
      assign quotient_full = 17'd65536 / divisor;
      assign quotient_sat  = sat8_local(quotient_full);

      // LATENCY-deep shift register for the data and valid.
      logic [7:0] data_pipe [LATENCY-1:0];
      logic       valid_pipe [LATENCY-1:0];

      integer i;
      always_ff @(posedge aclk) begin
        if (!aresetn) begin
          for (i = 0; i < LATENCY; i = i + 1) begin
            data_pipe[i]  <= '0;
            valid_pipe[i] <= 1'b0;
          end
        end else begin
          data_pipe[0]  <= quotient_sat;
          valid_pipe[0] <= valid_in;
          for (i = 1; i < LATENCY; i = i + 1) begin
            data_pipe[i]  <= data_pipe[i-1];
            valid_pipe[i] <= valid_pipe[i-1];
          end
        end
      end

      assign pkt_rate_norm_out = data_pipe[LATENCY-1];
      assign valid_out         = valid_pipe[LATENCY-1];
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
