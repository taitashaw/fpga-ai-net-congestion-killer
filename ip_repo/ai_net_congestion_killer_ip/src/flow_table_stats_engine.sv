// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// flow_table_stats_engine
//
// 4096-bucket x 4-way flow table. Bit-exact to python/golden_model.py's
// FlowTable + process_packet logic.
//
// Pipeline (4 stages):
//   S0: capture {bucket_idx, way_pref, tag, parsed_meta} from hash
//   S1: read all 4 ways combinationally; bypass S2 / S3 in-flight;
//       tag compare; choose hit_way or victim_way; capture into S2
//   S2: combinational update of selected entry (saturating counters,
//       EWMA, sliding-min IA), register new_entry / new_aux into S3
//   S3: write back to memories; emit entry_out + min_inter_arrival
//
// Storage: 4 ways x 4096 buckets of (entry, aux). Aux holds the 8-
// sample sliding-min ring buffer plus the 3-bit pointer.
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
  // Storage. Vivado synthesis caps a single SV variable at 1 Mbit during
  // elaboration. A single [WAYS][NUM_BUCKETS] of flow_entry_t (4 Mbits)
  // exceeds this; even per-way (1.05 Mbits) is over. The arrays are
  // therefore split per-way AND per-half-bucket-bank into eight
  // 524288-bit sub-arrays. The wrapper functions below hide the split
  // from the rest of the module so the access logic is unchanged.
  //
  // ram_style = "block" forces BRAM mapping.
  // ---------------------------------------------------------------------------
  localparam int HALF_BUCKETS  = NUM_BUCKETS / 2;
  localparam int HALF_IDX_W    = $clog2(HALF_BUCKETS);

  (* ram_style = "block" *) flow_entry_t mem_entry_w0_lo [HALF_BUCKETS-1:0];
  (* ram_style = "block" *) flow_entry_t mem_entry_w0_hi [HALF_BUCKETS-1:0];
  (* ram_style = "block" *) flow_entry_t mem_entry_w1_lo [HALF_BUCKETS-1:0];
  (* ram_style = "block" *) flow_entry_t mem_entry_w1_hi [HALF_BUCKETS-1:0];
  (* ram_style = "block" *) flow_entry_t mem_entry_w2_lo [HALF_BUCKETS-1:0];
  (* ram_style = "block" *) flow_entry_t mem_entry_w2_hi [HALF_BUCKETS-1:0];
  (* ram_style = "block" *) flow_entry_t mem_entry_w3_lo [HALF_BUCKETS-1:0];
  (* ram_style = "block" *) flow_entry_t mem_entry_w3_hi [HALF_BUCKETS-1:0];

  // The aux memory per way (4096 × 144 = 589 K) just fits under 1 M, so
  // it only needs a per-way split, not a halfbank split.
  (* ram_style = "block" *) flow_aux_t   mem_aux_w0 [NUM_BUCKETS-1:0];
  (* ram_style = "block" *) flow_aux_t   mem_aux_w1 [NUM_BUCKETS-1:0];
  (* ram_style = "block" *) flow_aux_t   mem_aux_w2 [NUM_BUCKETS-1:0];
  (* ram_style = "block" *) flow_aux_t   mem_aux_w3 [NUM_BUCKETS-1:0];

  // --- Read helpers: (way, full_bucket) -> entry
  function automatic flow_entry_t read_mem_entry(
    input logic [WAY_IDX_W-1:0]    way_idx,
    input logic [BUCKET_IDX_W-1:0] b_idx
  );
    logic [HALF_IDX_W-1:0] b_lo;
    logic                  hb;
    b_lo = b_idx[HALF_IDX_W-1:0];
    hb   = b_idx[BUCKET_IDX_W-1];
    case ({way_idx, hb})
      3'd0: return mem_entry_w0_lo[b_lo];
      3'd1: return mem_entry_w0_hi[b_lo];
      3'd2: return mem_entry_w1_lo[b_lo];
      3'd3: return mem_entry_w1_hi[b_lo];
      3'd4: return mem_entry_w2_lo[b_lo];
      3'd5: return mem_entry_w2_hi[b_lo];
      3'd6: return mem_entry_w3_lo[b_lo];
      default: return mem_entry_w3_hi[b_lo];
    endcase
  endfunction

  function automatic flow_aux_t read_mem_aux(
    input logic [WAY_IDX_W-1:0]    way_idx,
    input logic [BUCKET_IDX_W-1:0] b_idx
  );
    case (way_idx)
      2'd0: return mem_aux_w0[b_idx];
      2'd1: return mem_aux_w1[b_idx];
      2'd2: return mem_aux_w2[b_idx];
      default: return mem_aux_w3[b_idx];
    endcase
  endfunction

  // Initialize all banks to zero so the first packet of every flow gets
  // a clean miss.
  initial begin
    for (int b = 0; b < HALF_BUCKETS; b++) begin
      mem_entry_w0_lo[b] = '0; mem_entry_w0_hi[b] = '0;
      mem_entry_w1_lo[b] = '0; mem_entry_w1_hi[b] = '0;
      mem_entry_w2_lo[b] = '0; mem_entry_w2_hi[b] = '0;
      mem_entry_w3_lo[b] = '0; mem_entry_w3_hi[b] = '0;
    end
    for (int b = 0; b < NUM_BUCKETS; b++) begin
      mem_aux_w0[b] = '0; mem_aux_w1[b] = '0;
      mem_aux_w2[b] = '0; mem_aux_w3[b] = '0;
    end
  end

  // ---------------------------------------------------------------------------
  // S0 register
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
      s0_read_addr   <= bucket_idx;
      s0_way_pref    <= way_pref;
      s0_tag         <= tag;
      s0_parsed_meta <= parsed_meta;
      s0_valid       <= hash_valid;
    end
  end

  // ---------------------------------------------------------------------------
  // S2 and S3 write-side state (declared up front so bypass in S1 can
  // see them combinationally).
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

  // ---------------------------------------------------------------------------
  // S1: read + bypass + tag compare (combinational)
  // ---------------------------------------------------------------------------
  flow_entry_t [WAYS_PER_BUCKET-1:0] s1_entries;
  flow_aux_t   [WAYS_PER_BUCKET-1:0] s1_aux;
  logic                              bypass_hit_s2;
  logic                              bypass_hit_s3;

  always_comb begin
    bypass_hit_s2 = 1'b0;
    bypass_hit_s3 = 1'b0;
    for (int w = 0; w < WAYS_PER_BUCKET; w++) begin
      s1_entries[w] = read_mem_entry(WAY_IDX_W'(w), s0_read_addr);
      s1_aux[w]     = read_mem_aux  (WAY_IDX_W'(w), s0_read_addr);
      if (s2_write_en && s2_write_addr == s0_read_addr && s2_write_way == WAY_IDX_W'(w)) begin
        s1_entries[w] = s2_write_entry;
        s1_aux[w]     = s2_write_aux;
        bypass_hit_s2 = 1'b1;
      end else if (s3_write_en && s3_write_addr == s0_read_addr && s3_write_way == WAY_IDX_W'(w)) begin
        s1_entries[w] = s3_write_entry;
        s1_aux[w]     = s3_write_aux;
        bypass_hit_s3 = 1'b1;
      end
    end
  end

  logic                  s1_hit;
  logic [WAY_IDX_W-1:0]  s1_hit_way;
  logic [WAY_IDX_W-1:0]  s1_victim_way;
  logic                  s1_eviction_needed;
  logic                  s1_found_empty;
  logic [TIMESTAMP_W-1:0] s1_best_ts;

  always_comb begin
    s1_hit             = 1'b0;
    s1_hit_way         = '0;
    s1_found_empty     = 1'b0;
    s1_best_ts         = '0;
    for (int w = 0; w < WAYS_PER_BUCKET; w++) begin
      if (s1_entries[w].valid && s1_entries[w].tag == s0_tag) begin
        s1_hit     = 1'b1;
        s1_hit_way = WAY_IDX_W'(w);
      end
    end

    s1_victim_way      = s0_way_pref;
    s1_eviction_needed = 1'b0;
    if (!s1_hit) begin
      if (!s1_entries[s0_way_pref].valid) begin
        s1_victim_way = s0_way_pref;
      end else begin
        for (int w = 0; w < WAYS_PER_BUCKET; w++) begin
          if (!s1_found_empty && !s1_entries[w].valid) begin
            s1_victim_way   = WAY_IDX_W'(w);
            s1_found_empty  = 1'b1;
          end
        end
        if (!s1_found_empty) begin
          s1_eviction_needed = 1'b1;
          s1_best_ts         = s1_entries[0].last_timestamp;
          s1_victim_way      = '0;
          for (int w = 1; w < WAYS_PER_BUCKET; w++) begin
            if (s1_entries[w].last_timestamp < s1_best_ts) begin
              s1_best_ts    = s1_entries[w].last_timestamp;
              s1_victim_way = WAY_IDX_W'(w);
            end
          end
        end
      end
    end
  end

  flow_entry_t s1_chosen_entry;
  flow_aux_t   s1_chosen_aux;
  always_comb begin
    s1_chosen_entry = s1_hit ? s1_entries[s1_hit_way] : s1_entries[s1_victim_way];
    s1_chosen_aux   = s1_hit ? s1_aux[s1_hit_way]    : s1_aux[s1_victim_way];
  end

  // ---------------------------------------------------------------------------
  // S2 register
  // ---------------------------------------------------------------------------
  parsed_meta_t          s2_parsed_meta;
  logic [BUCKET_IDX_W-1:0] s2_bucket;
  logic [TAG_W-1:0]        s2_tag;
  logic                    s2_valid;
  logic                    s2_hit;
  logic [WAY_IDX_W-1:0]    s2_target_way;
  flow_entry_t             s2_pre_entry;
  flow_aux_t               s2_pre_aux;
  logic                    s2_eviction_evt;

  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      s2_valid <= 1'b0;
    end else begin
      s2_valid        <= s0_valid;
      s2_parsed_meta  <= s0_parsed_meta;
      s2_bucket       <= s0_read_addr;
      s2_tag          <= s0_tag;
      s2_hit          <= s1_hit;
      s2_target_way   <= s1_hit ? s1_hit_way : s1_victim_way;
      s2_pre_entry    <= s1_chosen_entry;
      s2_pre_aux      <= s1_chosen_aux;
      s2_eviction_evt <= s1_eviction_needed;
    end
  end

  // ---------------------------------------------------------------------------
  // S2 update logic (combinational), driving S3 register inputs.
  // ---------------------------------------------------------------------------
  logic [TIMESTAMP_W-1:0]  delta_cycles_full;
  logic [TIMESTAMP_W-1:0]  delta_cycles_clamped;
  flow_entry_t             base_entry;
  flow_aux_t               base_aux;
  logic [PKT_COUNT_W:0]    pkt_count_inc;
  logic [BYTE_COUNT_W:0]   byte_count_inc;
  logic [PKT_COUNT_W-1:0]  new_pkt_count;
  logic [BYTE_COUNT_W-1:0] new_byte_count;
  logic [27:0]             ewma_sample_num;
  logic [27:0]             ewma_sample_quot;
  logic [RATE_W-1:0]       ewma_sample;
  logic [RATE_W-1:0]       new_ewma_fast;
  logic [RATE_W-1:0]       new_ewma_slow;
  logic [IA_W-1:0]         ia_sample_sat;
  logic [IA_W*IA_WINDOW-1:0] updated_samples_flat;
  logic [IA_W-1:0]         new_min_ia;
  flow_entry_t             s2_new_entry;
  flow_aux_t               s2_new_aux;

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
    // delta_cycles
    if (s2_hit) begin
      delta_cycles_full    = s2_parsed_meta.timestamp_cycles - s2_pre_entry.last_timestamp;
      delta_cycles_clamped = (delta_cycles_full == 32'h0) ? 32'h1 : delta_cycles_full;
    end else begin
      // First packet on this flow: golden model sets delta = IA_MAX.
      delta_cycles_full    = {16'h0, {IA_W{1'b1}}};
      delta_cycles_clamped = delta_cycles_full;
    end

    // base entry / aux: on miss, start fresh.
    if (s2_hit) begin
      base_entry = s2_pre_entry;
      base_aux   = s2_pre_aux;
    end else begin
      base_entry                 = '0;
      base_entry.valid           = 1'b1;
      base_entry.tag             = s2_tag;
      base_entry.last_timestamp  = s2_parsed_meta.timestamp_cycles;
      base_entry.min_inter_arrival = {IA_W{1'b1}};
      base_aux                   = '0;
      for (int s = 0; s < IA_WINDOW; s++) begin
        base_aux.ia_samples[s*IA_W +: IA_W] = {IA_W{1'b1}};
      end
      base_aux.ia_ptr = '0;
    end

    // Saturating counters.
    pkt_count_inc  = {1'b0, base_entry.packet_count} + 1'b1;
    byte_count_inc = {1'b0, base_entry.byte_count}
                   + {{(BYTE_COUNT_W+1-16){1'b0}}, s2_parsed_meta.pkt_length_bytes};
    new_pkt_count  = pkt_count_inc[PKT_COUNT_W]   ? {PKT_COUNT_W{1'b1}}   : pkt_count_inc[PKT_COUNT_W-1:0];
    new_byte_count = byte_count_inc[BYTE_COUNT_W] ? {BYTE_COUNT_W{1'b1}} : byte_count_inc[BYTE_COUNT_W-1:0];

    // EWMA sample = (length << 12) / delta_cycles_clamped, saturating.
    ewma_sample_num  = {12'h0, s2_parsed_meta.pkt_length_bytes} << RATE_FRAC_BITS;
    ewma_sample_quot = ewma_sample_num / delta_cycles_clamped;
    ewma_sample      = (ewma_sample_quot > {{(28-RATE_W){1'b0}}, {RATE_W{1'b1}}})
                       ? {RATE_W{1'b1}} : ewma_sample_quot[RATE_W-1:0];

    new_ewma_fast = ewma_update_fn(base_entry.ewma_rate_fast, ewma_sample, EWMA_FAST_SHIFT);
    new_ewma_slow = ewma_update_fn(base_entry.ewma_rate_slow, ewma_sample, EWMA_SLOW_SHIFT);

    // Sliding-min IA window.
    ia_sample_sat = (delta_cycles_full > {16'h0, {IA_W{1'b1}}})
                    ? {IA_W{1'b1}}
                    : delta_cycles_full[IA_W-1:0];

    updated_samples_flat = base_aux.ia_samples;
    for (int s = 0; s < IA_WINDOW; s++) begin
      if (IA_PTR_W'(s) == base_aux.ia_ptr) begin
        updated_samples_flat[s*IA_W +: IA_W] = ia_sample_sat;
      end
    end

    new_min_ia = updated_samples_flat[0 +: IA_W];
    for (int s = 1; s < IA_WINDOW; s++) begin
      if (updated_samples_flat[s*IA_W +: IA_W] < new_min_ia) begin
        new_min_ia = updated_samples_flat[s*IA_W +: IA_W];
      end
    end

    // Build post-update entry / aux.
    s2_new_entry                   = base_entry;
    s2_new_entry.packet_count      = new_pkt_count;
    s2_new_entry.byte_count        = new_byte_count;
    s2_new_entry.ewma_rate_fast    = new_ewma_fast;
    s2_new_entry.ewma_rate_slow    = new_ewma_slow;
    s2_new_entry.last_timestamp    = s2_parsed_meta.timestamp_cycles;
    s2_new_entry.min_inter_arrival = new_min_ia;

    s2_new_aux.ia_samples = updated_samples_flat;
    s2_new_aux.ia_ptr     = (base_aux.ia_ptr == IA_PTR_W'(IA_WINDOW-1)) ? '0 : (base_aux.ia_ptr + 1'b1);
  end

  // Drive S2 write-side combinationally so S1 bypass can see in-flight S2.
  assign s2_write_en    = s2_valid;
  assign s2_write_addr  = s2_bucket;
  assign s2_write_way   = s2_target_way;
  assign s2_write_entry = s2_new_entry;
  assign s2_write_aux   = s2_new_aux;

  // ---------------------------------------------------------------------------
  // S3 register: actual writeback + outputs.
  // ---------------------------------------------------------------------------
  parsed_meta_t           s3_parsed_meta;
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
      s3_valid <= 1'b0;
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

      // Write-back drivers for the bypass network.
      s3_write_en      <= s2_valid;
      s3_write_addr    <= s2_bucket;
      s3_write_way     <= s2_target_way;
      s3_write_entry   <= s2_new_entry;
      s3_write_aux     <= s2_new_aux;
    end
  end

  // Memory write commits at S3 (one cycle after S2 update). Way + half
  // bank are decoded explicitly so each per-bank array gets its own
  // write port (which is what BRAM inference needs).
  logic [HALF_IDX_W-1:0] s3_write_addr_lo;
  logic                  s3_write_hb;
  assign s3_write_addr_lo = s3_write_addr[HALF_IDX_W-1:0];
  assign s3_write_hb      = s3_write_addr[BUCKET_IDX_W-1];

  always_ff @(posedge aclk_data) begin
    if (s3_write_en) begin
      // mem_entry: 8 banks, choose by way + halfbank.
      case ({s3_write_way, s3_write_hb})
        3'd0: mem_entry_w0_lo[s3_write_addr_lo] <= s3_write_entry;
        3'd1: mem_entry_w0_hi[s3_write_addr_lo] <= s3_write_entry;
        3'd2: mem_entry_w1_lo[s3_write_addr_lo] <= s3_write_entry;
        3'd3: mem_entry_w1_hi[s3_write_addr_lo] <= s3_write_entry;
        3'd4: mem_entry_w2_lo[s3_write_addr_lo] <= s3_write_entry;
        3'd5: mem_entry_w2_hi[s3_write_addr_lo] <= s3_write_entry;
        3'd6: mem_entry_w3_lo[s3_write_addr_lo] <= s3_write_entry;
        3'd7: mem_entry_w3_hi[s3_write_addr_lo] <= s3_write_entry;
      endcase
      // mem_aux: 4 banks, way only.
      case (s3_write_way)
        2'd0: mem_aux_w0[s3_write_addr] <= s3_write_aux;
        2'd1: mem_aux_w1[s3_write_addr] <= s3_write_aux;
        2'd2: mem_aux_w2[s3_write_addr] <= s3_write_aux;
        2'd3: mem_aux_w3[s3_write_addr] <= s3_write_aux;
      endcase
    end
  end

  // Outputs.
  assign entry_out                  = s3_new_entry_r;
  assign hit_bucket_out             = s3_bucket_r;
  assign hit_way_out                = s3_target_way_r;
  assign entry_valid_out            = s3_valid;
  assign hit_out                    = s3_hit;
  assign inter_arrival_cycles_out   = s3_inter_arrival;
  assign parsed_meta_dly            = s3_parsed_meta;
  assign min_inter_arrival_out      = s3_new_entry_r.min_inter_arrival;
  assign min_inter_arrival_valid_out = s3_valid;

  // ---------------------------------------------------------------------------
  // Eviction counter.
  // ---------------------------------------------------------------------------
  logic [31:0] evict_count_r;
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      evict_count_r <= 32'h0;
    end else if (s3_valid && s3_eviction_evt) begin
      evict_count_r <= (evict_count_r == 32'hFFFFFFFF) ? evict_count_r : (evict_count_r + 1);
    end
  end
  assign eviction_count = evict_count_r;

  // ---------------------------------------------------------------------------
  // Flow inspection (best-effort: latch on strobe, no contention check).
  // ---------------------------------------------------------------------------
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      sel_entry_valid_strobe <= 1'b0;
    end else begin
      sel_entry_valid_strobe <= sel_strobe;
      if (sel_strobe) begin
        sel_entry <= read_mem_entry(sel_way_idx, sel_bucket_idx);
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Debug peek for the microburst screenshot.
  // ---------------------------------------------------------------------------
  always_ff @(posedge aclk_data) begin
    automatic flow_entry_t peek = read_mem_entry(burst_flow_way, burst_flow_bucket);
    burst_flow_ewma_fast <= peek.ewma_rate_fast;
    burst_flow_ewma_slow <= peek.ewma_rate_slow;
  end

  // ---------------------------------------------------------------------------
  // Wave-friendly named signals (re-aliases for clarity in the wcfg).
  // ---------------------------------------------------------------------------
  logic [PKT_COUNT_W-1:0] packet_count_read;
  logic [PKT_COUNT_W-1:0] packet_count_writeback;
  assign packet_count_read       = s2_pre_entry.packet_count;
  assign packet_count_writeback  = s2_new_entry.packet_count;

  // ---------------------------------------------------------------------------
  // Clear flow table: invalidate all entries on a clear pulse via a
  // multi-cycle walker. One bucket per cycle, all 4 ways in parallel.
  // Total clear time = NUM_BUCKETS cycles (~10 us at 400 MHz).
  // Host must hold enable=0 during the clear; this isn't enforced in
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

  logic [HALF_IDX_W-1:0] clear_addr_lo;
  logic                  clear_hb;
  assign clear_addr_lo = clear_addr[HALF_IDX_W-1:0];
  assign clear_hb      = clear_addr[BUCKET_IDX_W-1];

  always_ff @(posedge aclk_data) begin
    if (clear_in_progress) begin
      // Clear one entry from each of the 4 ways. The halfbank is
      // selected by the high bit of clear_addr; the walker sweeps the
      // full address range so both halves get cleared.
      if (clear_hb == 1'b0) begin
        mem_entry_w0_lo[clear_addr_lo] <= '0;
        mem_entry_w1_lo[clear_addr_lo] <= '0;
        mem_entry_w2_lo[clear_addr_lo] <= '0;
        mem_entry_w3_lo[clear_addr_lo] <= '0;
      end else begin
        mem_entry_w0_hi[clear_addr_lo] <= '0;
        mem_entry_w1_hi[clear_addr_lo] <= '0;
        mem_entry_w2_hi[clear_addr_lo] <= '0;
        mem_entry_w3_hi[clear_addr_lo] <= '0;
      end
      mem_aux_w0[clear_addr] <= '0;
      mem_aux_w1[clear_addr] <= '0;
      mem_aux_w2[clear_addr] <= '0;
      mem_aux_w3[clear_addr] <= '0;
    end
  end

endmodule : flow_table_stats_engine
