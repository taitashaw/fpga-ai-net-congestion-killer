// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// axis_packet_fifo
//
// Synchronous, simple AXI-Stream FIFO. 64 entries deep by default,
// holding {tdata, tkeep, tuser, tlast}. Used by the top wrapper to
// absorb metadata-pipeline latency without applying backpressure to
// s_axis on every cycle.
//
// The `fill_level` and `wr_full` signals are exposed for wave capture
// in the backpressure screenshot.
// -----------------------------------------------------------------------------

`ifndef AXIS_PACKET_FIFO_SV
`define AXIS_PACKET_FIFO_SV

module axis_packet_fifo #(
  parameter int DATA_W   = 512,
  parameter int TUSER_W  = 32,
  parameter int DEPTH    = 64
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
  output logic                  m_tlast,

  output logic                  wr_full,
  output logic [$clog2(DEPTH+1)-1:0] fill_level
);

  localparam int ADDR_W = $clog2(DEPTH);
  localparam int ENTRY_W = DATA_W + DATA_W/8 + TUSER_W + 1;

  logic [ENTRY_W-1:0] mem [DEPTH-1:0];
  logic [ADDR_W-1:0]  wr_ptr;
  logic [ADDR_W-1:0]  rd_ptr;
  logic [$clog2(DEPTH+1)-1:0] count;

  logic wr_en, rd_en;
  logic empty;

  assign empty   = (count == 0);
  assign wr_full = (count == DEPTH);
  assign fill_level = count;

  assign s_tready = !wr_full;
  assign m_tvalid = !empty;

  assign wr_en = s_tvalid && s_tready;
  assign rd_en = m_tvalid && m_tready;

  logic [ENTRY_W-1:0] wr_entry;
  logic [ENTRY_W-1:0] rd_entry;
  assign wr_entry = {s_tdata, s_tkeep, s_tuser, s_tlast};
  assign rd_entry = mem[rd_ptr];
  assign {m_tdata, m_tkeep, m_tuser, m_tlast} = rd_entry;

  always_ff @(posedge aclk) begin
    if (!aresetn) begin
      wr_ptr <= '0;
      rd_ptr <= '0;
      count  <= '0;
    end else begin
      if (wr_en) begin
        mem[wr_ptr] <= wr_entry;
        wr_ptr <= (wr_ptr == ADDR_W'(DEPTH-1)) ? '0 : (wr_ptr + 1'b1);
      end
      if (rd_en) begin
        rd_ptr <= (rd_ptr == ADDR_W'(DEPTH-1)) ? '0 : (rd_ptr + 1'b1);
      end
      case ({wr_en, rd_en})
        2'b10: count <= count + 1'b1;
        2'b01: count <= count - 1'b1;
        default: ; // unchanged
      endcase
    end
  end

endmodule : axis_packet_fifo

`endif
