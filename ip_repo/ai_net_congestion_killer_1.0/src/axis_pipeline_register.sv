// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// axis_pipeline_register
//
// Two-flop AXI-Stream skid buffer. Breaks any combinational path from
// downstream tready to upstream tvalid / tdata, while still permitting
// full-throughput streaming. Holds at most 2 beats internally.
// -----------------------------------------------------------------------------

`ifndef AXIS_PIPELINE_REGISTER_SV
`define AXIS_PIPELINE_REGISTER_SV

module axis_pipeline_register #(
  parameter int DATA_W  = 512,
  parameter int TUSER_W = 32
) (
  input  logic                  aclk,
  input  logic                  aresetn,

  input  logic [DATA_W-1:0]     s_tdata,
  input  logic [DATA_W/8-1:0]   s_tkeep,
  input  logic [TUSER_W-1:0]    s_tuser,
  input  logic                  s_tvalid,
  output logic                  s_tready,
  input  logic                  s_tlast,

  output logic [DATA_W-1:0]     m_tdata,
  output logic [DATA_W/8-1:0]   m_tkeep,
  output logic [TUSER_W-1:0]    m_tuser,
  output logic                  m_tvalid,
  input  logic                  m_tready,
  output logic                  m_tlast
);

  logic [DATA_W-1:0]   skid_tdata;
  logic [DATA_W/8-1:0] skid_tkeep;
  logic [TUSER_W-1:0]  skid_tuser;
  logic                skid_tlast;
  logic                skid_valid;

  logic [DATA_W-1:0]   out_tdata;
  logic [DATA_W/8-1:0] out_tkeep;
  logic [TUSER_W-1:0]  out_tuser;
  logic                out_tlast;
  logic                out_valid;

  assign s_tready = !skid_valid;

  assign m_tdata  = out_tdata;
  assign m_tkeep  = out_tkeep;
  assign m_tuser  = out_tuser;
  assign m_tlast  = out_tlast;
  assign m_tvalid = out_valid;

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      out_valid  <= 1'b0;
      skid_valid <= 1'b0;
    end else begin
      // Output advance.
      if (m_tready || !out_valid) begin
        if (skid_valid) begin
          out_tdata  <= skid_tdata;
          out_tkeep  <= skid_tkeep;
          out_tuser  <= skid_tuser;
          out_tlast  <= skid_tlast;
          out_valid  <= 1'b1;
          skid_valid <= 1'b0;
        end else if (s_tvalid) begin
          out_tdata  <= s_tdata;
          out_tkeep  <= s_tkeep;
          out_tuser  <= s_tuser;
          out_tlast  <= s_tlast;
          out_valid  <= 1'b1;
        end else begin
          out_valid  <= 1'b0;
        end
      end else if (s_tvalid && s_tready) begin
        // Output busy, capture upstream into skid.
        skid_tdata <= s_tdata;
        skid_tkeep <= s_tkeep;
        skid_tuser <= s_tuser;
        skid_tlast <= s_tlast;
        skid_valid <= 1'b1;
      end
    end
  end

endmodule : axis_pipeline_register

`endif
