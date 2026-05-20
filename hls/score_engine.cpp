// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// score_engine.cpp
//
// Vitis HLS C++ implementation of the congestion score formula.
// Identical integer arithmetic to python/golden_model.py and
// rtl/congestion_score_engine_behavioral.sv.
//
// Top-level pragmas:
//   - PIPELINE II=1 on the function body for one decision per cycle.
//   - INTERFACE ap_ctrl_none on return for a free-running block (no
//     handshake bus, fits AXI-Stream-style streaming).
//   - INTERFACE ap_none on all inputs / outputs (no AXI4-Lite wrapper).
// -----------------------------------------------------------------------------

#include "score_engine.h"

static inline ap_uint<8> sat8(ap_uint<32> x) {
#pragma HLS INLINE
    return (x > 255) ? ap_uint<8>(255) : ap_uint<8>(x.range(7, 0));
}

void congestion_score_engine(
    ap_uint<8>  byte_rate_norm,
    ap_uint<8>  pkt_rate_norm,
    ap_uint<8>  queue_depth,
    ap_uint<1>  ecn_flag,
    ap_uint<1>  burst_flag,
    ap_uint<1>  ia_compress_flag,
    ap_uint<8>  w_byte,
    ap_uint<8>  w_pkt,
    ap_uint<8>  w_qd,
    ap_uint<8>  w_ecn,
    ap_uint<8>  w_burst,
    ap_uint<8>  w_ia,
    ap_uint<8>& score_out
) {
#pragma HLS PIPELINE II=1
#pragma HLS INTERFACE ap_ctrl_none port=return
#pragma HLS INTERFACE ap_none port=byte_rate_norm
#pragma HLS INTERFACE ap_none port=pkt_rate_norm
#pragma HLS INTERFACE ap_none port=queue_depth
#pragma HLS INTERFACE ap_none port=ecn_flag
#pragma HLS INTERFACE ap_none port=burst_flag
#pragma HLS INTERFACE ap_none port=ia_compress_flag
#pragma HLS INTERFACE ap_none port=w_byte
#pragma HLS INTERFACE ap_none port=w_pkt
#pragma HLS INTERFACE ap_none port=w_qd
#pragma HLS INTERFACE ap_none port=w_ecn
#pragma HLS INTERFACE ap_none port=w_burst
#pragma HLS INTERFACE ap_none port=w_ia
#pragma HLS INTERFACE ap_none port=score_out

    ap_uint<32> p_byte  = w_byte  * sat8(byte_rate_norm);
    ap_uint<32> p_pkt   = w_pkt   * sat8(pkt_rate_norm);
    ap_uint<32> p_qd    = w_qd    * sat8(queue_depth);
    ap_uint<32> p_ecn   = ecn_flag        ? ap_uint<32>(w_ecn   * 255) : ap_uint<32>(0);
    ap_uint<32> p_burst = burst_flag      ? ap_uint<32>(w_burst * 192) : ap_uint<32>(0);
    ap_uint<32> p_ia    = ia_compress_flag ? ap_uint<32>(w_ia   * 128) : ap_uint<32>(0);

    ap_uint<32> sum_raw = p_byte + p_pkt + p_qd + p_ecn + p_burst + p_ia;
    score_out = sat8(sum_raw >> 8);
}
