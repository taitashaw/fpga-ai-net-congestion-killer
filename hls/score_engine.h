// -----------------------------------------------------------------------------
// Author: John Bagshaw
// SPDX-License-Identifier: Apache-2.0
//
// score_engine.h — Vitis HLS top-level header.
// -----------------------------------------------------------------------------

#ifndef SCORE_ENGINE_H
#define SCORE_ENGINE_H

#include <ap_int.h>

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
);

#endif
