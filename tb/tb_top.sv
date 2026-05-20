// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// tb_top
//
// Self-checking testbench for top_ai_net_congestion_killer.
//
// Plusargs:
//   +pkt_trace=<path>     trace_*.sv_in path (integer-only format)
//   +expected=<path>      expected_*.sv_in path
//   +backpressure=<0-100> percent cycles m_axis_tready stays low
//   +verbose              verbose mismatch dump
//
// The TB drives sim_timestamp_in directly from the trace file, allowing
// back-to-back packet injection without waiting in simulated time.
//
// Pass criterion: every packet's hit_bucket, hit_way, score, and
// action_code match the expected file. Any mismatch increments the
// fail count; at end of simulation, the TB prints
//   smoke      : PASS  (N/N packets, 0 mismatches)
// or
//   smoke      : FAIL  (M/N packets, K mismatches)
// -----------------------------------------------------------------------------

`timescale 1ns / 1ps
`include "packet_metadata_pkg.sv"
`include "tb_pkg.sv"

module tb_top;
  import packet_metadata_pkg::*;
  import tb_pkg::*;

  // ---------------------------------------------------------------------------
  // Clocks (both 400 MHz tied for Phase 2; aclk_axi is a separate name only)
  // ---------------------------------------------------------------------------
  logic aclk = 1'b0;
  initial forever #1.25 aclk = ~aclk;

  logic aresetn_data;
  logic aresetn_axi;

  initial begin
    aresetn_data = 1'b0;
    aresetn_axi  = 1'b0;
    #100;
    aresetn_data = 1'b1;
    aresetn_axi  = 1'b1;
  end

  // ---------------------------------------------------------------------------
  // DUT busses
  // ---------------------------------------------------------------------------
  localparam int DATA_W  = 512;
  localparam int TUSER_W = 32;

  logic [DATA_W-1:0]   s_axis_tdata;
  logic [DATA_W/8-1:0] s_axis_tkeep;
  logic [TUSER_W-1:0]  s_axis_tuser;
  logic                s_axis_tvalid;
  logic                s_axis_tready;
  logic                s_axis_tlast;

  logic [DATA_W-1:0]   m_axis_tdata;
  logic [DATA_W/8-1:0] m_axis_tkeep;
  logic [TUSER_W-1:0]  m_axis_tuser;
  logic                m_axis_tvalid;
  logic                m_axis_tready;
  logic                m_axis_tlast;

  logic [63:0]         m_action_axis_tdata;
  logic                m_action_axis_tvalid;
  logic                m_action_axis_tready;
  logic                m_action_axis_tlast;

  logic [11:0]         s_axil_awaddr;
  logic [2:0]          s_axil_awprot;
  logic                s_axil_awvalid;
  logic                s_axil_awready;
  logic [31:0]         s_axil_wdata;
  logic [3:0]          s_axil_wstrb;
  logic                s_axil_wvalid;
  logic                s_axil_wready;
  logic [1:0]          s_axil_bresp;
  logic                s_axil_bvalid;
  logic                s_axil_bready;
  logic [11:0]         s_axil_araddr;
  logic [2:0]          s_axil_arprot;
  logic                s_axil_arvalid;
  logic                s_axil_arready;
  logic [31:0]         s_axil_rdata;
  logic [1:0]          s_axil_rresp;
  logic                s_axil_rvalid;
  logic                s_axil_rready;

  logic [31:0]         sim_timestamp_in;
  logic [11:0]         burst_flow_bucket;
  logic [1:0]          burst_flow_way;

  // ---------------------------------------------------------------------------
  // DUT
  // ---------------------------------------------------------------------------
  top_ai_net_congestion_killer #(
    .BOARD_PART          ("zcu102"),
    .DATA_W              (DATA_W),
    .TUSER_W             (TUSER_W),
    .USE_HLS_EXPORT      (1'b0),
    .USE_AMD_DIV_IP      (1'b0),
    .SIM_FORCE_TIMESTAMP (1'b1),
    .DIVIDER_LATENCY     (16)
  ) dut (
    .aclk_data            (aclk),
    .aresetn_data         (aresetn_data),
    .aclk_axi             (aclk),
    .aresetn_axi          (aresetn_axi),
    .s_axis_tdata         (s_axis_tdata),
    .s_axis_tkeep         (s_axis_tkeep),
    .s_axis_tuser         (s_axis_tuser),
    .s_axis_tvalid        (s_axis_tvalid),
    .s_axis_tready        (s_axis_tready),
    .s_axis_tlast         (s_axis_tlast),
    .m_axis_tdata         (m_axis_tdata),
    .m_axis_tkeep         (m_axis_tkeep),
    .m_axis_tuser         (m_axis_tuser),
    .m_axis_tvalid        (m_axis_tvalid),
    .m_axis_tready        (m_axis_tready),
    .m_axis_tlast         (m_axis_tlast),
    .m_action_axis_tdata  (m_action_axis_tdata),
    .m_action_axis_tvalid (m_action_axis_tvalid),
    .m_action_axis_tready (m_action_axis_tready),
    .m_action_axis_tlast  (m_action_axis_tlast),
    .s_axil_awaddr        (s_axil_awaddr),
    .s_axil_awprot        (s_axil_awprot),
    .s_axil_awvalid       (s_axil_awvalid),
    .s_axil_awready       (s_axil_awready),
    .s_axil_wdata         (s_axil_wdata),
    .s_axil_wstrb         (s_axil_wstrb),
    .s_axil_wvalid        (s_axil_wvalid),
    .s_axil_wready        (s_axil_wready),
    .s_axil_bresp         (s_axil_bresp),
    .s_axil_bvalid        (s_axil_bvalid),
    .s_axil_bready        (s_axil_bready),
    .s_axil_araddr        (s_axil_araddr),
    .s_axil_arprot        (s_axil_arprot),
    .s_axil_arvalid       (s_axil_arvalid),
    .s_axil_arready       (s_axil_arready),
    .s_axil_rdata         (s_axil_rdata),
    .s_axil_rresp         (s_axil_rresp),
    .s_axil_rvalid        (s_axil_rvalid),
    .s_axil_rready        (s_axil_rready),
    .sim_timestamp_in     (sim_timestamp_in),
    .burst_flow_bucket    (burst_flow_bucket),
    .burst_flow_way       (burst_flow_way)
  );

  // ---------------------------------------------------------------------------
  // Drive backpressure on m_axis (always ready by default, randomized when
  // +backpressure plusarg present).
  // ---------------------------------------------------------------------------
  int          bp_percent = 0;
  bit [31:0]   bp_seed = 32'hDEADBEEF;
  always_ff @(posedge aclk) begin
    if (!aresetn_data) m_axis_tready <= 1'b1;
    else begin
      if (bp_percent == 0) m_axis_tready <= 1'b1;
      else begin
        bit [31:0] r;
        r = $urandom(bp_seed);
        bp_seed = r;
        m_axis_tready <= ((r % 100) >= bp_percent);
      end
    end
  end
  assign m_action_axis_tready = 1'b1;

  // ---------------------------------------------------------------------------
  // AXI-Lite host tasks
  // ---------------------------------------------------------------------------
  initial begin
    s_axil_awvalid = 1'b0;
    s_axil_wvalid  = 1'b0;
    s_axil_bready  = 1'b1;
    s_axil_arvalid = 1'b0;
    s_axil_rready  = 1'b1;
  end

  task automatic axil_write(input logic [11:0] addr, input logic [31:0] data);
    @(posedge aclk);
    s_axil_awaddr  <= addr;
    s_axil_awprot  <= 3'b000;
    s_axil_awvalid <= 1'b1;
    s_axil_wdata   <= data;
    s_axil_wstrb   <= 4'hF;
    s_axil_wvalid  <= 1'b1;
    do @(posedge aclk); while (!(s_axil_awready && s_axil_wready));
    s_axil_awvalid <= 1'b0;
    s_axil_wvalid  <= 1'b0;
    do @(posedge aclk); while (!s_axil_bvalid);
  endtask

  task automatic axil_read(input logic [11:0] addr, output logic [31:0] data);
    @(posedge aclk);
    s_axil_araddr  <= addr;
    s_axil_arprot  <= 3'b000;
    s_axil_arvalid <= 1'b1;
    do @(posedge aclk); while (!s_axil_arready);
    s_axil_arvalid <= 1'b0;
    do @(posedge aclk); while (!s_axil_rvalid);
    data = s_axil_rdata;
  endtask

  // ---------------------------------------------------------------------------
  // Capture queues
  // ---------------------------------------------------------------------------
  observed_row_t observed_rows[$];
  int            sop_seen_count = 0;
  int            score_seen_count = 0;
  int            ft_seen_count = 0;

  // Capture m_axis SOP action code.
  always @(posedge aclk) begin
    if (aresetn_data && m_axis_tvalid && m_axis_tready && m_axis_tuser[0]) begin
      observed_row_t entry;
      entry.pkt_id      = sop_seen_count;
      entry.action_code = m_axis_tuser[7:2];
      entry.pfc_emit    = 0;
      // Will fill hit_bucket / hit_way / score below.
      observed_rows.push_back(entry);
      sop_seen_count++;
    end
  end

  // Capture flow_table outputs.
  int captured_buckets [$];
  int captured_ways    [$];
  always @(posedge aclk) begin
    if (aresetn_data && dut.u_flow_table.entry_valid_out) begin
      captured_buckets.push_back(dut.u_flow_table.hit_bucket_out);
      captured_ways.push_back(dut.u_flow_table.hit_way_out);
      ft_seen_count++;
    end
  end

  // Capture score outputs.
  int captured_scores [$];
  always @(posedge aclk) begin
    if (aresetn_data && dut.u_score.valid_out) begin
      captured_scores.push_back(dut.u_score.score_out);
      score_seen_count++;
    end
  end

  // Capture action PFC stream emissions.
  int pfc_emit_count = 0;
  always @(posedge aclk) begin
    if (aresetn_data && m_action_axis_tvalid && m_action_axis_tready) begin
      pfc_emit_count++;
    end
  end

  // ---------------------------------------------------------------------------
  // Main test sequence
  // ---------------------------------------------------------------------------
  initial begin
    string trace_path, expected_path;
    int    fd_trace, fd_expected;
    trace_row_t tr;
    expected_row_t er;
    logic [31:0] ts_cycles;
    int action_code_int;
    expected_row_t expected_q[$];
    int rc;
    int total = 0;
    int mismatches = 0;
    int bucket_mismatches = 0;
    int way_mismatches = 0;
    int score_mismatches = 0;
    int action_mismatches = 0;
    int verbose = 0;
    string test_name = "test";

    // Defaults so the bus is not X at time 0.
    s_axis_tdata  = '0;
    s_axis_tkeep  = '0;
    s_axis_tuser  = '0;
    s_axis_tvalid = 1'b0;
    s_axis_tlast  = 1'b0;
    sim_timestamp_in = '0;
    burst_flow_bucket = 12'h0;
    burst_flow_way    = 2'h0;

    // Plusargs.
    if (!$value$plusargs("pkt_trace=%s", trace_path)) trace_path = "trace_smoke.sv_in";
    if (!$value$plusargs("expected=%s", expected_path)) expected_path = "expected_smoke.sv_in";
    void'($value$plusargs("backpressure=%d", bp_percent));
    if ($test$plusargs("verbose")) verbose = 1;
    void'($value$plusargs("test_name=%s", test_name));

    $display("[tb_top] starting test=%s trace=%s expected=%s backpressure=%0d%%",
             test_name, trace_path, expected_path, bp_percent);

    // Wait for reset.
    @(posedge aresetn_data);
    repeat (20) @(posedge aclk);

    // Read expected file into queue.
    fd_expected = $fopen(expected_path, "r");
    if (fd_expected == 0) begin
      $display("[tb_top] FAIL: cannot open %s", expected_path);
      $finish;
    end
    while (read_expected_row(fd_expected, er, action_code_int)) begin
      expected_q.push_back(er);
    end
    $fclose(fd_expected);
    $display("[tb_top] loaded %0d expected rows", expected_q.size());

    // Enable engine via AXI-Lite.
    axil_write(12'h00C, 32'h1);
    repeat (5) @(posedge aclk);

    // Drive packets.
    fd_trace = $fopen(trace_path, "r");
    if (fd_trace == 0) begin
      $display("[tb_top] FAIL: cannot open %s", trace_path);
      $finish;
    end

    while (read_trace_row(fd_trace, tr, ts_cycles)) begin
      drive_packet(tr, ts_cycles);
      total++;
    end
    $fclose(fd_trace);

    // Drain pipeline. 64 packet buffer + ~40 cycles pipe.
    repeat (200) @(posedge aclk);
    // Wait for all SOPs to have been emitted at the output.
    while (sop_seen_count < total) @(posedge aclk);
    // Extra drain.
    repeat (50) @(posedge aclk);

    // Compare.
    $display("[tb_top] captured %0d SOPs, %0d ft outputs, %0d scores",
             observed_rows.size(), captured_buckets.size(), captured_scores.size());

    for (int i = 0; i < total; i++) begin
      bit row_mismatch = 1'b0;
      observed_row_t o;
      expected_row_t e;
      e = expected_q[i];
      o = observed_rows[i];
      o.hit_bucket = captured_buckets[i];
      o.hit_way    = captured_ways[i];
      o.score      = captured_scores[i];
      if (o.hit_bucket != e.hit_bucket) begin bucket_mismatches++; row_mismatch = 1'b1; end
      if (o.hit_way    != e.hit_way   ) begin way_mismatches++;    row_mismatch = 1'b1; end
      if (o.score      != e.score     ) begin score_mismatches++;  row_mismatch = 1'b1; end
      if (o.action_code != str_to_action(e.action)) begin action_mismatches++; row_mismatch = 1'b1; end
      if (row_mismatch) begin
        mismatches++;
        if (verbose || mismatches <= 5) begin
          $display("[tb_top] mismatch pkt=%0d: exp(b=%0d w=%0d s=%0d a=%s) got(b=%0d w=%0d s=%0d a=%s)",
                   e.pkt_id, e.hit_bucket, e.hit_way, e.score, e.action,
                   o.hit_bucket, o.hit_way, o.score, action_to_str(o.action_code));
        end
      end
    end

    if (mismatches == 0)
      $display("%s : PASS  (%0d/%0d packets, 0 mismatches)", test_name, total, total);
    else
      $display("%s : FAIL  (%0d/%0d packets, %0d mismatches: b=%0d w=%0d s=%0d a=%0d)",
               test_name, total - mismatches, total, mismatches,
               bucket_mismatches, way_mismatches, score_mismatches, action_mismatches);

    $finish;
  end

  // ---------------------------------------------------------------------------
  // Packet driver. Drives N beats based on length, with proper tkeep/tlast
  // and tuser on SOP. sim_timestamp_in is driven concurrently with the
  // SOP beat.
  // ---------------------------------------------------------------------------
  task automatic drive_packet(input trace_row_t r, input logic [31:0] ts_cycles);
    int          n_beats;
    logic [511:0] beat0;
    logic [63:0]  keep_eop;
    int          b;

    n_beats  = beat_count(r.length);
    beat0    = build_sop_beat(r);
    keep_eop = eop_tkeep(r.length);

    // SOP beat.
    @(posedge aclk);
    sim_timestamp_in <= ts_cycles;
    s_axis_tdata     <= beat0;
    s_axis_tkeep     <= (n_beats == 1) ? keep_eop : 64'hFFFFFFFFFFFFFFFF;
    s_axis_tuser     <= {16'h0, r.qid[7:0], 6'h0, r.ecn[0], 1'b1};   // SOP=1, ECT bit
    s_axis_tvalid    <= 1'b1;
    s_axis_tlast     <= (n_beats == 1) ? 1'b1 : 1'b0;
    do @(posedge aclk); while (!s_axis_tready);

    // Continuation beats.
    for (b = 1; b < n_beats; b++) begin
      s_axis_tdata  <= 512'h0;
      s_axis_tkeep  <= (b == n_beats - 1) ? keep_eop : 64'hFFFFFFFFFFFFFFFF;
      s_axis_tuser  <= '0;
      s_axis_tvalid <= 1'b1;
      s_axis_tlast  <= (b == n_beats - 1);
      do @(posedge aclk); while (!s_axis_tready);
    end

    s_axis_tvalid <= 1'b0;
    s_axis_tlast  <= 1'b0;
  endtask

endmodule : tb_top
