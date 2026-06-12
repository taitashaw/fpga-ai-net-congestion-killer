// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// flow_table_stats_engine (v1.1 - BRAM-inferable)
//
// 4096-bucket x 4-way flow table. Bit-exact to python/golden_model.py's
// FlowTable + process_packet logic at the packet level. Outputs are
// uniformly shifted by +1 cycle relative to v1.0 to accommodate the
// registered per-way BRAM reads. Throughput is unchanged at 1 pkt/cycle.
//
// Pipeline (5 register stages):
//   S0  : capture {bucket_idx, way_pref, tag, parsed_meta} from hash
//   S1a : registered synchronous read of every per-way sub-array
//         (BRAM read latency = READ_PIPELINE_DEPTH cycles). The
//         halfbank-select bit and all sideband controls are pipelined
//         alongside the rdata so they realign at S1b.
//   S1b : combinational tag compare + 3-level bypass mux against
//         in-flight writes (S2/S3/S4). Drives chosen_entry / chosen_aux
//         into S2 register.
//   S2  : combinational EWMA / counter / sliding-min IA update logic
//         (body unchanged from v1.0).
//   S3  : drive module outputs; register writeback fields into the
//         S4 delay slot.
//   S4  : 1-cycle writeback delay. The actual BRAM commit fires on the
//         edge AFTER S4 latches; this is the same 1-cycle defer the
//         spec describes for breaking the read-during-write hazard.
//
// Storage: 4 ways x 4096 buckets of (entry, aux). Each (way, halfbank)
// sub-array is a single ram_style="block" memory with one synchronous
// read port and one synchronous write port (simple-dual-port BRAM).
//
// Read-during-write assumption: the per-way rdata register captures the
// memory value held BEFORE any same-edge write at the same address
// (READ_FIRST collision semantics, which is what Vivado infers when
// the read and write are coded in independent always_ff blocks). The
// S1b bypass network forwards any in-flight write (S2 combinational,
// S3 registered, S4 about-to-commit) that the registered read has not
// yet observed. Net behavior at (entry_out, hit_out, min_inter_arrival_out)
// is identical to v1.0, shifted uniformly by +1 cycle.
// -----------------------------------------------------------------------------

