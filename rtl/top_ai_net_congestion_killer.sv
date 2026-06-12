// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// top_ai_net_congestion_killer
//
// Top-level wrapper that wires the metadata-decision pipeline:
//
//   parser -> hash -> flow_table -> microburst -> [delay match] -> score
//                             |                                       |
//                             +---> inter_arrival_recip ---------------+
//                                                                        \
//                                                                         policy
//                                                                          |
//                                                                          v
//                                                                     action_code FIFO
//
// Packet stream: parser passthrough -> axis_packet_fifo (depth 64) ->
// SOP-tuser rewriter that pops action_code per SOP and applies it.
//
// PHASE 2 PARAMETERS:
//   SIM_FORCE_TIMESTAMP=1 — use external sim_timestamp_in port for
//     parser timestamp source (lets TB drive the exact ns_to_cycles
//     value from the trace CSV without waiting in simulated time).
// -----------------------------------------------------------------------------

`include "packet_metadata_pkg.sv"

module top_ai_net_congestion_killer
  import packet_metadata_pkg::*;
#(
  parameter string BOARD_PART          = "zcu102",
  parameter int    DATA_W              = 512,
  parameter int    TUSER_W             = 32,
  parameter int    AXIL_ADDR_W         = 12,
  parameter bit    USE_HLS_EXPORT      = 1'b0,
  parameter bit    USE_AMD_DIV_IP      = 1'b0,
  parameter bit    SIM_FORCE_TIMESTAMP = 1'b0,
  parameter int    DIVIDER_LATENCY     = 17
) (
  input  logic                       aclk_data,
  input  logic                       aresetn_data,
  input  logic                       aclk_axi,
  input  logic                       aresetn_axi,

  input  logic [DATA_W-1:0]          s_axis_tdata,
  input  logic [DATA_W/8-1:0]        s_axis_tkeep,
  input  logic [TUSER_W-1:0]         s_axis_tuser,
  input  logic                       s_axis_tvalid,
  output logic                       s_axis_tready,
  input  logic                       s_axis_tlast,

  output logic [DATA_W-1:0]          m_axis_tdata,
  output logic [DATA_W/8-1:0]        m_axis_tkeep,
  output logic [TUSER_W-1:0]         m_axis_tuser,
  output logic                       m_axis_tvalid,
  input  logic                       m_axis_tready,
  output logic                       m_axis_tlast,

  output logic [ACTION_BUS_W-1:0]    m_action_axis_tdata,
  output logic                       m_action_axis_tvalid,
  input  logic                       m_action_axis_tready,
  output logic                       m_action_axis_tlast,

  input  logic [AXIL_ADDR_W-1:0]     s_axil_awaddr,
  input  logic [2:0]                 s_axil_awprot,
  input  logic                       s_axil_awvalid,
  output logic                       s_axil_awready,

  input  logic [31:0]                s_axil_wdata,
  input  logic [3:0]                 s_axil_wstrb,
  input  logic                       s_axil_wvalid,
  output logic                       s_axil_wready,

  output logic [1:0]                 s_axil_bresp,
  output logic                       s_axil_bvalid,
  input  logic                       s_axil_bready,

  input  logic [AXIL_ADDR_W-1:0]     s_axil_araddr,
  input  logic [2:0]                 s_axil_arprot,
  input  logic                       s_axil_arvalid,
  output logic                       s_axil_arready,

  output logic [31:0]                s_axil_rdata,
  output logic [1:0]                 s_axil_rresp,
  output logic                       s_axil_rvalid,
  input  logic                       s_axil_rready,

  // Sim-only timestamp override.
  input  logic [TIMESTAMP_W-1:0]     sim_timestamp_in,

  // Sim-only debug peek for waves.
  input  logic [BUCKET_IDX_W-1:0]    burst_flow_bucket,
  input  logic [WAY_IDX_W-1:0]       burst_flow_way
);

  // ---------------------------------------------------------------------------
  // Configuration from axi_lite_regs.
  // ---------------------------------------------------------------------------
  logic                       enable_data;
  logic                       clear_stats_data;
  logic                       clear_flow_table_data;
  logic [7:0]                 th_mark, th_rate_limit, th_drop;
  logic [3:0]                 burst_ratio_th;
  logic [IA_W-1:0]            ia_compress_th;
  logic [7:0]                 w_byte, w_pkt, w_qd, w_ecn, w_burst, w_ia;
  logic [TOEPLITZ_KEY_W-1:0]  toeplitz_key;
  logic [255:0]               pfc_enable_bmp;
  logic [BUCKET_IDX_W-1:0]    flow_sel_bucket_idx;
  logic [WAY_IDX_W-1:0]       flow_sel_way_idx;
  logic                       flow_sel_strobe;
  flow_entry_t                flow_sel_entry;
  logic                       flow_sel_entry_valid_strobe;
  logic [31:0]                global_mark_count, global_rl_count, global_drop_count, global_pfc_count;
  logic [31:0]                flow_table_evictions;
  logic                       packet_observed;
  logic [15:0]                packet_length_observed;
  logic                       parser_overflow;

  // ---------------------------------------------------------------------------
  // Timestamp source.
  // ---------------------------------------------------------------------------
  logic [TIMESTAMP_W-1:0] internal_cycle_counter;
  logic [TIMESTAMP_W-1:0] timestamp_source;

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) internal_cycle_counter <= '0;
    else               internal_cycle_counter <= internal_cycle_counter + 1;
  end

  assign timestamp_source = SIM_FORCE_TIMESTAMP ? sim_timestamp_in : internal_cycle_counter;

  // ---------------------------------------------------------------------------
  // Stage 1: parser
  // ---------------------------------------------------------------------------
  logic [DATA_W-1:0]   parser_out_tdata;
  logic [DATA_W/8-1:0] parser_out_tkeep;
  logic [TUSER_W-1:0]  parser_out_tuser;
  logic                parser_out_tvalid;
  logic                parser_out_tready;
  logic                ft_in_stall;
  logic                pktfifo_s_tvalid;
  logic                pktfifo_s_tready;
  // Same-bucket hazard backpressure from the flow table: hold the parser (and
  // therefore the source and the packet-FIFO write) while the flow table cannot
  // accept a new packet. parsed_meta_valid stops within ~2 cycles, draining the
  // hash pipeline into the flow table's input FIFO.
  assign parser_out_tready = pktfifo_s_tready & ~ft_in_stall;
  assign pktfifo_s_tvalid  = parser_out_tvalid & ~ft_in_stall;
  logic                parser_out_tlast;
  parsed_meta_t        parsed_meta;
  logic                parsed_meta_valid;

  packet_metadata_parser #(
    .DATA_W  (DATA_W),
    .TUSER_W (TUSER_W)
  ) u_parser (
    .aclk_data         (aclk_data),
    .aresetn_data      (aresetn_data),
    .s_axis_tdata      (s_axis_tdata),
    .s_axis_tkeep      (s_axis_tkeep),
    .s_axis_tuser      (s_axis_tuser),
    .s_axis_tvalid     (s_axis_tvalid),
    .s_axis_tready     (s_axis_tready),
    .s_axis_tlast      (s_axis_tlast),
    .m_axis_tdata      (parser_out_tdata),
    .m_axis_tkeep      (parser_out_tkeep),
    .m_axis_tuser      (parser_out_tuser),
    .m_axis_tvalid     (parser_out_tvalid),
    .m_axis_tready     (parser_out_tready),
    .m_axis_tlast      (parser_out_tlast),
    .parsed_meta       (parsed_meta),
    .parsed_meta_valid (parsed_meta_valid),
    .timestamp_in      (timestamp_source),
    .parse_overflow    (parser_overflow),
    .enable            (enable_data)
  );

  // ---------------------------------------------------------------------------
  // Stage 2: hash
  // ---------------------------------------------------------------------------
  logic [HASH_W-1:0]       hash_out;
  logic [BUCKET_IDX_W-1:0] bucket_idx;
  logic [WAY_IDX_W-1:0]    way_pref;
  logic [TAG_W-1:0]        tag;
  logic                    hash_valid;
  parsed_meta_t            parsed_meta_after_hash;

  flow_hash_engine u_hash (
    .aclk_data         (aclk_data),
    .aresetn_data      (aresetn_data),
    .parsed_meta       (parsed_meta),
    .parsed_meta_valid (parsed_meta_valid),
    .toeplitz_key      (toeplitz_key),
    .hash_out          (hash_out),
    .bucket_idx        (bucket_idx),
    .way_pref          (way_pref),
    .tag               (tag),
    .hash_valid        (hash_valid),
    .parsed_meta_dly   (parsed_meta_after_hash)
  );

  // ---------------------------------------------------------------------------
  // Stage 3: flow table
  // ---------------------------------------------------------------------------
  flow_entry_t             ft_entry_out;
  logic [BUCKET_IDX_W-1:0] ft_hit_bucket;
  logic [WAY_IDX_W-1:0]    ft_hit_way;
  logic                    ft_entry_valid;
  logic                    ft_hit;
  logic [IA_W-1:0]         ft_inter_arrival_cycles;
  parsed_meta_t            ft_parsed_meta;
  logic [IA_W-1:0]         ft_min_inter_arrival;
  logic                    ft_min_inter_arrival_valid;

  logic [RATE_W-1:0]       burst_flow_ewma_fast;
  logic [RATE_W-1:0]       burst_flow_ewma_slow;

  flow_table_stats_engine u_flow_table (
    .aclk_data                   (aclk_data),
    .aresetn_data                (aresetn_data),
    .bucket_idx                  (bucket_idx),
    .way_pref                    (way_pref),
    .tag                         (tag),
    .hash_valid                  (hash_valid),
    .parsed_meta                 (parsed_meta_after_hash),
    .in_stall                    (ft_in_stall),
    .entry_out                   (ft_entry_out),
    .hit_bucket_out              (ft_hit_bucket),
    .hit_way_out                 (ft_hit_way),
    .entry_valid_out             (ft_entry_valid),
    .hit_out                     (ft_hit),
    .inter_arrival_cycles_out    (ft_inter_arrival_cycles),
    .parsed_meta_dly             (ft_parsed_meta),
    .min_inter_arrival_out       (ft_min_inter_arrival),
    .min_inter_arrival_valid_out (ft_min_inter_arrival_valid),
    .clear_flow_table            (clear_flow_table_data),
    .enable                      (enable_data),
    .eviction_count              (flow_table_evictions),
    .sel_bucket_idx              (flow_sel_bucket_idx),
    .sel_way_idx                 (flow_sel_way_idx),
    .sel_strobe                  (flow_sel_strobe),
    .sel_entry                   (flow_sel_entry),
    .sel_entry_valid_strobe      (flow_sel_entry_valid_strobe),
    .burst_flow_bucket           (burst_flow_bucket),
    .burst_flow_way              (burst_flow_way),
    .burst_flow_ewma_fast        (burst_flow_ewma_fast),
    .burst_flow_ewma_slow        (burst_flow_ewma_slow)
  );

  // ---------------------------------------------------------------------------
  // Stage 4: microburst detector (2 cycles)
  // ---------------------------------------------------------------------------
  logic        mb_burst_flag;
  logic        mb_ia_compress_flag;
  logic [15:0] mb_rate_fast_truncated;
  logic        mb_valid;

  microburst_detector u_microburst (
    .aclk_data           (aclk_data),
    .aresetn_data        (aresetn_data),
    .ewma_rate_fast      (ft_entry_out.ewma_rate_fast),
    .ewma_rate_slow      (ft_entry_out.ewma_rate_slow),
    .min_inter_arrival   (ft_entry_out.min_inter_arrival),
    .valid_in            (ft_entry_valid),
    .burst_ratio_th      (burst_ratio_th),
    .ia_compress_th      (ia_compress_th),
    .burst_flag          (mb_burst_flag),
    .ia_compress_flag    (mb_ia_compress_flag),
    .rate_fast_truncated (mb_rate_fast_truncated),
    .valid_out           (mb_valid)
  );

  // ---------------------------------------------------------------------------
  // Parallel: inter_arrival_recip (16-cycle pipelined divider)
  // ---------------------------------------------------------------------------
  logic [7:0] div_pkt_rate_norm;
  logic       div_valid;

  inter_arrival_recip #(
    .IA_W            (IA_W),
    .LATENCY         (DIVIDER_LATENCY),
    .USE_AMD_DIV_IP  (USE_AMD_DIV_IP)
  ) u_inter_arrival_recip (
    .aclk                   (aclk_data),
    .aresetn                (aresetn_data),
    .min_inter_arrival_in   (ft_entry_out.min_inter_arrival),
    .valid_in               (ft_entry_valid),
    .pkt_rate_norm_out      (div_pkt_rate_norm),
    .valid_out              (div_valid)
  );

  // ---------------------------------------------------------------------------
  // Delay matching for the score-engine input. All inputs must arrive
  // at the same cycle.
  //
  // After ft_entry_valid pulses (cycle T_ft):
  //   divider valid_out:        T_ft + LATENCY        (= T_ft + 16)
  //   microburst valid_out:     T_ft + 2 (2-stage)
  //   ft_entry_out fields:      T_ft (same cycle)
  //
  // To align with the divider, we delay the ft-direct fields by 16
  // cycles (FT_DELAY) and the microburst outputs by 14 cycles
  // (MB_DELAY). Both end at T_ft + 16.
  // ---------------------------------------------------------------------------
  localparam int FT_DELAY = DIVIDER_LATENCY;        // 17
  localparam int MB_DELAY = DIVIDER_LATENCY - 2;    // 15

  logic                            mb_burst_flag_pipe        [MB_DELAY-1:0];
  logic                            mb_ia_compress_flag_pipe  [MB_DELAY-1:0];
  logic [15:0]                     mb_rate_fast_pipe         [MB_DELAY-1:0];
  logic                            mb_valid_pipe             [MB_DELAY-1:0];

  logic [7:0]                      byte_rate_norm_pipe       [FT_DELAY-1:0];
  logic                            ecn_flag_pipe             [FT_DELAY-1:0];
  logic [7:0]                      qid_pipe                  [FT_DELAY-1:0];
  parsed_meta_t                    parsed_meta_pipe          [FT_DELAY-1:0];

  // byte_rate_norm = sat8(ewma_rate_fast >> 10), as in golden_model.
  logic [7:0]  byte_rate_norm_s2;
  logic [13:0] byte_rate_norm_shifted;
  assign byte_rate_norm_shifted = ft_entry_out.ewma_rate_fast >> 10;
  assign byte_rate_norm_s2      = (byte_rate_norm_shifted > 14'd255)
                                  ? 8'hFF : byte_rate_norm_shifted[7:0];

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      for (int i = 0; i < MB_DELAY; i++) begin
        mb_burst_flag_pipe[i]       <= 1'b0;
        mb_ia_compress_flag_pipe[i] <= 1'b0;
        mb_rate_fast_pipe[i]        <= '0;
        mb_valid_pipe[i]            <= 1'b0;
      end
      for (int i = 0; i < FT_DELAY; i++) begin
        byte_rate_norm_pipe[i]      <= '0;
        ecn_flag_pipe[i]            <= 1'b0;
        qid_pipe[i]                 <= '0;
        parsed_meta_pipe[i]         <= '0;
      end
    end else begin
      mb_burst_flag_pipe[0]       <= mb_burst_flag;
      mb_ia_compress_flag_pipe[0] <= mb_ia_compress_flag;
      mb_rate_fast_pipe[0]        <= mb_rate_fast_truncated;
      mb_valid_pipe[0]            <= mb_valid;
      for (int i = 1; i < MB_DELAY; i++) begin
        mb_burst_flag_pipe[i]       <= mb_burst_flag_pipe[i-1];
        mb_ia_compress_flag_pipe[i] <= mb_ia_compress_flag_pipe[i-1];
        mb_rate_fast_pipe[i]        <= mb_rate_fast_pipe[i-1];
        mb_valid_pipe[i]            <= mb_valid_pipe[i-1];
      end

      byte_rate_norm_pipe[0]      <= byte_rate_norm_s2;
      ecn_flag_pipe[0]            <= (ft_parsed_meta.ecn_in != 2'h0);
      qid_pipe[0]                 <= ft_parsed_meta.queue_id;
      parsed_meta_pipe[0]         <= ft_parsed_meta;
      for (int i = 1; i < FT_DELAY; i++) begin
        byte_rate_norm_pipe[i]      <= byte_rate_norm_pipe[i-1];
        ecn_flag_pipe[i]            <= ecn_flag_pipe[i-1];
        qid_pipe[i]                 <= qid_pipe[i-1];
        parsed_meta_pipe[i]         <= parsed_meta_pipe[i-1];
      end
    end
  end

  logic        score_in_valid;
  logic        score_in_burst_flag;
  logic        score_in_ia_compress;
  logic [7:0]  score_in_byte_rate_norm;
  logic [7:0]  score_in_pkt_rate_norm;
  logic        score_in_ecn_flag;
  logic [7:0]  score_in_qid;
  parsed_meta_t score_in_parsed_meta;

  assign score_in_valid            = mb_valid_pipe[MB_DELAY-1] & div_valid;
  assign score_in_burst_flag       = mb_burst_flag_pipe[MB_DELAY-1];
  assign score_in_ia_compress      = mb_ia_compress_flag_pipe[MB_DELAY-1];
  assign score_in_byte_rate_norm   = byte_rate_norm_pipe[FT_DELAY-1];
  assign score_in_pkt_rate_norm    = div_pkt_rate_norm;
  assign score_in_ecn_flag         = ecn_flag_pipe[FT_DELAY-1];
  assign score_in_qid              = qid_pipe[FT_DELAY-1];
  assign score_in_parsed_meta      = parsed_meta_pipe[FT_DELAY-1];

  // ---------------------------------------------------------------------------
  // Stage 5: score engine (6 cycles)
  // ---------------------------------------------------------------------------
  logic [SCORE_W-1:0] score_out;
  logic               score_valid;

  congestion_score_engine #(.USE_HLS_EXPORT(USE_HLS_EXPORT)) u_score (
    .aclk_data        (aclk_data),
    .aresetn_data     (aresetn_data),
    .byte_rate_norm   (score_in_byte_rate_norm),
    .pkt_rate_norm    (score_in_pkt_rate_norm),
    .queue_depth      (8'h0),                       // Phase 2: no external queue input
    .ecn_flag         (score_in_ecn_flag),
    .burst_flag       (score_in_burst_flag),
    .ia_compress_flag (score_in_ia_compress),
    .valid_in         (score_in_valid),
    .w_byte           (w_byte),
    .w_pkt            (w_pkt),
    .w_qd             (w_qd),
    .w_ecn            (w_ecn),
    .w_burst          (w_burst),
    .w_ia             (w_ia),
    .score_out        (score_out),
    .valid_out        (score_valid)
  );

  // Pipeline qid alongside the score (6 cycles).
  localparam int SCORE_LATENCY = 6;
  logic [7:0] qid_score_pipe [SCORE_LATENCY-1:0];
  always_ff @(posedge aclk_data) begin
    qid_score_pipe[0] <= score_in_qid;
    for (int i = 1; i < SCORE_LATENCY; i++) qid_score_pipe[i] <= qid_score_pipe[i-1];
  end
  logic [7:0] qid_at_policy;
  assign qid_at_policy = qid_score_pipe[SCORE_LATENCY-1];

  // ---------------------------------------------------------------------------
  // Stage 6: policy engine
  // ---------------------------------------------------------------------------
  logic [ACTION_W-1:0] policy_action_code;
  logic                policy_drop_mark;
  logic                policy_valid;

  rate_control_policy_engine u_policy (
    .aclk_data            (aclk_data),
    .aresetn_data         (aresetn_data),
    .score                (score_out),
    .queue_id             (qid_at_policy),
    .valid_in             (score_valid),
    .th_mark              (th_mark),
    .th_rate_limit        (th_rate_limit),
    .th_drop              (th_drop),
    .pfc_enable_bmp       (pfc_enable_bmp),
    .action_code          (policy_action_code),
    .drop_mark            (policy_drop_mark),
    .valid_out            (policy_valid),
    .m_action_axis_tdata  (m_action_axis_tdata),
    .m_action_axis_tvalid (m_action_axis_tvalid),
    .m_action_axis_tready (m_action_axis_tready),
    .m_action_axis_tlast  (m_action_axis_tlast),
    .mark_count           (global_mark_count),
    .rate_limit_count     (global_rl_count),
    .drop_count           (global_drop_count),
    .pfc_count            (global_pfc_count),
    .clear_stats          (clear_stats_data)
  );

  // ---------------------------------------------------------------------------
  // Packet stream side: deep FIFO + SOP-tuser rewrite.
  // ---------------------------------------------------------------------------
  logic [DATA_W-1:0]   fifo_tdata;
  logic [DATA_W/8-1:0] fifo_tkeep;
  logic [TUSER_W-1:0]  fifo_tuser;
  logic                fifo_tvalid;
  logic                fifo_tready;
  logic                fifo_tlast;
  logic                fifo_full;
  logic [6:0]          fifo_fill_level;

  axis_packet_fifo #(
    .DATA_W  (DATA_W),
    .TUSER_W (TUSER_W),
    .DEPTH   (64)
  ) u_axis_packet_fifo (
    .aclk        (aclk_data),
    .aresetn     (aresetn_data),
    .s_tdata     (parser_out_tdata),
    .s_tkeep     (parser_out_tkeep),
    .s_tuser     (parser_out_tuser),
    .s_tvalid    (pktfifo_s_tvalid),
    .s_tready    (pktfifo_s_tready),
    .s_tlast     (parser_out_tlast),
    .m_tdata     (fifo_tdata),
    .m_tkeep     (fifo_tkeep),
    .m_tuser     (fifo_tuser),
    .m_tvalid    (fifo_tvalid),
    .m_tready    (fifo_tready),
    .m_tlast     (fifo_tlast),
    .wr_full     (fifo_full),
    .fill_level  (fifo_fill_level)
  );

  // Pending-action FIFO. Holds (action_code, drop_mark) per packet,
  // depth 16 should be ample for the 29-cycle pipeline.
  localparam int ACTION_FIFO_DEPTH = 16;
  localparam int ACTION_FIFO_AW    = $clog2(ACTION_FIFO_DEPTH);

  logic [ACTION_W:0] action_fifo [ACTION_FIFO_DEPTH-1:0];   // {drop_mark, action_code}
  logic [ACTION_FIFO_AW-1:0] action_wr_ptr;
  logic [ACTION_FIFO_AW-1:0] action_rd_ptr;
  logic [$clog2(ACTION_FIFO_DEPTH+1)-1:0] action_count;
  logic action_fifo_empty;
  assign action_fifo_empty = (action_count == 0);

  logic action_push, action_pop;

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      action_wr_ptr <= '0;
      action_rd_ptr <= '0;
      action_count  <= '0;
    end else begin
      if (action_push) begin
        action_fifo[action_wr_ptr] <= {policy_drop_mark, policy_action_code};
        action_wr_ptr <= (action_wr_ptr == ACTION_FIFO_AW'(ACTION_FIFO_DEPTH-1)) ? '0 : (action_wr_ptr + 1);
      end
      if (action_pop) begin
        action_rd_ptr <= (action_rd_ptr == ACTION_FIFO_AW'(ACTION_FIFO_DEPTH-1)) ? '0 : (action_rd_ptr + 1);
      end
      case ({action_push, action_pop})
        2'b10: action_count <= action_count + 1;
        2'b01: action_count <= action_count - 1;
        default: ;
      endcase
    end
  end

  assign action_push = policy_valid;

  // SOP-rewriter at FIFO output.
  logic [ACTION_W:0] current_action;
  assign current_action = action_fifo[action_rd_ptr];

  logic is_sop_out;
  assign is_sop_out = fifo_tvalid && fifo_tready && fifo_tuser[0];

  // Output: pass through everything; on SOP beat, splice action_code
  // into tuser[7:2] and drop_mark into tuser[8].
  logic [TUSER_W-1:0] tuser_rewritten;
  always_comb begin
    tuser_rewritten = fifo_tuser;
    if (fifo_tuser[0] && !action_fifo_empty) begin
      tuser_rewritten[7:2] = current_action[ACTION_W-1:0];
      tuser_rewritten[8]   = current_action[ACTION_W];
    end
  end

  assign m_axis_tdata  = fifo_tdata;
  assign m_axis_tkeep  = fifo_tkeep;
  assign m_axis_tuser  = tuser_rewritten;
  assign m_axis_tlast  = fifo_tlast;
  assign m_axis_tvalid = fifo_tvalid && (!fifo_tuser[0] || !action_fifo_empty);
  assign fifo_tready   = m_axis_tready && (!fifo_tuser[0] || !action_fifo_empty);

  // Pop action FIFO at the cycle the SOP beat is consumed downstream.
  assign action_pop = is_sop_out && !action_fifo_empty;

  // ---------------------------------------------------------------------------
  // Global pkt observed pulse (for axi_lite_regs to count global counters).
  // ---------------------------------------------------------------------------
  assign packet_observed         = parsed_meta_valid;
  assign packet_length_observed  = parsed_meta.pkt_length_bytes;

  // ---------------------------------------------------------------------------
  // axi_lite_regs
  // ---------------------------------------------------------------------------
  axi_lite_regs #(.AXIL_ADDR_W(AXIL_ADDR_W)) u_axi_lite_regs (
    .aclk_axi                       (aclk_axi),
    .aresetn_axi                    (aresetn_axi),
    .aclk_data                      (aclk_data),
    .aresetn_data                   (aresetn_data),

    .s_axil_awaddr                  (s_axil_awaddr),
    .s_axil_awprot                  (s_axil_awprot),
    .s_axil_awvalid                 (s_axil_awvalid),
    .s_axil_awready                 (s_axil_awready),
    .s_axil_wdata                   (s_axil_wdata),
    .s_axil_wstrb                   (s_axil_wstrb),
    .s_axil_wvalid                  (s_axil_wvalid),
    .s_axil_wready                  (s_axil_wready),
    .s_axil_bresp                   (s_axil_bresp),
    .s_axil_bvalid                  (s_axil_bvalid),
    .s_axil_bready                  (s_axil_bready),
    .s_axil_araddr                  (s_axil_araddr),
    .s_axil_arprot                  (s_axil_arprot),
    .s_axil_arvalid                 (s_axil_arvalid),
    .s_axil_arready                 (s_axil_arready),
    .s_axil_rdata                   (s_axil_rdata),
    .s_axil_rresp                   (s_axil_rresp),
    .s_axil_rvalid                  (s_axil_rvalid),
    .s_axil_rready                  (s_axil_rready),

    .enable_data                    (enable_data),
    .clear_stats_data               (clear_stats_data),
    .clear_flow_table_data          (clear_flow_table_data),
    .th_mark_data                   (th_mark),
    .th_rate_limit_data             (th_rate_limit),
    .th_drop_data                   (th_drop),
    .burst_ratio_th_data            (burst_ratio_th),
    .ia_compress_th_data            (ia_compress_th),
    .w_byte_data                    (w_byte),
    .w_pkt_data                     (w_pkt),
    .w_qd_data                      (w_qd),
    .w_ecn_data                     (w_ecn),
    .w_burst_data                   (w_burst),
    .w_ia_data                      (w_ia),
    .toeplitz_key_data              (toeplitz_key),
    .pfc_enable_bmp_data            (pfc_enable_bmp),
    .flow_sel_bucket_idx            (flow_sel_bucket_idx),
    .flow_sel_way_idx               (flow_sel_way_idx),
    .flow_sel_strobe                (flow_sel_strobe),
    .flow_sel_entry                 (flow_sel_entry),
    .flow_sel_entry_valid_strobe    (flow_sel_entry_valid_strobe),
    .ready_data                     (enable_data),
    .overflow_data                  (parser_overflow),
    .cdc_error_data                 (1'b0),
    .global_mark_count_data         (global_mark_count),
    .global_rate_limit_count_data   (global_rl_count),
    .global_drop_count_data         (global_drop_count),
    .global_pfc_count_data          (global_pfc_count),
    .flow_table_evictions_data      (flow_table_evictions),
    .packet_observed                (packet_observed),
    .packet_length                  (packet_length_observed)
  );

endmodule : top_ai_net_congestion_killer
