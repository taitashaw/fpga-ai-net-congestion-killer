// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// axi_lite_if
//
// SystemVerilog interface for a 32-bit AXI-Lite control bus. Address
// width is parameterized; the engine uses ADDR_W = 12 (4 KiB register
// space). Used by axi_lite_regs and the top wrapper.
//
// Phase 1 status: fully implemented.
// -----------------------------------------------------------------------------

`ifndef AXI_LITE_IF_SV
`define AXI_LITE_IF_SV

interface axi_lite_if #(
  parameter int ADDR_W = 12,
  parameter int DATA_W = 32
) (
  input logic aclk,
  input logic aresetn
);

  localparam int STRB_W = DATA_W / 8;

  // Write address channel.
  logic [ADDR_W-1:0] awaddr;
  logic [2:0]        awprot;
  logic              awvalid;
  logic              awready;

  // Write data channel.
  logic [DATA_W-1:0] wdata;
  logic [STRB_W-1:0] wstrb;
  logic              wvalid;
  logic              wready;

  // Write response channel.
  logic [1:0]        bresp;
  logic              bvalid;
  logic              bready;

  // Read address channel.
  logic [ADDR_W-1:0] araddr;
  logic [2:0]        arprot;
  logic              arvalid;
  logic              arready;

  // Read data channel.
  logic [DATA_W-1:0] rdata;
  logic [1:0]        rresp;
  logic              rvalid;
  logic              rready;

  // Host (master) side: issues reads / writes.
  modport master (
    output awaddr,
    output awprot,
    output awvalid,
    input  awready,

    output wdata,
    output wstrb,
    output wvalid,
    input  wready,

    input  bresp,
    input  bvalid,
    output bready,

    output araddr,
    output arprot,
    output arvalid,
    input  arready,

    input  rdata,
    input  rresp,
    input  rvalid,
    output rready,

    input  aclk,
    input  aresetn
  );

  // Slave side: services reads / writes.
  modport slave (
    input  awaddr,
    input  awprot,
    input  awvalid,
    output awready,

    input  wdata,
    input  wstrb,
    input  wvalid,
    output wready,

    output bresp,
    output bvalid,
    input  bready,

    input  araddr,
    input  arprot,
    input  arvalid,
    output arready,

    output rdata,
    output rresp,
    output rvalid,
    input  rready,

    input  aclk,
    input  aresetn
  );

endinterface : axi_lite_if

`endif
