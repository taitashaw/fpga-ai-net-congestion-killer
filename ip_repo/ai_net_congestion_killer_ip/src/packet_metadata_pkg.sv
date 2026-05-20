// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// packet_metadata_pkg
//
// Source-of-truth for all widths, structs, enums, and architectural
// parameters across the AI-Net Congestion Killer engine. Every module in
// `rtl/` imports this package. Changing a width here is the only correct
// way to change a width in the design.
//
// Phase 1 status: fully implemented (this is one of the three FULL files).
// -----------------------------------------------------------------------------

`ifndef PACKET_METADATA_PKG_SV
`define PACKET_METADATA_PKG_SV

package packet_metadata_pkg;

  // ---------------------------------------------------------------------------
  // 1. Datapath sizing
  // ---------------------------------------------------------------------------
  localparam int DATA_W       = 512;
  localparam int KEEP_W       = DATA_W / 8;           // 64
  localparam int TUSER_W      = 32;
  localparam int ACTION_BUS_W = 64;

  // ---------------------------------------------------------------------------
  // 2. Clock-domain identifiers (documentation only)
  // ---------------------------------------------------------------------------
  localparam int CLK_DATA_MHZ = 400;
  localparam int CLK_AXI_MHZ  = 100;

  // ---------------------------------------------------------------------------
  // 3. Flow table geometry
  // ---------------------------------------------------------------------------
  localparam int NUM_BUCKETS      = 4096;
  localparam int WAYS_PER_BUCKET  = 4;
  localparam int BUCKET_IDX_W     = $clog2(NUM_BUCKETS);   // 12
  localparam int WAY_IDX_W        = $clog2(WAYS_PER_BUCKET); // 2

  // ---------------------------------------------------------------------------
  // 4. Hash engine
  // ---------------------------------------------------------------------------
  localparam int HASH_W          = 32;
  localparam int TOEPLITZ_KEY_W  = 320;    // 10 x 32-bit AXI-Lite registers
  localparam int TAG_W           = 20;     // upper 20 bits of hash

  // ---------------------------------------------------------------------------
  // 5. Per-entry field widths (mirror golden_model.py FlowEntry)
  // ---------------------------------------------------------------------------
  localparam int PKT_COUNT_W      = 32;
  localparam int BYTE_COUNT_W     = 40;
  localparam int RATE_W           = 24;    // Q12.12
  localparam int RATE_FRAC_BITS   = 12;
  localparam int TIMESTAMP_W      = 32;
  localparam int IA_W             = 16;
  localparam int SCORE_W          = 8;
  localparam int ACTION_W         = 6;
  localparam int LRU_W            = 6;
  localparam int IA_WINDOW        = 8;     // sliding-min sample count

  // Packed entry width is rounded up to a power of two for URAM friendliness.
  // The packed_t struct below sums to 247 bits; the unused bits live in the
  // reserved field so the struct width is exactly 256.
  localparam int ENTRY_PACKED_W   = 256;
  localparam int ENTRY_RSVD_W     = ENTRY_PACKED_W
                                  - 1                  // valid
                                  - TAG_W              // 20
                                  - PKT_COUNT_W        // 32
                                  - BYTE_COUNT_W       // 40
                                  - RATE_W             // 24
                                  - RATE_W             // 24
                                  - TIMESTAMP_W        // 32
                                  - IA_W               // 16
                                  - SCORE_W            // 8
                                  - ACTION_W           // 6
                                  - LRU_W;             // 6
  // Sum of used = 1+20+32+40+24+24+32+16+8+6+6 = 209; reserved = 47.

  typedef struct packed {
    logic                          valid;
    logic [TAG_W-1:0]              tag;
    logic [PKT_COUNT_W-1:0]        packet_count;
    logic [BYTE_COUNT_W-1:0]       byte_count;
    logic [RATE_W-1:0]             ewma_rate_fast;     // Q12.12
    logic [RATE_W-1:0]             ewma_rate_slow;     // Q12.12
    logic [TIMESTAMP_W-1:0]        last_timestamp;
    logic [IA_W-1:0]               min_inter_arrival;
    logic [SCORE_W-1:0]            congestion_score;
    logic [ACTION_W-1:0]           last_action;
    logic [LRU_W-1:0]              lru_counter;
    logic [ENTRY_RSVD_W-1:0]       reserved;
  } flow_entry_t;

  // Bucket = 4 ways x 256 b = 1024 b, matches one URAM288 word.
  typedef flow_entry_t [WAYS_PER_BUCKET-1:0] bucket_t;
  localparam int BUCKET_W = ENTRY_PACKED_W * WAYS_PER_BUCKET; // 1024

  // Auxiliary per-entry state for the sliding-min IA window. Stored in
  // a separate memory in flow_table_stats_engine. The golden model
  // maintains this in Python as `ia_samples[8]` plus `ia_ptr`; the RTL
  // mirrors the same layout for bit-exact match. Total = 128 + 3 = 131
  // bits. The earlier 13-bit `reserved` padding was removed because
  // Vivado synth spent unbounded time on per-bit dead-code elimination
  // of those unused regs (sim semantics are unaffected).
  localparam int IA_SAMPLES_W = IA_W * IA_WINDOW;   // 128
  localparam int IA_PTR_W     = $clog2(IA_WINDOW);  // 3

  typedef struct packed {
    logic [IA_SAMPLES_W-1:0]  ia_samples;   // sample 0 in low bits
    logic [IA_PTR_W-1:0]      ia_ptr;
  } flow_aux_t;

  localparam int AUX_PACKED_W = 131;

  // ---------------------------------------------------------------------------
  // 6. Action enum (6 bits)
  // ---------------------------------------------------------------------------
  typedef enum logic [ACTION_W-1:0] {
    ACTION_PASS            = 6'd0,
    ACTION_ECN_MARK        = 6'd1,
    ACTION_RATE_LIMIT_HINT = 6'd2,
    ACTION_DROP            = 6'd3,
    ACTION_PFC_PAUSE_HINT  = 6'd4
    // 5..63 reserved; parser must treat as PASS.
  } action_e;

  // ---------------------------------------------------------------------------
  // 7. tuser sideband layouts
  // ---------------------------------------------------------------------------
  // Ingress tuser (SOP beat only).
  typedef struct packed {
    logic [15:0] reserved_hi;       // [31:16]
    logic [7:0]  queue_id;          // [15:8]
    logic [5:0]  reserved_lo;       // [7:2]
    logic        ect;               // [1]
    logic        sop;               // [0]
  } tuser_in_t;

  // Egress tuser (SOP beat only).
  typedef struct packed {
    logic [15:0] reserved_hi;       // [31:16]
    logic [6:0]  reserved_mid;      // [15:9]
    logic        drop_mark;         // [8]
    logic [5:0]  action_code;       // [7:2]
    logic        ect;               // [1]
    logic        sop;               // [0]
  } tuser_out_t;

  // ---------------------------------------------------------------------------
  // 8. Action stream beat layout (64-bit)
  // ---------------------------------------------------------------------------
  typedef struct packed {
    logic [47:0] reserved;          // [63:16]
    logic [7:0]  queue_id;          // [15:8]
    logic [7:0]  action_code;       // [7:0]
  } action_beat_t;

  // ---------------------------------------------------------------------------
  // 9. Parsed-packet metadata (parser -> hash / score)
  // ---------------------------------------------------------------------------
  typedef struct packed {
    logic        valid;             // packet was parseable to at least L2
    logic        is_ipv6;
    logic        is_tcp_or_udp;
    logic [1:0]  ecn_in;            // from IP header ECN field, 0..3
    logic [7:0]  queue_id;          // copied from tuser
    logic [127:0] src_ip;           // v4 in low bits, zero-extended
    logic [127:0] dst_ip;
    logic [15:0]  src_port;
    logic [15:0]  dst_port;
    logic [7:0]   proto;
    logic [15:0]  pkt_length_bytes;
    logic [TIMESTAMP_W-1:0] timestamp_cycles;
  } parsed_meta_t;

  // ---------------------------------------------------------------------------
  // 10. Score-engine input features
  // ---------------------------------------------------------------------------
  typedef struct packed {
    logic [7:0]  byte_rate_norm;
    logic [7:0]  pkt_rate_norm;
    logic [7:0]  queue_depth;
    logic        ecn_flag;
    logic        burst_flag;
    logic        ia_compress_flag;
  } score_features_t;

  // ---------------------------------------------------------------------------
  // 11. Default values (must match REGISTER_MAP.md)
  // ---------------------------------------------------------------------------
  // RSS standard 320-bit Toeplitz key, byte 0 in [319:312].
  localparam logic [TOEPLITZ_KEY_W-1:0] RSS_STANDARD_KEY = {
    32'h6d5a56da, 32'h255b0ec2, 32'h4167253d, 32'h43a38fb0,
    32'hd0ca2bcb, 32'hae7b30b4, 32'h77cb2da3, 32'h8030f20c,
    32'h6a42b73b, 32'hbeac01fa
  };

  localparam logic [7:0] DEFAULT_TH_MARK       = 8'd96;
  localparam logic [7:0] DEFAULT_TH_RATE_LIMIT = 8'd160;
  localparam logic [7:0] DEFAULT_TH_DROP       = 8'd224;

  localparam logic [3:0] DEFAULT_BURST_RATIO_TH = 4'd4;
  localparam logic [IA_W-1:0] DEFAULT_IA_COMPRESS_TH = 16'd32;

  localparam logic [7:0] DEFAULT_W_BYTE  = 8'd48;
  localparam logic [7:0] DEFAULT_W_PKT   = 8'd32;
  localparam logic [7:0] DEFAULT_W_QD    = 8'd64;
  localparam logic [7:0] DEFAULT_W_ECN   = 8'd64;
  localparam logic [7:0] DEFAULT_W_BURST = 8'd48;
  localparam logic [7:0] DEFAULT_W_IA    = 8'd32;

  // EWMA shift amounts (alpha = 1/2^SHIFT).
  localparam int EWMA_FAST_SHIFT = 4;   // alpha = 1/16
  localparam int EWMA_SLOW_SHIFT = 8;   // alpha = 1/256
  // IA_WINDOW is declared in section 5 (needed by aux types above).

  // IP / ID / version registers.
  localparam logic [31:0] IP_ID_VALUE      = 32'hC0FFEE01;
  localparam logic [31:0] IP_VERSION_VALUE = 32'h0001_0000;

  // ---------------------------------------------------------------------------
  // 12. AXI-Lite register address constants
  // ---------------------------------------------------------------------------
  localparam logic [11:0] ADDR_IP_ID                 = 12'h000;
  localparam logic [11:0] ADDR_IP_VERSION            = 12'h004;
  localparam logic [11:0] ADDR_SCRATCH               = 12'h008;
  localparam logic [11:0] ADDR_CONTROL               = 12'h00C;
  localparam logic [11:0] ADDR_STATUS                = 12'h010;
  localparam logic [11:0] ADDR_TH_MARK               = 12'h020;
  localparam logic [11:0] ADDR_TH_RATE_LIMIT         = 12'h024;
  localparam logic [11:0] ADDR_TH_DROP               = 12'h028;
  localparam logic [11:0] ADDR_BURST_RATIO_TH        = 12'h02C;
  localparam logic [11:0] ADDR_IA_COMPRESS_TH        = 12'h030;
  localparam logic [11:0] ADDR_W_BYTE                = 12'h040;
  localparam logic [11:0] ADDR_W_PKT                 = 12'h044;
  localparam logic [11:0] ADDR_W_QD                  = 12'h048;
  localparam logic [11:0] ADDR_W_ECN                 = 12'h04C;
  localparam logic [11:0] ADDR_W_BURST               = 12'h050;
  localparam logic [11:0] ADDR_W_IA                  = 12'h054;
  localparam logic [11:0] ADDR_TOEPLITZ_KEY_BASE     = 12'h080;
  localparam logic [11:0] ADDR_PFC_ENABLE_BMP_BASE   = 12'h0C0;
  localparam logic [11:0] ADDR_GLOBAL_PKT_COUNT      = 12'h100;
  localparam logic [11:0] ADDR_GLOBAL_BYTE_LO        = 12'h104;
  localparam logic [11:0] ADDR_GLOBAL_BYTE_HI        = 12'h108;
  localparam logic [11:0] ADDR_GLOBAL_MARK           = 12'h10C;
  localparam logic [11:0] ADDR_GLOBAL_RATE_LIMIT     = 12'h110;
  localparam logic [11:0] ADDR_GLOBAL_DROP           = 12'h114;
  localparam logic [11:0] ADDR_GLOBAL_PFC            = 12'h118;
  localparam logic [11:0] ADDR_FLOW_TABLE_EVICTIONS  = 12'h11C;
  localparam logic [11:0] ADDR_FLOW_SEL_INDEX        = 12'h200;
  localparam logic [11:0] ADDR_FLOW_SEL_WAY          = 12'h204;
  localparam logic [11:0] ADDR_FLOW_SEL_VALID        = 12'h208;
  localparam logic [11:0] ADDR_FLOW_SEL_PKT_COUNT    = 12'h20C;
  localparam logic [11:0] ADDR_FLOW_SEL_BYTE_LO      = 12'h210;
  localparam logic [11:0] ADDR_FLOW_SEL_BYTE_HI      = 12'h214;
  localparam logic [11:0] ADDR_FLOW_SEL_SCORE        = 12'h218;
  localparam logic [11:0] ADDR_FLOW_SEL_LAST_ACTION  = 12'h21C;

  // ---------------------------------------------------------------------------
  // 13. Saturation helpers
  // ---------------------------------------------------------------------------
  function automatic logic [7:0] sat8(input int unsigned x);
    return (x > 255) ? 8'hFF : x[7:0];
  endfunction

  function automatic logic [PKT_COUNT_W-1:0] sat_pkt_count(input logic [PKT_COUNT_W:0] x);
    return x[PKT_COUNT_W] ? {PKT_COUNT_W{1'b1}} : x[PKT_COUNT_W-1:0];
  endfunction

  function automatic logic [BYTE_COUNT_W-1:0] sat_byte_count(input logic [BYTE_COUNT_W:0] x);
    return x[BYTE_COUNT_W] ? {BYTE_COUNT_W{1'b1}} : x[BYTE_COUNT_W-1:0];
  endfunction

endpackage : packet_metadata_pkg

`endif
