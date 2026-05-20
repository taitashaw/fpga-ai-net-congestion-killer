// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// axi_stream_if
//
// SystemVerilog interface for the 512-bit AXI4-Stream datapath used by
// every block inside the engine. Parameterized so the same interface
// also serves the 64-bit action stream (m_action_axis_*).
//
// Phase 1 status: fully implemented.
// -----------------------------------------------------------------------------

`ifndef AXI_STREAM_IF_SV
`define AXI_STREAM_IF_SV

interface axi_stream_if #(
  parameter int DATA_W  = 512,
  parameter int TUSER_W = 32
) (
  input logic aclk,
  input logic aresetn
);

  localparam int KEEP_W = DATA_W / 8;

  logic [DATA_W-1:0]   tdata;
  logic [KEEP_W-1:0]   tkeep;
  logic [TUSER_W-1:0]  tuser;
  logic                tvalid;
  logic                tready;
  logic                tlast;

  // Producer-side modport (drives tdata, tvalid, etc.).
  modport master (
    output tdata,
    output tkeep,
    output tuser,
    output tvalid,
    input  tready,
    output tlast,
    input  aclk,
    input  aresetn
  );

  // Consumer-side modport.
  modport slave (
    input  tdata,
    input  tkeep,
    input  tuser,
    input  tvalid,
    output tready,
    input  tlast,
    input  aclk,
    input  aresetn
  );

  // Pure-observer modport, no drive (for assertions / scoreboards).
  modport monitor (
    input tdata,
    input tkeep,
    input tuser,
    input tvalid,
    input tready,
    input tlast,
    input aclk,
    input aresetn
  );

endinterface : axi_stream_if

`endif
