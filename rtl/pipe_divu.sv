// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// pipe_divu
//
// Fully-pipelined (II=1) unsigned integer divider. One restoring-division
// step (one quotient bit) per pipeline stage, so each stage is a single
// DIVISOR_W-wide compare/subtract -- short enough to close at 400 MHz on
// xczu3eg. Latency = DIVIDEND_W cycles. A generic PAYLOAD_W bus travels
// alongside the data so the consumer can realign side-band state with the
// quotient at the output.
//
// quotient = floor(dividend / divisor), bit-exact to the SystemVerilog
// '/' operator on unsigned operands (which is what the golden model uses).
// divisor is assumed non-zero by the caller (the flow table clamps it to
// >= 1 before driving this unit).
// -----------------------------------------------------------------------------

`ifndef PIPE_DIVU_SV
`define PIPE_DIVU_SV

module pipe_divu #(
  parameter int DIVIDEND_W = 28,
  parameter int DIVISOR_W  = 32,
  parameter int PAYLOAD_W  = 1
) (
  input  logic                  aclk,
  input  logic                  aresetn,

  input  logic                  in_valid,
  input  logic [DIVIDEND_W-1:0] dividend,
  input  logic [DIVISOR_W-1:0]  divisor,
  input  logic [PAYLOAD_W-1:0]  payload_in,

  output logic                  out_valid,
  output logic [DIVIDEND_W-1:0] quotient,
  output logic [PAYLOAD_W-1:0]  payload_out
);

  localparam int N = DIVIDEND_W;

  // Per-stage state. Index 0 is the combinational load; 1..N are registered.
  logic [DIVISOR_W:0]    rem  [0:N];   // running remainder (one guard bit)
  logic [DIVIDEND_W-1:0] quot [0:N];   // quotient accumulated so far
  logic [DIVIDEND_W-1:0] divd [0:N];   // dividend bits not yet shifted in (MSB-first)
  logic [DIVISOR_W-1:0]  dvsr [0:N];   // divisor, carried unchanged
  logic                  vld  [0:N];
  logic [PAYLOAD_W-1:0]  pld  [0:N];

  assign rem[0]  = '0;
  assign quot[0] = '0;
  assign divd[0] = dividend;
  assign dvsr[0] = divisor;
  assign vld[0]  = in_valid;
  assign pld[0]  = payload_in;

  genvar i;
  generate
    for (i = 0; i < N; i++) begin : g_stage
      logic [DIVISOR_W:0] rem_shifted;
      logic [DIVISOR_W:0] rem_sub;
      logic               q_bit;

      // Bring in the next (most-significant remaining) dividend bit.
      assign rem_shifted = {rem[i][DIVISOR_W-1:0], divd[i][DIVIDEND_W-1]};
      assign rem_sub     = rem_shifted - {1'b0, dvsr[i]};
      assign q_bit       = (rem_shifted >= {1'b0, dvsr[i]});

      always_ff @(posedge aclk) begin
        if (!aresetn) begin
          vld[i+1] <= 1'b0;
        end else begin
          vld[i+1] <= vld[i];
        end
        rem[i+1]  <= q_bit ? rem_sub : rem_shifted;
        quot[i+1] <= {quot[i][DIVIDEND_W-2:0], q_bit};
        divd[i+1] <= {divd[i][DIVIDEND_W-2:0], 1'b0};
        dvsr[i+1] <= dvsr[i];
        pld[i+1]  <= pld[i];
      end
    end
  endgenerate

  assign out_valid   = vld[N];
  assign quotient    = quot[N];
  assign payload_out = pld[N];

endmodule

`endif