`include "packet_metadata_pkg.sv"

module flow_table_stats_engine
  import packet_metadata_pkg::*;
(
  input  logic                       aclk_data,
  input  logic                       aresetn_data,

  // Inputs from flow_hash_engine.
  input  logic [BUCKET_IDX_W-1:0]    bucket_idx,
  input  logic [WAY_IDX_W-1:0]       way_pref,
  input  logic [TAG_W-1:0]           tag,
  input  logic                       hash_valid,
  input  parsed_meta_t               parsed_meta,

  // Backpressure: asserted when the input staging FIFO is nearly full. The
  // upstream (parser) must stop issuing new packets within ~2 cycles. The FIFO
  // is sized to absorb that in-flight slack.
  output logic                       in_stall,

  // Outputs to downstream pipeline.
  output flow_entry_t                entry_out,
  output logic [BUCKET_IDX_W-1:0]    hit_bucket_out,
  output logic [WAY_IDX_W-1:0]       hit_way_out,
  output logic                       entry_valid_out,
  output logic                       hit_out,
  output logic [IA_W-1:0]            inter_arrival_cycles_out,
  output parsed_meta_t               parsed_meta_dly,
  output logic [IA_W-1:0]            min_inter_arrival_out,
  output logic                       min_inter_arrival_valid_out,

  input  logic                       clear_flow_table,
  input  logic                       enable,
  output logic [31:0]                eviction_count,

  // Flow inspection.
  input  logic [BUCKET_IDX_W-1:0]    sel_bucket_idx,
  input  logic [WAY_IDX_W-1:0]       sel_way_idx,
  input  logic                       sel_strobe,
  output flow_entry_t                sel_entry,
  output logic                       sel_entry_valid_strobe,

  // Debug peek for waves.
  input  logic [BUCKET_IDX_W-1:0]    burst_flow_bucket,
  input  logic [WAY_IDX_W-1:0]       burst_flow_way,
  output logic [RATE_W-1:0]          burst_flow_ewma_fast,
  output logic [RATE_W-1:0]          burst_flow_ewma_slow
);

  // ---------------------------------------------------------------------------
  // Storage. Each per-way entry array is a single full-depth NUM_BUCKETS x
  // ENTRY_PACKED_W (4096 x 256 = 1.05 Mbit) memory -- the same geometry as the
  // per-way aux arrays (4096 x 131), which Vivado infers as simple-dual-port
  // block RAM. The earlier 2048-deep halfbank split was inferred as
  // distributed LUTRAM ("Infeasible attribute ram_style=block"), exploding the
  // LUT count; the full-depth shape that the aux arrays already prove works
  // maps cleanly to BRAM. flow_entry_t / flow_aux_t are reconstructed via
  // packed-struct casts at the read / write boundaries.
  // ---------------------------------------------------------------------------

  // Number of register stages between presenting a bucket address to the
  // per-way storages and consuming the resulting data in S1b. Phase A2
  // golden-model and any external pipeline math should reference this.
  localparam int READ_PIPELINE_DEPTH  = 1;

  // Storage is declared as packed bit vectors (NOT struct-typed). Vivado's
  // BRAM inference refuses to map struct-typed arrays to BRAM because it
  // splits each field into a separate sub-memory ("3D-RAM from Record/
  // Structs" warning). Using logic[ENTRY_PACKED_W-1:0] / logic[AUX_PACKED_W-1:0]
  // gives Vivado a flat bit-vector view it CAN map to BRAM.
  (* ram_style = "block" *) logic [ENTRY_PACKED_W-1:0] mem_entry_w0 [NUM_BUCKETS-1:0];
  (* ram_style = "block" *) logic [ENTRY_PACKED_W-1:0] mem_entry_w1 [NUM_BUCKETS-1:0];
  (* ram_style = "block" *) logic [ENTRY_PACKED_W-1:0] mem_entry_w2 [NUM_BUCKETS-1:0];
  (* ram_style = "block" *) logic [ENTRY_PACKED_W-1:0] mem_entry_w3 [NUM_BUCKETS-1:0];

  (* ram_style = "block" *) logic [AUX_PACKED_W-1:0]   mem_aux_w0 [NUM_BUCKETS-1:0];
  (* ram_style = "block" *) logic [AUX_PACKED_W-1:0]   mem_aux_w1 [NUM_BUCKETS-1:0];
  (* ram_style = "block" *) logic [AUX_PACKED_W-1:0]   mem_aux_w2 [NUM_BUCKETS-1:0];
  (* ram_style = "block" *) logic [AUX_PACKED_W-1:0]   mem_aux_w3 [NUM_BUCKETS-1:0];

  // Dedicated EWMA store ({ewma_rate_fast, ewma_rate_slow} per way). The EWMA
  // recurrence is applied after the pipelined divide, so it keeps its own
  // synchronous-read / synchronous-write store (1R/1W per way -> block RAM)
  // with a 3-level bypass that mirrors the core S1b bypass.
  localparam int EWMA_PAIR_W = 2*RATE_W;   // {fast[RATE_W], slow[RATE_W]}
  (* ram_style = "block" *) logic [EWMA_PAIR_W-1:0] mem_ewma_w0 [NUM_BUCKETS-1:0];
  (* ram_style = "block" *) logic [EWMA_PAIR_W-1:0] mem_ewma_w1 [NUM_BUCKETS-1:0];
  (* ram_style = "block" *) logic [EWMA_PAIR_W-1:0] mem_ewma_w2 [NUM_BUCKETS-1:0];
  (* ram_style = "block" *) logic [EWMA_PAIR_W-1:0] mem_ewma_w3 [NUM_BUCKETS-1:0];

  // (Phase A2) The old combinational read_mem_entry() mux has been removed.
  // It added two extra asynchronous read ports to every per-way entry
  // sub-array (sel_entry + burst peek), which pushed each entry array to
  // 2 writes + 3 reads -- a shape Vivado cannot template as BRAM ("Unsupported
  // RAM template"), and which would not fit the device even via replication.
  // The inspection / debug ports are now served WITHOUT a dedicated BRAM read
  // port: sel_entry cycle-steals the single datapath read port on idle cycles
  // (see S1a), and the burst peek write-snoops the writeback stream (see end
  // of file). Each sub-array is therefore a clean 1-write / 1-read SDP BRAM.

  // Initialize all banks to zero so the first packet of every flow gets
  // a clean miss.
  initial begin
    for (int b = 0; b < NUM_BUCKETS; b++) begin
      mem_entry_w0[b] = '0; mem_entry_w1[b] = '0;
      mem_entry_w2[b] = '0; mem_entry_w3[b] = '0;
      mem_aux_w0[b]   = '0; mem_aux_w1[b]   = '0;
      mem_aux_w2[b]   = '0; mem_aux_w3[b]   = '0;
      mem_ewma_w0[b]  = '0; mem_ewma_w1[b]  = '0;
      mem_ewma_w2[b]  = '0; mem_ewma_w3[b]  = '0;
    end
  end

  // ===========================================================================
  // Input staging FIFO + same-bucket hazard scheduler.
  //
  // Packets from the hash are buffered in a small FIFO. The scheduler issues one
  // into the RMW pipeline per cycle UNLESS its bucket is still "in flight" (read
  // but not yet committed) -- then it stalls until the prior same-bucket packet's
  // writeback commits. This guarantees same-bucket atomicity, which is what lets
  // the core RMW run with NO read-during-write bypass (the BRAM read is always
  // current). in_stall back-pressures the upstream when the FIFO fills.
  //
  // Cost: same-bucket bursts are serialized to ~1 packet / INFLIGHT_N cycles;
  // distinct-bucket traffic still flows at 1 packet/cycle. Bit-exact either way
  // (only the schedule changes, never the per-packet result).
  // ===========================================================================
  localparam int IFIFO_AW    = 5;             // 32-deep staging FIFO
  localparam int IFIFO_DEPTH = 1 << IFIFO_AW;
  localparam int INFLIGHT_N  = 8;             // conservative read->commit window

  typedef struct packed {
    logic [BUCKET_IDX_W-1:0] bucket;
    logic [WAY_IDX_W-1:0]    way_pref;
    logic [TAG_W-1:0]        tag;
    parsed_meta_t            pmeta;
  } ififo_entry_t;

  ififo_entry_t      ififo_mem [IFIFO_DEPTH-1:0];
  logic [IFIFO_AW:0] ififo_wptr, ififo_rptr;
  logic              ififo_empty;
  logic [IFIFO_AW:0] ififo_count;
  assign ififo_empty = (ififo_wptr == ififo_rptr);
  assign ififo_count = ififo_wptr - ififo_rptr;
  assign in_stall    = (ififo_count >= (IFIFO_DEPTH - 4));

  ififo_entry_t ififo_din;
  always_comb begin
    ififo_din.bucket   = bucket_idx;
    ififo_din.way_pref = way_pref;
    ififo_din.tag      = tag;
    ififo_din.pmeta    = parsed_meta;
  end

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      ififo_wptr <= '0;
    end else if (hash_valid) begin
      ififo_mem[ififo_wptr[IFIFO_AW-1:0]] <= ififo_din;
      ififo_wptr <= ififo_wptr + 1'b1;
    end
  end

  ififo_entry_t ififo_head;
  assign ififo_head = ififo_mem[ififo_rptr[IFIFO_AW-1:0]];

  // In-flight bucket scoreboard (shift register; an entry blocks re-issue of its
  // bucket for INFLIGHT_N cycles, covering the read->commit latency with margin).
  logic [BUCKET_IDX_W-1:0] inflight_bucket [INFLIGHT_N-1:0];
  logic                    inflight_valid  [INFLIGHT_N-1:0];

  logic sched_conflict, sched_issue;
  always_comb begin
    sched_conflict = 1'b0;
    for (int i = 0; i < INFLIGHT_N; i++) begin
      if (inflight_valid[i] && inflight_bucket[i] == ififo_head.bucket) sched_conflict = 1'b1;
    end
  end
  assign sched_issue = !ififo_empty && !sched_conflict;

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) ififo_rptr <= '0;
    else if (sched_issue) ififo_rptr <= ififo_rptr + 1'b1;
  end

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      for (int i = 0; i < INFLIGHT_N; i++) inflight_valid[i] <= 1'b0;
    end else begin
      inflight_valid[0]  <= sched_issue;
      inflight_bucket[0] <= ififo_head.bucket;
      for (int i = 1; i < INFLIGHT_N; i++) begin
        inflight_valid[i]  <= inflight_valid[i-1];
        inflight_bucket[i] <= inflight_bucket[i-1];
      end
    end
  end

  // ---------------------------------------------------------------------------
  // S0 register (driven by the scheduler).
  // ---------------------------------------------------------------------------
  logic [BUCKET_IDX_W-1:0] s0_read_addr;
  logic [WAY_IDX_W-1:0]    s0_way_pref;
  logic [TAG_W-1:0]        s0_tag;
  parsed_meta_t            s0_parsed_meta;
  logic                    s0_valid;

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      s0_valid <= 1'b0;
    end else begin
      s0_read_addr   <= ififo_head.bucket;
      s0_way_pref    <= ififo_head.way_pref;
      s0_tag         <= ififo_head.tag;
      s0_parsed_meta <= ififo_head.pmeta;
      s0_valid       <= sched_issue;
    end
  end

  // ---------------------------------------------------------------------------
  // S2 / S3 / S4 write-side state (declared up front so the S1b bypass
  // network can compare against all three in-flight writes combinationally).
  // ---------------------------------------------------------------------------
  logic                    s2_write_en;
  logic [BUCKET_IDX_W-1:0] s2_write_addr;
  logic [WAY_IDX_W-1:0]    s2_write_way;
  flow_entry_t             s2_write_entry;
  flow_aux_t               s2_write_aux;

  logic                    s3_write_en;
  logic [BUCKET_IDX_W-1:0] s3_write_addr;
  logic [WAY_IDX_W-1:0]    s3_write_way;
  flow_entry_t             s3_write_entry;
  flow_aux_t               s3_write_aux;

  logic                    s4_write_en;
  logic [BUCKET_IDX_W-1:0] s4_write_addr;
  logic [WAY_IDX_W-1:0]    s4_write_way;
  flow_entry_t             s4_write_entry;
  flow_aux_t               s4_write_aux;

  // ---------------------------------------------------------------------------
  // S1a: registered synchronous read of every per-way / per-halfbank
  // storage sub-array.
  //
  // Each sub-array gets its own dedicated read port and its own output
  // register. The two halfbanks per way are read in parallel; the
  // halfbank-select bit (top bit of s0_read_addr) is pipelined alongside
  // and used by S1b to mux to the correct halfbank. All sideband
  // controls (way_pref, tag, parsed_meta, valid, full read_addr) latch on
  // the same edge as the rdata so everything stays aligned.
  // ---------------------------------------------------------------------------
  // Read-data registers held as flat bit vectors, matching the storage
  // element type. Struct reconstruction happens in S1b via packed casts.
  // This is what gives Vivado the canonical "reg <= mem[addr]" inference
  // template for BRAM output registers.
  logic [ENTRY_PACKED_W-1:0] s1a_rd_e_w0, s1a_rd_e_w1, s1a_rd_e_w2, s1a_rd_e_w3;
  logic [AUX_PACKED_W-1:0]   s1a_rd_a_w0, s1a_rd_a_w1, s1a_rd_a_w2, s1a_rd_a_w3;

  logic [BUCKET_IDX_W-1:0] s1a_read_addr;
  logic [WAY_IDX_W-1:0]    s1a_way_pref;
  logic [TAG_W-1:0]        s1a_tag;
  parsed_meta_t            s1a_parsed_meta;
  logic                    s1a_valid;

  // ---------------------------------------------------------------------------
  // Low-rate flow inspection shares the single datapath read port (cycle
  // steal). A sel_strobe request is held pending and granted only on a cycle
  // with no valid packet read (s0_valid == 0), so the packet datapath read
  // ALWAYS has priority and the datapath stays bit-exact. The burst-flow debug
  // peek is served by write-snoop (end of file). Neither path adds a BRAM read
  // port, so every sub-array remains a clean 1-write / 1-read SDP BRAM.
  // ---------------------------------------------------------------------------
  logic                    inspect_pending;
  logic [BUCKET_IDX_W-1:0] inspect_bucket;
  logic [WAY_IDX_W-1:0]    inspect_way;
  logic                    inspect_grant;
  assign inspect_grant = inspect_pending && !s0_valid;

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      inspect_pending <= 1'b0;
    end else begin
      if (sel_strobe) begin
        inspect_pending <= 1'b1;
        inspect_bucket  <= sel_bucket_idx;
        inspect_way     <= sel_way_idx;
      end else if (inspect_grant) begin
        inspect_pending <= 1'b0;
      end
    end
  end

  // Effective read address: the packet bucket normally; the inspection bucket
  // only on a granted idle cycle.
  logic [BUCKET_IDX_W-1:0] rd_addr_eff;
  assign rd_addr_eff = inspect_grant ? inspect_bucket : s0_read_addr;

  // BRAM read ports - one always_ff per sub-array keeps the inferencer
  // pattern unambiguous. No reset on the rdata registers (BRAM output
  // regs cannot be initialized).
  always_ff @(posedge aclk_data) s1a_rd_e_w0 <= mem_entry_w0[rd_addr_eff];
  always_ff @(posedge aclk_data) s1a_rd_e_w1 <= mem_entry_w1[rd_addr_eff];
  always_ff @(posedge aclk_data) s1a_rd_e_w2 <= mem_entry_w2[rd_addr_eff];
  always_ff @(posedge aclk_data) s1a_rd_e_w3 <= mem_entry_w3[rd_addr_eff];

  always_ff @(posedge aclk_data) s1a_rd_a_w0 <= mem_aux_w0[rd_addr_eff];
  always_ff @(posedge aclk_data) s1a_rd_a_w1 <= mem_aux_w1[rd_addr_eff];
  always_ff @(posedge aclk_data) s1a_rd_a_w2 <= mem_aux_w2[rd_addr_eff];
  always_ff @(posedge aclk_data) s1a_rd_a_w3 <= mem_aux_w3[rd_addr_eff];

  // Inspection read metadata pipelined one stage so the captured entry (end
  // of file) aligns with the s1a_rd_* registers.
  logic                 s1a_inspect;
  logic [WAY_IDX_W-1:0] s1a_inspect_way;
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      s1a_inspect <= 1'b0;
    end else begin
      s1a_inspect     <= inspect_grant;
      s1a_inspect_way <= inspect_way;
    end
  end

  // Pipelined controls - latched on the same edge as the rdata.
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      s1a_valid <= 1'b0;
    end else begin
      s1a_read_addr   <= s0_read_addr;
      s1a_way_pref    <= s0_way_pref;
      s1a_tag         <= s0_tag;
      s1a_parsed_meta <= s0_parsed_meta;
      s1a_valid       <= s0_valid;
    end
  end

  // ---------------------------------------------------------------------------
  // S1a2: fabric re-register of the per-way reads + controls. The BRAM output
  // register has a slow clk-to-Q that fed straight into the tag/LRU logic; this
  // extra fabric stage gives the tag-compare / victim-selection logic a fast
  // FF source. The extra cycle is covered by the scheduler's in-flight window,
  // so same-bucket atomicity (hence no bypass) still holds. Bit-exact.
  // ---------------------------------------------------------------------------
  // dont_touch keeps these as fabric registers (otherwise Vivado absorbs them
  // into the BRAM output register, defeating the fast-FF decoupling).
  (* dont_touch = "true" *) logic [ENTRY_PACKED_W-1:0] s1a2_rd_e_w0, s1a2_rd_e_w1, s1a2_rd_e_w2, s1a2_rd_e_w3;
  (* dont_touch = "true" *) logic [AUX_PACKED_W-1:0]   s1a2_rd_a_w0, s1a2_rd_a_w1, s1a2_rd_a_w2, s1a2_rd_a_w3;
  logic [BUCKET_IDX_W-1:0]   s1a2_read_addr;
  logic [WAY_IDX_W-1:0]      s1a2_way_pref;
  logic [TAG_W-1:0]          s1a2_tag;
  parsed_meta_t              s1a2_parsed_meta;
  logic                      s1a2_valid;
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) s1a2_valid <= 1'b0;
    else begin
      s1a2_rd_e_w0 <= s1a_rd_e_w0; s1a2_rd_e_w1 <= s1a_rd_e_w1;
      s1a2_rd_e_w2 <= s1a_rd_e_w2; s1a2_rd_e_w3 <= s1a_rd_e_w3;
      s1a2_rd_a_w0 <= s1a_rd_a_w0; s1a2_rd_a_w1 <= s1a_rd_a_w1;
      s1a2_rd_a_w2 <= s1a_rd_a_w2; s1a2_rd_a_w3 <= s1a_rd_a_w3;
      s1a2_read_addr   <= s1a_read_addr;
      s1a2_way_pref    <= s1a_way_pref;
      s1a2_tag         <= s1a_tag;
      s1a2_parsed_meta <= s1a_parsed_meta;
      s1a2_valid       <= s1a_valid;
    end
  end

  // ---------------------------------------------------------------------------
  // S1b: per-way data assembly + tag compare / victim selection (combinational,
  // drives S2 register). No read-during-write bypass (scheduler guarantees
  // same-bucket atomicity).
  // ---------------------------------------------------------------------------
  flow_entry_t [WAYS_PER_BUCKET-1:0] s1b_mem_entry;
  flow_aux_t   [WAYS_PER_BUCKET-1:0] s1b_mem_aux;
  flow_entry_t [WAYS_PER_BUCKET-1:0] s1b_entries;
  flow_aux_t   [WAYS_PER_BUCKET-1:0] s1b_aux;
  logic                              bypass_hit_s2;
  logic                              bypass_hit_s3;
  logic                              bypass_hit_s4;

  // Registered per-way rdata cast back to flow_entry_t / flow_aux_t here
  // (single touch-point for the struct view; everything before this is a
  // flat bit-vector that Vivado can BRAM-infer cleanly).
  always_comb begin
    s1b_mem_entry[0] = flow_entry_t'(s1a2_rd_e_w0);
    s1b_mem_entry[1] = flow_entry_t'(s1a2_rd_e_w1);
    s1b_mem_entry[2] = flow_entry_t'(s1a2_rd_e_w2);
    s1b_mem_entry[3] = flow_entry_t'(s1a2_rd_e_w3);
    s1b_mem_aux[0]   = flow_aux_t'(s1a2_rd_a_w0);
    s1b_mem_aux[1]   = flow_aux_t'(s1a2_rd_a_w1);
    s1b_mem_aux[2]   = flow_aux_t'(s1a2_rd_a_w2);
    s1b_mem_aux[3]   = flow_aux_t'(s1a2_rd_a_w3);
  end

  // Same-bucket atomicity is enforced by the issue scheduler (an in-flight
  // bucket cannot be re-issued until its core writeback has committed), so the
  // BRAM read is always current and NO read-during-write forwarding is needed.
  // The former 3-level S2/S3/S4 bypass network -- which was the timing-critical
  // path -- is therefore removed.
  always_comb begin
    bypass_hit_s2 = 1'b0;
    bypass_hit_s3 = 1'b0;
    bypass_hit_s4 = 1'b0;
    for (int w = 0; w < WAYS_PER_BUCKET; w++) begin
      s1b_entries[w] = s1b_mem_entry[w];
      s1b_aux[w]     = s1b_mem_aux[w];
    end
  end

  logic                   s1b_hit;
  logic [WAY_IDX_W-1:0]   s1b_hit_way;
  logic                   s1b_found_empty;
  logic [WAY_IDX_W-1:0]   s1b_empty_way;
  logic                   s1b_use_lru;       // miss, pref-occupied, no empty -> evict via LRU
  logic [WAY_IDX_W-1:0]   s1b_nonlru_way;    // victim when not using LRU
  logic [TIMESTAMP_W-1:0] lru_min01, lru_min23;
  logic [WAY_IDX_W-1:0]   lru_way01, lru_way23;

  // S1b computes the tag/hit, the empty-way search, and the LRU PAIRWISE mins.
  // The final LRU compare + victim/target_way selection is finished at S2 (so
  // this stage stays shallow). Result is bit-identical to the prior single-stage
  // victim logic, and target_way is still valid at S2 -> timing unchanged.
  always_comb begin
    s1b_hit     = 1'b0;
    s1b_hit_way = '0;
    for (int w = 0; w < WAYS_PER_BUCKET; w++) begin
      if (s1b_entries[w].valid && s1b_entries[w].tag == s1a2_tag) begin
        s1b_hit     = 1'b1;
        s1b_hit_way = WAY_IDX_W'(w);
      end
    end

    s1b_found_empty = 1'b0;
    s1b_empty_way   = '0;
    for (int w = 0; w < WAYS_PER_BUCKET; w++) begin
      if (!s1b_found_empty && !s1b_entries[w].valid) begin
        s1b_empty_way   = WAY_IDX_W'(w);
        s1b_found_empty = 1'b1;
      end
    end

    // Balanced min-of-4, level 0/1 (lowest way index wins ties).
    if (s1b_entries[1].last_timestamp < s1b_entries[0].last_timestamp) begin
      lru_min01 = s1b_entries[1].last_timestamp; lru_way01 = 2'd1;
    end else begin
      lru_min01 = s1b_entries[0].last_timestamp; lru_way01 = 2'd0;
    end
    if (s1b_entries[3].last_timestamp < s1b_entries[2].last_timestamp) begin
      lru_min23 = s1b_entries[3].last_timestamp; lru_way23 = 2'd3;
    end else begin
      lru_min23 = s1b_entries[2].last_timestamp; lru_way23 = 2'd2;
    end

    // Victim when NOT evicting via LRU: preferred way if empty, else first empty.
    s1b_nonlru_way = (!s1b_entries[s1a2_way_pref].valid) ? s1a2_way_pref : s1b_empty_way;
    // Evict via LRU only on a miss with the preferred way occupied and no empty.
    s1b_use_lru    = !s1b_hit && s1b_entries[s1a2_way_pref].valid && !s1b_found_empty;
  end

  flow_entry_t s1b_chosen_entry;
  flow_aux_t   s1b_chosen_aux;
  always_comb begin
    // base_entry/base_aux in the S2 update only consume the chosen value on a
    // HIT (on a miss the update starts from a fresh zero entry / fresh IA ring).
    // So select the hit way unconditionally here; on a miss s1b_hit_way is 0 and
    // the result is unused. This keeps the LRU victim-selection off the wide
    // chosen-entry/aux mux -- victim_way still drives s2_target_way / eviction.
    s1b_chosen_entry = s1b_entries[s1b_hit_way];
    s1b_chosen_aux   = s1b_aux[s1b_hit_way];
  end


  // ---------------------------------------------------------------------------
  // S2 register
  // ---------------------------------------------------------------------------
  parsed_meta_t            s2_parsed_meta;
  logic [BUCKET_IDX_W-1:0] s2_bucket;
  logic [TAG_W-1:0]        s2_tag;
  logic                    s2_valid;
  logic                    s2_hit;
  logic [WAY_IDX_W-1:0]    s2_hit_way;
  flow_entry_t             s2_pre_entry;
  flow_aux_t               s2_pre_aux;
  // LRU/victim partials registered from S1b; the final compare + select happens
  // combinationally below (s2_target_way / s2_eviction_evt).
  logic                    s2_use_lru;
  logic [WAY_IDX_W-1:0]    s2_nonlru_way;
  logic [WAY_IDX_W-1:0]    s2_lru_way01, s2_lru_way23;
  logic [TIMESTAMP_W-1:0]  s2_lru_min01, s2_lru_min23;

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      s2_valid <= 1'b0;
    end else begin
      s2_valid         <= s1a2_valid;
      s2_parsed_meta   <= s1a2_parsed_meta;
      s2_bucket        <= s1a2_read_addr;
      s2_tag           <= s1a2_tag;
      s2_hit           <= s1b_hit;
      s2_hit_way       <= s1b_hit_way;
      s2_pre_entry     <= s1b_chosen_entry;
      s2_pre_aux       <= s1b_chosen_aux;
      s2_use_lru       <= s1b_use_lru;
      s2_nonlru_way    <= s1b_nonlru_way;
      s2_lru_way01     <= lru_way01;
      s2_lru_way23     <= lru_way23;
      s2_lru_min01     <= lru_min01;
      s2_lru_min23     <= lru_min23;
    end
  end

  // Final LRU compare + victim / target-way selection (split from S1b; valid at
  // S2, so timing of every consumer is unchanged and the value is bit-exact).
  logic [WAY_IDX_W-1:0] s2_target_way;
  logic                 s2_eviction_evt;
  logic [WAY_IDX_W-1:0] s2_lru_victim, s2_victim;
  always_comb begin
    s2_lru_victim   = (s2_lru_min23 < s2_lru_min01) ? s2_lru_way23 : s2_lru_way01;
    s2_victim       = s2_use_lru ? s2_lru_victim : s2_nonlru_way;
    s2_target_way   = s2_hit ? s2_hit_way : s2_victim;
    s2_eviction_evt = s2_use_lru;
  end

  // ---------------------------------------------------------------------------
  // S2 update logic (combinational), driving S3 register inputs.
  // Body unchanged from v1.0 -- bit-exact to the golden model.
  // ---------------------------------------------------------------------------
  logic [TIMESTAMP_W-1:0]    delta_cycles_full;
  logic [TIMESTAMP_W-1:0]    delta_cycles_clamped;
  flow_entry_t               base_entry;
  flow_aux_t                 base_aux;
  logic [PKT_COUNT_W:0]      pkt_count_inc;
  logic [BYTE_COUNT_W:0]     byte_count_inc;
  logic [PKT_COUNT_W-1:0]    new_pkt_count;
  logic [BYTE_COUNT_W-1:0]   new_byte_count;
  logic [27:0]               ewma_sample_num;   // dividend for pipe_divu (below)
  logic [IA_W-1:0]           ia_sample_sat;
  logic [IA_W*IA_WINDOW-1:0] updated_samples_flat;
  flow_entry_t               s2_new_entry;
  flow_aux_t                 s2_new_aux;

  function automatic logic [RATE_W-1:0] ewma_update_fn(
    input logic [RATE_W-1:0] prev_v,
    input logic [RATE_W-1:0] samp_v,
    input int                shft
  );
    logic [RATE_W-1:0] diff_u;
    logic [RATE_W-1:0] upd;
    logic [RATE_W:0]   tnt;
    if (samp_v >= prev_v) begin
      diff_u = samp_v - prev_v;
      upd    = diff_u >> shft;
      tnt    = {1'b0, prev_v} + {1'b0, upd};
      return tnt[RATE_W] ? {RATE_W{1'b1}} : tnt[RATE_W-1:0];
    end else begin
      diff_u = prev_v - samp_v;
      upd    = diff_u >> shft;
      return (prev_v >= upd) ? (prev_v - upd) : '0;
    end
  endfunction

  always_comb begin
    if (s2_hit) begin
      delta_cycles_full    = s2_parsed_meta.timestamp_cycles - s2_pre_entry.last_timestamp;
      delta_cycles_clamped = (delta_cycles_full == 32'h0) ? 32'h1 : delta_cycles_full;
    end else begin
      delta_cycles_full    = {16'h0, {IA_W{1'b1}}};
      delta_cycles_clamped = delta_cycles_full;
    end

    if (s2_hit) begin
      base_entry = s2_pre_entry;
      base_aux   = s2_pre_aux;
    end else begin
      base_entry                   = '0;
      base_entry.valid             = 1'b1;
      base_entry.tag               = s2_tag;
      base_entry.last_timestamp    = s2_parsed_meta.timestamp_cycles;
      base_entry.min_inter_arrival = {IA_W{1'b1}};
      base_aux                     = '0;
      for (int s = 0; s < IA_WINDOW; s++) begin
        base_aux.ia_samples[s*IA_W +: IA_W] = {IA_W{1'b1}};
      end
      base_aux.ia_ptr = '0;
    end

    pkt_count_inc  = {1'b0, base_entry.packet_count} + 1'b1;
    byte_count_inc = {1'b0, base_entry.byte_count}
                   + {{(BYTE_COUNT_W+1-16){1'b0}}, s2_parsed_meta.pkt_length_bytes};
    new_pkt_count  = pkt_count_inc[PKT_COUNT_W]   ? {PKT_COUNT_W{1'b1}}   : pkt_count_inc[PKT_COUNT_W-1:0];
    new_byte_count = byte_count_inc[BYTE_COUNT_W] ? {BYTE_COUNT_W{1'b1}} : byte_count_inc[BYTE_COUNT_W-1:0];

    // EWMA-sample divide (ewma_sample_num / delta_cycles_clamped) is now done
    // by the pipelined pipe_divu unit below; here we only form the dividend.
    // The EWMA recurrence is applied after the divider (late-apply), so the
    // core entry written to the main BRAM carries EWMA = 0 (dead). The
    // authoritative EWMA lives in the dedicated mem_ewma store.
    ewma_sample_num  = {12'h0, s2_parsed_meta.pkt_length_bytes} << RATE_FRAC_BITS;

    ia_sample_sat = (delta_cycles_full > {16'h0, {IA_W{1'b1}}})
                    ? {IA_W{1'b1}}
                    : delta_cycles_full[IA_W-1:0];

    updated_samples_flat = base_aux.ia_samples;
    for (int s = 0; s < IA_WINDOW; s++) begin
      if (IA_PTR_W'(s) == base_aux.ia_ptr) begin
        updated_samples_flat[s*IA_W +: IA_W] = ia_sample_sat;
      end
    end

    // min_inter_arrival is a derived (non-recurrent) output: it is the min over
    // the updated IA ring. The min-of-8 tree is moved off the S2 critical path
    // and computed in the late pipeline (er2) from the carried ring; the core
    // store therefore writes min_inter_arrival = 0 (dead, never read back).

    s2_new_entry                     = base_entry;
    s2_new_entry.packet_count        = new_pkt_count;
    s2_new_entry.byte_count          = new_byte_count;
    s2_new_entry.ewma_rate_fast      = '0;   // dead in core store; see mem_ewma
    s2_new_entry.ewma_rate_slow      = '0;
    s2_new_entry.last_timestamp      = s2_parsed_meta.timestamp_cycles;
    s2_new_entry.min_inter_arrival   = '0;   // dead; real min applied at er2

    s2_new_aux.ia_samples = updated_samples_flat;
    s2_new_aux.ia_ptr     = (base_aux.ia_ptr == IA_PTR_W'(IA_WINDOW-1)) ? '0 : (base_aux.ia_ptr + 1'b1);
  end

  // Drive S2 write-side combinationally so S1b bypass can observe the
  // in-flight S2 update.
  assign s2_write_en    = s2_valid;
  assign s2_write_addr  = s2_bucket;
  assign s2_write_way   = s2_target_way;
  assign s2_write_entry = s2_new_entry;
  assign s2_write_aux   = s2_new_aux;

  // ---------------------------------------------------------------------------
  // S3 register: drive module outputs + capture writeback into S4 next.
  // ---------------------------------------------------------------------------
  parsed_meta_t            s3_parsed_meta;
  logic [BUCKET_IDX_W-1:0] s3_bucket_r;
  logic [WAY_IDX_W-1:0]    s3_target_way_r;
  logic                    s3_valid;
  logic                    s3_hit;
  flow_entry_t             s3_new_entry_r;
  flow_aux_t               s3_new_aux_r;
  logic [IA_W-1:0]         s3_inter_arrival;
  logic                    s3_eviction_evt;

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      s3_valid    <= 1'b0;
      s3_write_en <= 1'b0;
    end else begin
      s3_valid         <= s2_valid;
      s3_parsed_meta   <= s2_parsed_meta;
      s3_bucket_r      <= s2_bucket;
      s3_target_way_r  <= s2_target_way;
      s3_hit           <= s2_hit;
      s3_new_entry_r   <= s2_new_entry;
      s3_new_aux_r     <= s2_new_aux;
      s3_inter_arrival <= (delta_cycles_full > {16'h0, {IA_W{1'b1}}})
                          ? {IA_W{1'b1}} : delta_cycles_full[IA_W-1:0];
      s3_eviction_evt  <= s2_eviction_evt;

      s3_write_en      <= s2_valid;
      s3_write_addr    <= s2_bucket;
      s3_write_way     <= s2_target_way;
      s3_write_entry   <= s2_new_entry;
      s3_write_aux     <= s2_new_aux;
    end
  end

  // ---------------------------------------------------------------------------
  // S4 register: 1-cycle writeback delay slot. The BRAM commit fires on
  // the edge AFTER S4 latches, giving the S1b bypass network enough
  // coverage to forward in-flight updates that the registered read at
  // edge (T-1)->T did not observe.
  // ---------------------------------------------------------------------------
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      s4_write_en <= 1'b0;
    end else begin
      s4_write_en    <= s3_write_en;
      s4_write_addr  <= s3_write_addr;
      s4_write_way   <= s3_write_way;
      s4_write_entry <= s3_write_entry;
      s4_write_aux   <= s3_write_aux;
    end
  end

  // The single unified write port per sub-array is implemented after the clear
  // FSM (below): the S4 writeback and the clear walker share ONE write port
  // -> Vivado infers a clean simple-dual-port BRAM (1 write + the cycle-stolen
  // read above).

  // ===========================================================================
  // Pipelined EWMA-sample divide + late EWMA apply.
  //
  // The (len<<12)/delta divide that feeds the EWMA recurrence is the only long
  // combinational path in this module. It is moved into a fully-pipelined
  // pipe_divu (II=1, one quotient bit per stage). Every other entry field is
  // still produced by the S2 datapath above at the original latency and
  // committed to the core entry BRAM at S4 -- unchanged and bit-exact. Only the
  // two EWMA fields are deferred: they are applied after the divider, reading
  // their previous value from the dedicated mem_ewma store with a 3-level
  // bypass that mirrors the core S1b bypass, so back-to-back same-flow packets
  // stay bit-exact. Every module output is driven from the apply stage (er3) so
  // they remain mutually aligned; the top's delay matching is relative, so the
  // uniform extra latency is transparent there.
  // ===========================================================================

  // Side-band payload carried alongside the divide so the apply stage can drive
  // all outputs and finish the EWMA recurrence. core_entry carries EWMA = 0.
  typedef struct packed {
    flow_entry_t               core_entry;
    parsed_meta_t              pmeta;
    logic [BUCKET_IDX_W-1:0]   bucket;
    logic [WAY_IDX_W-1:0]      way;
    logic                      hit;
    logic                      evict;
    logic [IA_W-1:0]           ia_cycles;
    logic [IA_W*IA_WINDOW-1:0] ring;        // updated IA ring; min taken at er2
  } div_payload_t;

  logic [IA_W-1:0] s2_inter_arrival;
  assign s2_inter_arrival = (delta_cycles_full > {16'h0, {IA_W{1'b1}}})
                            ? {IA_W{1'b1}} : delta_cycles_full[IA_W-1:0];

  div_payload_t s2_div_payload;
  always_comb begin
    s2_div_payload            = '0;
    s2_div_payload.core_entry = s2_new_entry;
    s2_div_payload.pmeta      = s2_parsed_meta;
    s2_div_payload.bucket     = s2_bucket;
    s2_div_payload.way        = s2_target_way;
    s2_div_payload.hit        = s2_hit;
    s2_div_payload.evict      = s2_eviction_evt;
    s2_div_payload.ia_cycles  = s2_inter_arrival;
    s2_div_payload.ring       = s2_new_aux.ia_samples;
  end

  logic                            div_out_valid;
  logic [27:0]                     div_quotient;
  logic [$bits(div_payload_t)-1:0] div_payload_flat;
  div_payload_t                    div_payload_out;

  pipe_divu #(
    .DIVIDEND_W (28),
    .DIVISOR_W  (TIMESTAMP_W),
    .PAYLOAD_W  ($bits(div_payload_t))
  ) u_ewma_div (
    .aclk        (aclk_data),
    .aresetn     (aresetn_data),
    .in_valid    (s2_valid),
    .dividend    (ewma_sample_num),
    .divisor     (delta_cycles_clamped),
    .payload_in  (s2_div_payload),
    .out_valid   (div_out_valid),
    .quotient    (div_quotient),
    .payload_out (div_payload_flat)
  );
  assign div_payload_out = div_payload_t'(div_payload_flat);

  // In-flight EWMA writeback record (mirrors s2/s3/s4 core write records).
  typedef struct packed {
    logic                    en;
    logic [BUCKET_IDX_W-1:0] bucket;
    logic [WAY_IDX_W-1:0]    way;
    logic [EWMA_PAIR_W-1:0]  data;       // {fast, slow}
  } ewma_wr_t;
  ewma_wr_t ewmaw_a, ewmaw_b, ewmaw_c;

  // --- er1 (= s1a-equiv): registered EWMA read + carried controls ---
  logic                   er1_valid;
  logic [27:0]            er1_quot;
  div_payload_t           er1_payload;
  logic [EWMA_PAIR_W-1:0] er1_rd_w0, er1_rd_w1, er1_rd_w2, er1_rd_w3;

  always_ff @(posedge aclk_data) er1_rd_w0 <= mem_ewma_w0[div_payload_out.bucket];
  always_ff @(posedge aclk_data) er1_rd_w1 <= mem_ewma_w1[div_payload_out.bucket];
  always_ff @(posedge aclk_data) er1_rd_w2 <= mem_ewma_w2[div_payload_out.bucket];
  always_ff @(posedge aclk_data) er1_rd_w3 <= mem_ewma_w3[div_payload_out.bucket];

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) er1_valid <= 1'b0; else er1_valid <= div_out_valid;
    er1_quot    <= div_quotient;
    er1_payload <= div_payload_out;
  end

  // --- er1b (= s1b-equiv): way mux + 3-level bypass -> base EWMA ---
  logic [EWMA_PAIR_W-1:0] er1_rd_sel;
  always_comb begin
    case (er1_payload.way)
      2'd0: er1_rd_sel = er1_rd_w0;
      2'd1: er1_rd_sel = er1_rd_w1;
      2'd2: er1_rd_sel = er1_rd_w2;
      default: er1_rd_sel = er1_rd_w3;
    endcase
  end

  logic [EWMA_PAIR_W-1:0] er1_bypassed;
  always_comb begin
    er1_bypassed = er1_rd_sel;
    if (ewmaw_a.en && ewmaw_a.bucket == er1_payload.bucket && ewmaw_a.way == er1_payload.way)
      er1_bypassed = ewmaw_a.data;
    else if (ewmaw_b.en && ewmaw_b.bucket == er1_payload.bucket && ewmaw_b.way == er1_payload.way)
      er1_bypassed = ewmaw_b.data;
    else if (ewmaw_c.en && ewmaw_c.bucket == er1_payload.bucket && ewmaw_c.way == er1_payload.way)
      er1_bypassed = ewmaw_c.data;
  end

  // On a miss the flow is new -> base EWMA = 0 (matches golden base_entry = 0).
  logic [EWMA_PAIR_W-1:0] base_ewma_sel;
  assign base_ewma_sel = er1_payload.hit ? er1_bypassed : '0;

  // --- er2 (= s2-equiv): register base EWMA, compute new EWMA, drive write ---
  logic                   er2_valid;
  logic [27:0]            er2_quot;
  div_payload_t           er2_payload;
  logic [EWMA_PAIR_W-1:0] er2_base_ewma;

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) er2_valid <= 1'b0; else er2_valid <= er1_valid;
    er2_quot      <= er1_quot;
    er2_payload   <= er1_payload;
    er2_base_ewma <= base_ewma_sel;
  end

  logic [RATE_W-1:0] er2_sample, er2_new_fast, er2_new_slow;
  always_comb begin
    er2_sample   = (er2_quot > 28'h0FF_FFFF) ? {RATE_W{1'b1}} : er2_quot[RATE_W-1:0];
    er2_new_fast = ewma_update_fn(er2_base_ewma[2*RATE_W-1:RATE_W], er2_sample, EWMA_FAST_SHIFT);
    er2_new_slow = ewma_update_fn(er2_base_ewma[RATE_W-1:0],        er2_sample, EWMA_SLOW_SHIFT);
  end

  always_comb begin
    ewmaw_a.en     = er2_valid;
    ewmaw_a.bucket = er2_payload.bucket;
    ewmaw_a.way    = er2_payload.way;
    ewmaw_a.data   = {er2_new_fast, er2_new_slow};
  end

  // Deferred min_inter_arrival: min over the carried (updated) IA ring, off the
  // S2 critical path. Balanced min-of-8 tree (3 levels) -- min is associative so
  // it is bit-identical to the original sequential new_min_ia. Assumes
  // IA_WINDOW == 8.
  logic [IA_W-1:0] mia_l0_0, mia_l0_1, mia_l0_2, mia_l0_3, mia_l1_0, mia_l1_1;
  function automatic logic [IA_W-1:0] min2(input logic [IA_W-1:0] a, input logic [IA_W-1:0] b);
    return (b < a) ? b : a;
  endfunction
  always_comb begin
    mia_l0_0 = min2(er2_payload.ring[0*IA_W +: IA_W], er2_payload.ring[1*IA_W +: IA_W]);
    mia_l0_1 = min2(er2_payload.ring[2*IA_W +: IA_W], er2_payload.ring[3*IA_W +: IA_W]);
    mia_l0_2 = min2(er2_payload.ring[4*IA_W +: IA_W], er2_payload.ring[5*IA_W +: IA_W]);
    mia_l0_3 = min2(er2_payload.ring[6*IA_W +: IA_W], er2_payload.ring[7*IA_W +: IA_W]);
    mia_l1_0 = min2(mia_l0_0, mia_l0_1);
    mia_l1_1 = min2(mia_l0_2, mia_l0_3);
    // level-2 (final) min is taken AFTER the er3 register (below) to keep the
    // er2 min tree to two levels. min is associative -> bit-exact.
  end

  // --- er3 (= s3-equiv): register new EWMA + payload, DRIVE OUTPUTS ---
  logic              er3_valid;
  div_payload_t      er3_payload;
  logic [RATE_W-1:0] er3_new_fast, er3_new_slow;
  logic [IA_W-1:0]   er3_mia_l1_0, er3_mia_l1_1;
  logic [IA_W-1:0]   er3_min_ia;
  assign er3_min_ia = min2(er3_mia_l1_0, er3_mia_l1_1);   // final min, post-register

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      er3_valid  <= 1'b0;
      ewmaw_b.en <= 1'b0;
    end else begin
      er3_valid    <= er2_valid;
      er3_payload  <= er2_payload;
      er3_new_fast <= er2_new_fast;
      er3_new_slow <= er2_new_slow;
      er3_mia_l1_0 <= mia_l1_0;
      er3_mia_l1_1 <= mia_l1_1;
      ewmaw_b      <= ewmaw_a;
    end
  end

  // --- er4 (= s4-equiv): writeback delay slot ---
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) ewmaw_c.en <= 1'b0;
    else               ewmaw_c    <= ewmaw_b;
  end

  // (EWMA store write port is implemented at the end of the module, after the
  // clear FSM, so it can share the clear walker -- see mem_ewma write block.)

  // Outputs (driven from the apply stage er3; EWMA fields overridden with the
  // late-applied values).
  flow_entry_t er3_entry_out;
  always_comb begin
    er3_entry_out                  = er3_payload.core_entry;
    er3_entry_out.ewma_rate_fast   = er3_new_fast;
    er3_entry_out.ewma_rate_slow   = er3_new_slow;
    er3_entry_out.min_inter_arrival = er3_min_ia;
  end

  assign entry_out                   = er3_entry_out;
  assign hit_bucket_out              = er3_payload.bucket;
  assign hit_way_out                 = er3_payload.way;
  assign entry_valid_out             = er3_valid;
  assign hit_out                     = er3_payload.hit;
  assign inter_arrival_cycles_out    = er3_payload.ia_cycles;
  assign parsed_meta_dly             = er3_payload.pmeta;
  assign min_inter_arrival_out       = er3_min_ia;
  assign min_inter_arrival_valid_out = er3_valid;

  // ---------------------------------------------------------------------------
  // Eviction counter.
  // ---------------------------------------------------------------------------
  logic [31:0] evict_count_r;
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      evict_count_r <= 32'h0;
    end else if (er3_valid && er3_payload.evict) begin
      evict_count_r <= (evict_count_r == 32'hFFFFFFFF) ? evict_count_r : (evict_count_r + 1);
    end
  end
  assign eviction_count = evict_count_r;

  // ---------------------------------------------------------------------------
  // Flow inspection (best-effort): the cycle-stolen read scheduled in S1a
  // lands in s1a_rd_* one cycle later; capture the selected way / halfbank
  // here. sel_entry_valid_strobe pulses when the captured value is valid. No
  // dedicated BRAM read port is used (the read shares the datapath port).
  // ---------------------------------------------------------------------------
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      sel_entry_valid_strobe <= 1'b0;
    end else begin
      sel_entry_valid_strobe <= s1a_inspect;
      if (s1a_inspect) begin
        case (s1a_inspect_way)
          2'd0: sel_entry <= flow_entry_t'(s1a_rd_e_w0);
          2'd1: sel_entry <= flow_entry_t'(s1a_rd_e_w1);
          2'd2: sel_entry <= flow_entry_t'(s1a_rd_e_w2);
          default: sel_entry <= flow_entry_t'(s1a_rd_e_w3);
        endcase
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Debug peek for the microburst screenshot: write-snoop the EWMA fields of
  // the selected burst flow as they commit (no BRAM read port).
  // ---------------------------------------------------------------------------
  always_ff @(posedge aclk_data) begin
    if (s4_write_en && s4_write_addr == burst_flow_bucket
                    && s4_write_way  == burst_flow_way) begin
      burst_flow_ewma_fast <= s4_write_entry.ewma_rate_fast;
      burst_flow_ewma_slow <= s4_write_entry.ewma_rate_slow;
    end
  end

  // ---------------------------------------------------------------------------
  // Wave-friendly named signals.
  // ---------------------------------------------------------------------------
  logic [PKT_COUNT_W-1:0] packet_count_read;
  logic [PKT_COUNT_W-1:0] packet_count_writeback;
  assign packet_count_read      = s2_pre_entry.packet_count;
  assign packet_count_writeback = s2_new_entry.packet_count;

  // ---------------------------------------------------------------------------
  // Clear flow table: invalidate all entries on a clear pulse via a
  // multi-cycle walker. One bucket per cycle, all 4 ways in parallel.
  // Total clear time = NUM_BUCKETS cycles (~10 us at 400 MHz). Host
  // must hold enable=0 during the clear; this isn't enforced in
  // hardware (simply skipped if host violates).
  // ---------------------------------------------------------------------------
  logic                    clear_in_progress;
  logic [BUCKET_IDX_W-1:0] clear_addr;

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      clear_in_progress <= 1'b0;
      clear_addr        <= '0;
    end else if (clear_flow_table && !clear_in_progress) begin
      clear_in_progress <= 1'b1;
      clear_addr        <= '0;
    end else if (clear_in_progress) begin
      if (clear_addr == BUCKET_IDX_W'(NUM_BUCKETS-1)) begin
        clear_in_progress <= 1'b0;
      end
      clear_addr <= clear_addr + 1'b1;
    end
  end

  // ---------------------------------------------------------------------------
  // Unified memory write port (one always_ff drives every sub-array): the
  // clear walker has priority; otherwise the S4 writeback commits. The two are
  // temporally exclusive (host holds enable=0 during a clear, so s4_write_en is
  // 0 then), so behavior is identical to the previous split write/clear blocks.
  // Because each sub-array is now written from exactly one always_ff and read
  // from exactly one always_ff, Vivado infers a clean simple-dual-port BRAM.
  // ---------------------------------------------------------------------------
  always_ff @(posedge aclk_data) begin
    if (clear_in_progress) begin
      mem_entry_w0[clear_addr] <= '0;
      mem_entry_w1[clear_addr] <= '0;
      mem_entry_w2[clear_addr] <= '0;
      mem_entry_w3[clear_addr] <= '0;
      mem_aux_w0[clear_addr]   <= '0;
      mem_aux_w1[clear_addr]   <= '0;
      mem_aux_w2[clear_addr]   <= '0;
      mem_aux_w3[clear_addr]   <= '0;
    end else if (s4_write_en) begin
      case (s4_write_way)
        2'd0: begin mem_entry_w0[s4_write_addr] <= s4_write_entry; mem_aux_w0[s4_write_addr] <= s4_write_aux; end
        2'd1: begin mem_entry_w1[s4_write_addr] <= s4_write_entry; mem_aux_w1[s4_write_addr] <= s4_write_aux; end
        2'd2: begin mem_entry_w2[s4_write_addr] <= s4_write_entry; mem_aux_w2[s4_write_addr] <= s4_write_aux; end
        default: begin mem_entry_w3[s4_write_addr] <= s4_write_entry; mem_aux_w3[s4_write_addr] <= s4_write_aux; end
      endcase
    end
  end

  // EWMA store write port (clear has priority, mirroring the core store). One
  // always_ff per sub-array + the registered read above -> clean 1W/1R BRAM.
  always_ff @(posedge aclk_data) begin
    if (clear_in_progress) begin
      mem_ewma_w0[clear_addr] <= '0;
      mem_ewma_w1[clear_addr] <= '0;
      mem_ewma_w2[clear_addr] <= '0;
      mem_ewma_w3[clear_addr] <= '0;
    end else if (ewmaw_c.en) begin
      case (ewmaw_c.way)
        2'd0: mem_ewma_w0[ewmaw_c.bucket] <= ewmaw_c.data;
        2'd1: mem_ewma_w1[ewmaw_c.bucket] <= ewmaw_c.data;
        2'd2: mem_ewma_w2[ewmaw_c.bucket] <= ewmaw_c.data;
        default: mem_ewma_w3[ewmaw_c.bucket] <= ewmaw_c.data;
      endcase
    end
  end

endmodule : flow_table_stats_engine
