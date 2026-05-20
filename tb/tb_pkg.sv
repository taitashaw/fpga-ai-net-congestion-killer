// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// tb_pkg
//
// Testbench-only types + helpers. Builds Ethernet + IPv4 + UDP/TCP frame
// bytes from a CSV row so the parser sees real header bytes.
// -----------------------------------------------------------------------------

`ifndef TB_PKG_SV
`define TB_PKG_SV

`include "packet_metadata_pkg.sv"

package tb_pkg;
  import packet_metadata_pkg::*;

  // ---------------------------------------------------------------------------
  // Row types
  // ---------------------------------------------------------------------------
  typedef struct {
    int    pkt_id;
    real   ts_ns;
    logic [31:0] src_ip;
    logic [31:0] dst_ip;
    int    src_port;
    int    dst_port;
    int    proto;
    int    length;
    int    qid;
    int    ecn;
  } trace_row_t;

  typedef struct {
    int    pkt_id;
    int    hit_bucket;
    int    hit_way;
    int    score;
    string action;
    int    pfc_emit;
  } expected_row_t;

  typedef struct {
    int    pkt_id;
    int    hit_bucket;
    int    hit_way;
    int    score;
    int    action_code;
    int    pfc_emit;
  } observed_row_t;

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------
  function automatic string action_to_str(input int code);
    case (code)
      0: return "PASS";
      1: return "ECN_MARK";
      2: return "RATE_LIMIT_HINT";
      3: return "DROP";
      4: return "PFC_PAUSE_HINT";
      default: return "RESERVED";
    endcase
  endfunction

  function automatic int str_to_action(input string s);
    if      (s == "PASS")            return 0;
    else if (s == "ECN_MARK")        return 1;
    else if (s == "RATE_LIMIT_HINT") return 2;
    else if (s == "DROP")            return 3;
    else if (s == "PFC_PAUSE_HINT")  return 4;
    else                             return 0;
  endfunction

  // Parse "10.0.1.2" into a 32-bit big-endian int.
  function automatic logic [31:0] parse_ipv4(input string s);
    int a, b, c, d;
    int rc;
    rc = $sscanf(s, "%0d.%0d.%0d.%0d", a, b, c, d);
    return {a[7:0], b[7:0], c[7:0], d[7:0]};
  endfunction

  // Convert ns to 32-bit cycle counter (2.5 ns/cycle => *2/5). Matches
  // golden_model.py:ns_to_cycles_32b().
  function automatic logic [31:0] ns_to_cycles_32b(input real ns);
    return 32'($rtoi(ns * 2.0 / 5.0));
  endfunction

  // ---------------------------------------------------------------------------
  // Frame builder: produces 512-bit beats.
  // Beat 0 = Ethernet (14B) + IPv4 (20B) + L4 header start (8B).
  // ---------------------------------------------------------------------------
  function automatic logic [511:0] build_sop_beat(input trace_row_t r);
    logic [511:0] beat;
    int           total_ip_length;
    logic [15:0]  port_field_src, port_field_dst;
    // Reset to zeros.
    beat = 512'h0;

    // Ethernet header.
    // bytes 0..5: dst MAC = ff:ff:ff:ff:ff:ff
    beat[511 -:  8] = 8'hFF;
    beat[503 -:  8] = 8'hFF;
    beat[495 -:  8] = 8'hFF;
    beat[487 -:  8] = 8'hFF;
    beat[479 -:  8] = 8'hFF;
    beat[471 -:  8] = 8'hFF;
    // bytes 6..11: src MAC = 00:11:22:33:44:55
    beat[463 -:  8] = 8'h00;
    beat[455 -:  8] = 8'h11;
    beat[447 -:  8] = 8'h22;
    beat[439 -:  8] = 8'h33;
    beat[431 -:  8] = 8'h44;
    beat[423 -:  8] = 8'h55;
    // bytes 12..13: ethertype = 0x0800 (IPv4)
    beat[415 -: 16] = 16'h0800;
    // byte 14: version(4) + IHL(5) = 0x45
    beat[399 -:  8] = 8'h45;
    // byte 15: DSCP[7:2] + ECN[1:0]
    beat[391 -:  8] = {6'h0, r.ecn[1:0]};
    // bytes 16..17: IPv4 total length
    total_ip_length = r.length - 14;
    beat[383 -: 16] = total_ip_length[15:0];
    // bytes 18..19: identification
    beat[367 -: 16] = 16'h0001;
    // bytes 20..21: flags + frag offset
    beat[351 -: 16] = 16'h0000;
    // byte 22: TTL
    beat[335 -:  8] = 8'd64;
    // byte 23: protocol
    beat[327 -:  8] = r.proto[7:0];
    // bytes 24..25: checksum (not validated)
    beat[319 -: 16] = 16'h0000;
    // bytes 26..29: src IP
    beat[303 -: 32] = r.src_ip;
    // bytes 30..33: dst IP
    beat[271 -: 32] = r.dst_ip;
    // bytes 34..35: src port
    port_field_src = r.src_port[15:0];
    beat[239 -: 16] = port_field_src;
    // bytes 36..37: dst port
    port_field_dst = r.dst_port[15:0];
    beat[223 -: 16] = port_field_dst;
    // bytes 38..63: pad (zeros)
    return beat;
  endfunction

  // Beats count: ceil(length / 64).
  function automatic int beat_count(input int length);
    return (length + 63) / 64;
  endfunction

  // tkeep for the EOP beat (last beat's valid byte count).
  function automatic logic [63:0] eop_tkeep(input int length);
    int last_bytes;
    last_bytes = length - 64 * (beat_count(length) - 1);
    if (last_bytes <= 0)  return 64'hFFFFFFFFFFFFFFFF;
    if (last_bytes >= 64) return 64'hFFFFFFFFFFFFFFFF;
    return (64'h1 << last_bytes) - 1;
  endfunction

  // Trace row reader (consumes .sv_in produced by python/csv_to_sv_input.py).
  // Columns: pkt_id ts_cycles src_ip_u32 dst_ip_u32 src_port dst_port proto length qid ecn
  function automatic int read_trace_row(input int fd, output trace_row_t r,
                                        output logic [31:0] ts_cycles);
    int rc;
    int src_ip_u32, dst_ip_u32;
    int ts_cycles_int;
    rc = $fscanf(fd, "%d %d %d %d %d %d %d %d %d %d",
                 r.pkt_id, ts_cycles_int,
                 src_ip_u32, dst_ip_u32,
                 r.src_port, r.dst_port,
                 r.proto, r.length, r.qid, r.ecn);
    if (rc < 10) return 0;
    r.src_ip = src_ip_u32[31:0];
    r.dst_ip = dst_ip_u32[31:0];
    r.ts_ns  = 0.0;  // not used when SIM_FORCE_TIMESTAMP=1
    ts_cycles = ts_cycles_int[31:0];
    return 1;
  endfunction

  // Expected row reader (.sv_in).
  // Columns: pkt_id hit_bucket hit_way score action_code pfc_emit
  function automatic int read_expected_row(input int fd, output expected_row_t e,
                                           output int action_code);
    int rc;
    rc = $fscanf(fd, "%d %d %d %d %d %d",
                 e.pkt_id, e.hit_bucket, e.hit_way, e.score,
                 action_code, e.pfc_emit);
    if (rc < 6) return 0;
    e.action = action_to_str(action_code);
    return 1;
  endfunction

endpackage : tb_pkg

`endif
