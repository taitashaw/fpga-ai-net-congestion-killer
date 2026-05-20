// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// flow_hash_engine
//
// Microsoft RSS Toeplitz hash over the 296-bit 5-tuple
// {src_ip[127:0], dst_ip[127:0], src_port[15:0], dst_port[15:0], proto[7:0]}.
// Matches python/golden_model.py:toeplitz_hash() bit-exactly.
//
// Pipeline: 1 cycle (combinational compute, registered output). The
// Phase 2 sim does not need the 4-stage pipeline for timing closure;
// Phase 3 synthesis will retiming-pipeline the XOR tree.
//
// The MSB of the 296-bit tuple stream is parsed_meta.src_ip[127]; the
// LSB is parsed_meta.proto[0]. For each input bit i (MSB-first), if
// set, XOR the 32-bit key window starting at bit i into the result.
// Key is padded with 32 LSB zeros to handle the last 7 window
// positions where the window extends past the end of the 320-bit key.
// -----------------------------------------------------------------------------

`include "packet_metadata_pkg.sv"

module flow_hash_engine
  import packet_metadata_pkg::*;
#(
  parameter int KEY_W = TOEPLITZ_KEY_W
) (
  input  logic                       aclk_data,
  input  logic                       aresetn_data,

  input  parsed_meta_t               parsed_meta,
  input  logic                       parsed_meta_valid,

  input  logic [KEY_W-1:0]           toeplitz_key,

  output logic [HASH_W-1:0]          hash_out,         // 32-bit hash
  output logic [BUCKET_IDX_W-1:0]    bucket_idx,
  output logic [WAY_IDX_W-1:0]       way_pref,
  output logic [TAG_W-1:0]           tag,
  output logic                       hash_valid,

  // Delay-matched copy of parsed_meta so downstream sees both together.
  output parsed_meta_t               parsed_meta_dly
);

  // Build the 296-bit hash input. MSB = src_ip[127], LSB = proto[0].
  localparam int TUPLE_W = 128 + 128 + 16 + 16 + 8;  // 296
  logic [TUPLE_W-1:0] tuple_bits;
  assign tuple_bits = {parsed_meta.src_ip,
                       parsed_meta.dst_ip,
                       parsed_meta.src_port,
                       parsed_meta.dst_port,
                       parsed_meta.proto};

  // Padded key: 320-bit key, 32 LSB zeros appended. Total 352 bits.
  // Bit [351] = key[319] = byte 0 MSB of the RSS key.
  logic [KEY_W+31:0] key_padded;
  assign key_padded = {toeplitz_key, 32'h0};

  // Combinational Toeplitz XOR tree.
  logic [HASH_W-1:0] hash_comb;
  always_comb begin
    hash_comb = 32'h0;
    for (int i = 0; i < TUPLE_W; i = i + 1) begin
      if (tuple_bits[TUPLE_W-1 - i]) begin
        // Window = key_padded[KEY_W+31-i : KEY_W-i]. MSB index = KEY_W+31-i.
        hash_comb = hash_comb ^ key_padded[(KEY_W+31 - i) -: 32];
      end
    end
  end

  // Registered output.
  always_ff @(posedge aclk_data) begin
    if (!aresetn_data) begin
      hash_valid <= 1'b0;
    end else begin
      hash_out        <= hash_comb;
      bucket_idx      <= hash_comb[BUCKET_IDX_W-1:0];
      way_pref        <= hash_comb[BUCKET_IDX_W +: WAY_IDX_W];
      tag             <= hash_comb[BUCKET_IDX_W +: TAG_W];
      hash_valid      <= parsed_meta_valid;
      parsed_meta_dly <= parsed_meta;
    end
  end

endmodule : flow_hash_engine
