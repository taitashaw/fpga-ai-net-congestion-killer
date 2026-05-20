// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// axi_lite_regs
//
// AXI4-Lite slave register file at base 0x0000_0000. Implements the
// full Phase 1 register map.
//
// PHASE 2 NOTE — single-clock implementation:
// For Phase 2 simulation, aclk_axi and aclk_data are tied to the same
// clock and CDC bridges are bypassed. The configuration outputs are
// driven directly. Phase 3 inserts xpm_cdc_handshake on RW writes and
// xpm_fifo_async on counter readbacks, with this module's aclk_axi
// becoming a true second domain.
// -----------------------------------------------------------------------------

`include "packet_metadata_pkg.sv"

module axi_lite_regs
  import packet_metadata_pkg::*;
#(
  parameter int AXIL_ADDR_W = 12
) (
  input  logic                       aclk_axi,
  input  logic                       aresetn_axi,
  input  logic                       aclk_data,
  input  logic                       aresetn_data,

  // AXI-Lite slave.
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

  // Configuration outputs (aclk_data domain).
  output logic                       enable_data,
  output logic                       clear_stats_data,
  output logic                       clear_flow_table_data,

  output logic [7:0]                 th_mark_data,
  output logic [7:0]                 th_rate_limit_data,
  output logic [7:0]                 th_drop_data,
  output logic [3:0]                 burst_ratio_th_data,
  output logic [IA_W-1:0]            ia_compress_th_data,

  output logic [7:0]                 w_byte_data,
  output logic [7:0]                 w_pkt_data,
  output logic [7:0]                 w_qd_data,
  output logic [7:0]                 w_ecn_data,
  output logic [7:0]                 w_burst_data,
  output logic [7:0]                 w_ia_data,

  output logic [TOEPLITZ_KEY_W-1:0]  toeplitz_key_data,
  output logic [255:0]               pfc_enable_bmp_data,

  // Flow inspect.
  output logic [BUCKET_IDX_W-1:0]    flow_sel_bucket_idx,
  output logic [WAY_IDX_W-1:0]       flow_sel_way_idx,
  output logic                       flow_sel_strobe,
  input  flow_entry_t                flow_sel_entry,
  input  logic                       flow_sel_entry_valid_strobe,

  // Status / counters.
  input  logic                       ready_data,
  input  logic                       overflow_data,
  input  logic                       cdc_error_data,

  // Inputs from policy_engine + flow_table.
  input  logic [31:0]                global_mark_count_data,
  input  logic [31:0]                global_rate_limit_count_data,
  input  logic [31:0]                global_drop_count_data,
  input  logic [31:0]                global_pfc_count_data,
  input  logic [31:0]                flow_table_evictions_data,

  // Per-packet observed for global pkt / byte counts.
  input  logic                       packet_observed,
  input  logic [15:0]                packet_length
);

  // ---------------------------------------------------------------------------
  // Register storage
  // ---------------------------------------------------------------------------
  logic [31:0] reg_scratch;
  logic [31:0] reg_control;
  logic [31:0] reg_status_overflow_sticky;   // sticky overflow bit

  logic [7:0]  reg_th_mark;
  logic [7:0]  reg_th_rate_limit;
  logic [7:0]  reg_th_drop;
  logic [3:0]  reg_burst_ratio_th;
  logic [IA_W-1:0] reg_ia_compress_th;

  logic [7:0]  reg_w_byte;
  logic [7:0]  reg_w_pkt;
  logic [7:0]  reg_w_qd;
  logic [7:0]  reg_w_ecn;
  logic [7:0]  reg_w_burst;
  logic [7:0]  reg_w_ia;

  logic [31:0] reg_key [9:0];
  logic [31:0] reg_pfc_bmp [7:0];

  logic [BUCKET_IDX_W-1:0] reg_flow_sel_index;
  logic [WAY_IDX_W-1:0]    reg_flow_sel_way;
  flow_entry_t             reg_flow_sel_entry_latched;

  // Global counters maintained inside this block.
  logic [31:0] reg_global_pkt_count;
  logic [39:0] reg_global_byte_count;

  // Clear pulses.
  logic clear_stats_pulse;
  logic clear_flow_table_pulse;

  // ---------------------------------------------------------------------------
  // AXI write-address + write-data + bresp FSM.
  // ---------------------------------------------------------------------------
  logic                  aw_taken, w_taken;
  logic [AXIL_ADDR_W-1:0] aw_addr_r;
  logic [31:0]            wdata_r;

  always_ff @(posedge aclk_axi) begin
    if (!aresetn_axi) begin
      s_axil_awready <= 1'b0;
      s_axil_wready  <= 1'b0;
      s_axil_bvalid  <= 1'b0;
      s_axil_bresp   <= 2'b00;
      aw_taken       <= 1'b0;
      w_taken        <= 1'b0;
      reg_scratch    <= 32'h0;
      reg_control    <= 32'h0;

      reg_th_mark         <= DEFAULT_TH_MARK;
      reg_th_rate_limit   <= DEFAULT_TH_RATE_LIMIT;
      reg_th_drop         <= DEFAULT_TH_DROP;
      reg_burst_ratio_th  <= DEFAULT_BURST_RATIO_TH;
      reg_ia_compress_th  <= DEFAULT_IA_COMPRESS_TH;

      reg_w_byte  <= DEFAULT_W_BYTE;
      reg_w_pkt   <= DEFAULT_W_PKT;
      reg_w_qd    <= DEFAULT_W_QD;
      reg_w_ecn   <= DEFAULT_W_ECN;
      reg_w_burst <= DEFAULT_W_BURST;
      reg_w_ia    <= DEFAULT_W_IA;

      // Default key: pack RSS_STANDARD_KEY into 10 x 32-bit words.
      reg_key[0] <= 32'h6d5a56da;
      reg_key[1] <= 32'h255b0ec2;
      reg_key[2] <= 32'h4167253d;
      reg_key[3] <= 32'h43a38fb0;
      reg_key[4] <= 32'hd0ca2bcb;
      reg_key[5] <= 32'hae7b30b4;
      reg_key[6] <= 32'h77cb2da3;
      reg_key[7] <= 32'h8030f20c;
      reg_key[8] <= 32'h6a42b73b;
      reg_key[9] <= 32'hbeac01fa;

      for (int i = 0; i < 8; i++) reg_pfc_bmp[i] <= 32'h0;

      reg_flow_sel_index <= '0;
      reg_flow_sel_way   <= '0;
      clear_stats_pulse      <= 1'b0;
      clear_flow_table_pulse <= 1'b0;
    end else begin
      clear_stats_pulse      <= 1'b0;
      clear_flow_table_pulse <= 1'b0;

      // AW handshake.
      if (!aw_taken && s_axil_awvalid && !s_axil_awready) begin
        s_axil_awready <= 1'b1;
      end else if (s_axil_awvalid && s_axil_awready) begin
        s_axil_awready <= 1'b0;
        aw_addr_r      <= s_axil_awaddr;
        aw_taken       <= 1'b1;
      end

      // W handshake.
      if (!w_taken && s_axil_wvalid && !s_axil_wready) begin
        s_axil_wready <= 1'b1;
      end else if (s_axil_wvalid && s_axil_wready) begin
        s_axil_wready <= 1'b0;
        wdata_r       <= s_axil_wdata;
        w_taken       <= 1'b1;
      end

      // Commit + B.
      if (aw_taken && w_taken && !s_axil_bvalid) begin
        case (aw_addr_r)
          ADDR_SCRATCH:        reg_scratch       <= wdata_r;
          ADDR_CONTROL:        begin
            reg_control            <= {30'h0, wdata_r[0]};   // hold enable; clear bits are pulses
            clear_stats_pulse      <= wdata_r[1];
            clear_flow_table_pulse <= wdata_r[2];
          end
          ADDR_TH_MARK:        reg_th_mark        <= wdata_r[7:0];
          ADDR_TH_RATE_LIMIT:  reg_th_rate_limit  <= wdata_r[7:0];
          ADDR_TH_DROP:        reg_th_drop        <= wdata_r[7:0];
          ADDR_BURST_RATIO_TH: reg_burst_ratio_th <= wdata_r[3:0];
          ADDR_IA_COMPRESS_TH: reg_ia_compress_th <= wdata_r[IA_W-1:0];
          ADDR_W_BYTE:         reg_w_byte  <= wdata_r[7:0];
          ADDR_W_PKT:          reg_w_pkt   <= wdata_r[7:0];
          ADDR_W_QD:           reg_w_qd    <= wdata_r[7:0];
          ADDR_W_ECN:          reg_w_ecn   <= wdata_r[7:0];
          ADDR_W_BURST:        reg_w_burst <= wdata_r[7:0];
          ADDR_W_IA:           reg_w_ia    <= wdata_r[7:0];
          ADDR_FLOW_SEL_INDEX: reg_flow_sel_index <= wdata_r[BUCKET_IDX_W-1:0];
          ADDR_FLOW_SEL_WAY:   reg_flow_sel_way   <= wdata_r[WAY_IDX_W-1:0];
          default: begin
            // Toeplitz key.
            if (aw_addr_r >= ADDR_TOEPLITZ_KEY_BASE && aw_addr_r < (ADDR_TOEPLITZ_KEY_BASE + 12'h28)) begin
              reg_key[(aw_addr_r - ADDR_TOEPLITZ_KEY_BASE) >> 2] <= wdata_r;
            end
            // PFC bitmap.
            else if (aw_addr_r >= ADDR_PFC_ENABLE_BMP_BASE && aw_addr_r < (ADDR_PFC_ENABLE_BMP_BASE + 12'h20)) begin
              reg_pfc_bmp[(aw_addr_r - ADDR_PFC_ENABLE_BMP_BASE) >> 2] <= wdata_r;
            end
          end
        endcase
        s_axil_bvalid <= 1'b1;
        s_axil_bresp  <= 2'b00;
        aw_taken      <= 1'b0;
        w_taken       <= 1'b0;
      end

      if (s_axil_bvalid && s_axil_bready) begin
        s_axil_bvalid <= 1'b0;
      end
    end
  end

  // ---------------------------------------------------------------------------
  // AXI read FSM.
  // ---------------------------------------------------------------------------
  logic [AXIL_ADDR_W-1:0] ar_addr_r;
  logic                   read_pending;

  function automatic logic [31:0] reg_read(input logic [AXIL_ADDR_W-1:0] addr);
    case (addr)
      ADDR_IP_ID:        reg_read = IP_ID_VALUE;
      ADDR_IP_VERSION:   reg_read = IP_VERSION_VALUE;
      ADDR_SCRATCH:      reg_read = reg_scratch;
      ADDR_CONTROL:      reg_read = reg_control;
      ADDR_STATUS:       reg_read = {29'h0, cdc_error_data, reg_status_overflow_sticky[1], ready_data};
      ADDR_TH_MARK:      reg_read = {24'h0, reg_th_mark};
      ADDR_TH_RATE_LIMIT: reg_read = {24'h0, reg_th_rate_limit};
      ADDR_TH_DROP:      reg_read = {24'h0, reg_th_drop};
      ADDR_BURST_RATIO_TH: reg_read = {28'h0, reg_burst_ratio_th};
      ADDR_IA_COMPRESS_TH: reg_read = {{(32-IA_W){1'b0}}, reg_ia_compress_th};
      ADDR_W_BYTE:       reg_read = {24'h0, reg_w_byte};
      ADDR_W_PKT:        reg_read = {24'h0, reg_w_pkt};
      ADDR_W_QD:         reg_read = {24'h0, reg_w_qd};
      ADDR_W_ECN:        reg_read = {24'h0, reg_w_ecn};
      ADDR_W_BURST:      reg_read = {24'h0, reg_w_burst};
      ADDR_W_IA:         reg_read = {24'h0, reg_w_ia};
      ADDR_GLOBAL_PKT_COUNT:     reg_read = reg_global_pkt_count;
      ADDR_GLOBAL_BYTE_LO:       reg_read = reg_global_byte_count[31:0];
      ADDR_GLOBAL_BYTE_HI:       reg_read = {24'h0, reg_global_byte_count[39:32]};
      ADDR_GLOBAL_MARK:          reg_read = global_mark_count_data;
      ADDR_GLOBAL_RATE_LIMIT:    reg_read = global_rate_limit_count_data;
      ADDR_GLOBAL_DROP:          reg_read = global_drop_count_data;
      ADDR_GLOBAL_PFC:           reg_read = global_pfc_count_data;
      ADDR_FLOW_TABLE_EVICTIONS: reg_read = flow_table_evictions_data;
      ADDR_FLOW_SEL_INDEX:       reg_read = {{(32-BUCKET_IDX_W){1'b0}}, reg_flow_sel_index};
      ADDR_FLOW_SEL_WAY:         reg_read = {{(32-WAY_IDX_W){1'b0}}, reg_flow_sel_way};
      ADDR_FLOW_SEL_VALID:       reg_read = {31'h0, reg_flow_sel_entry_latched.valid};
      ADDR_FLOW_SEL_PKT_COUNT:   reg_read = reg_flow_sel_entry_latched.packet_count;
      ADDR_FLOW_SEL_BYTE_LO:     reg_read = reg_flow_sel_entry_latched.byte_count[31:0];
      ADDR_FLOW_SEL_BYTE_HI:     reg_read = {24'h0, reg_flow_sel_entry_latched.byte_count[39:32]};
      ADDR_FLOW_SEL_SCORE:       reg_read = {24'h0, reg_flow_sel_entry_latched.congestion_score};
      ADDR_FLOW_SEL_LAST_ACTION: reg_read = {26'h0, reg_flow_sel_entry_latched.last_action};
      default: begin
        if (addr >= ADDR_TOEPLITZ_KEY_BASE && addr < (ADDR_TOEPLITZ_KEY_BASE + 12'h28)) begin
          reg_read = reg_key[(addr - ADDR_TOEPLITZ_KEY_BASE) >> 2];
        end else if (addr >= ADDR_PFC_ENABLE_BMP_BASE && addr < (ADDR_PFC_ENABLE_BMP_BASE + 12'h20)) begin
          reg_read = reg_pfc_bmp[(addr - ADDR_PFC_ENABLE_BMP_BASE) >> 2];
        end else begin
          reg_read = 32'h0;
        end
      end
    endcase
  endfunction

  always_ff @(posedge aclk_axi) begin
    if (!aresetn_axi) begin
      s_axil_arready <= 1'b0;
      s_axil_rvalid  <= 1'b0;
      s_axil_rresp   <= 2'b00;
      read_pending   <= 1'b0;
    end else begin
      if (!read_pending && s_axil_arvalid && !s_axil_arready) begin
        s_axil_arready <= 1'b1;
      end else if (s_axil_arvalid && s_axil_arready) begin
        s_axil_arready <= 1'b0;
        ar_addr_r      <= s_axil_araddr;
        read_pending   <= 1'b1;
      end

      if (read_pending && !s_axil_rvalid) begin
        s_axil_rdata  <= reg_read(ar_addr_r);
        s_axil_rresp  <= 2'b00;
        s_axil_rvalid <= 1'b1;
        read_pending  <= 1'b0;
      end

      if (s_axil_rvalid && s_axil_rready) begin
        s_axil_rvalid <= 1'b0;
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Driver outputs (in Phase 2 the AXI and DATA clocks are tied, so no CDC).
  // ---------------------------------------------------------------------------
  assign enable_data            = reg_control[0];
  assign clear_stats_data       = clear_stats_pulse;
  assign clear_flow_table_data  = clear_flow_table_pulse;
  assign th_mark_data           = reg_th_mark;
  assign th_rate_limit_data     = reg_th_rate_limit;
  assign th_drop_data           = reg_th_drop;
  assign burst_ratio_th_data    = reg_burst_ratio_th;
  assign ia_compress_th_data    = reg_ia_compress_th;
  assign w_byte_data            = reg_w_byte;
  assign w_pkt_data             = reg_w_pkt;
  assign w_qd_data              = reg_w_qd;
  assign w_ecn_data             = reg_w_ecn;
  assign w_burst_data           = reg_w_burst;
  assign w_ia_data              = reg_w_ia;

  // Toeplitz key packed: key[0] in MSB, key[9] in LSB.
  assign toeplitz_key_data      = {reg_key[0], reg_key[1], reg_key[2], reg_key[3], reg_key[4],
                                   reg_key[5], reg_key[6], reg_key[7], reg_key[8], reg_key[9]};

  // PFC enable bitmap packed: [0] in low bits, [7] in high bits.
  assign pfc_enable_bmp_data    = {reg_pfc_bmp[7], reg_pfc_bmp[6], reg_pfc_bmp[5], reg_pfc_bmp[4],
                                   reg_pfc_bmp[3], reg_pfc_bmp[2], reg_pfc_bmp[1], reg_pfc_bmp[0]};

  assign flow_sel_bucket_idx    = reg_flow_sel_index;
  assign flow_sel_way_idx       = reg_flow_sel_way;
  assign flow_sel_strobe        = 1'b0;   // best-effort; would be host-pulse in Phase 3

  // Latch the inspect entry when its valid strobe pulses.
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      reg_flow_sel_entry_latched <= '0;
    end else if (flow_sel_entry_valid_strobe) begin
      reg_flow_sel_entry_latched <= flow_sel_entry;
    end
  end

  // Global pkt / byte counters (saturating).
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data || clear_stats_pulse) begin
      reg_global_pkt_count  <= 32'h0;
      reg_global_byte_count <= 40'h0;
    end else if (packet_observed) begin
      reg_global_pkt_count  <= (reg_global_pkt_count == 32'hFFFFFFFF)
                               ? reg_global_pkt_count
                               : (reg_global_pkt_count + 1);
      reg_global_byte_count <= (reg_global_byte_count + packet_length > 40'hFFFFFFFFFF)
                               ? 40'hFFFFFFFFFF
                               : (reg_global_byte_count + packet_length);
    end
  end

  // Overflow sticky bit.
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) reg_status_overflow_sticky <= 32'h0;
    else if (overflow_data) reg_status_overflow_sticky[1] <= 1'b1;
  end

endmodule : axi_lite_regs
