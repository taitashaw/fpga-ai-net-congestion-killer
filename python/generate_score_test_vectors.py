#!/usr/bin/env python3
# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
"""
Generate 10,000 random score-engine test vectors.

Each row is a fully specified set of inputs to the congestion score
formula plus the expected 8-bit score, computed by the same integer
arithmetic used in golden_model.py. The CSV is the verification source
for hls/tb_score_engine.cpp and for tb/tb_top.sv's score sanity test.

Output CSV columns:
    byte_rate_norm, pkt_rate_norm, queue_depth,
    ecn_flag, burst_flag, ia_compress,
    w_byte, w_pkt, w_qd, w_ecn, w_burst, w_ia,
    expected_score
"""

from __future__ import annotations

import argparse
import csv
import os
import random

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def sat8(x: int) -> int:
    return 0 if x < 0 else (255 if x > 255 else x)


def score_formula(byte_rate_norm: int, pkt_rate_norm: int, queue_depth: int,
                  ecn_flag: int, burst_flag: int, ia_compress: int,
                  w_byte: int, w_pkt: int, w_qd: int,
                  w_ecn: int, w_burst: int, w_ia: int) -> int:
    raw = (
        w_byte  * sat8(byte_rate_norm)
        + w_pkt   * sat8(pkt_rate_norm)
        + w_qd    * sat8(queue_depth)
        + w_ecn   * (ecn_flag & 1) * 255
        + w_burst * (burst_flag & 1) * 192
        + w_ia    * (ia_compress & 1) * 128
    )
    return sat8(raw >> 8)


def gen(n: int) -> list[list]:
    rng = random.Random(101)
    rows = []
    for _ in range(n):
        bn = rng.randrange(0, 256)
        pn = rng.randrange(0, 256)
        qd = rng.randrange(0, 256)
        ef = rng.randrange(0, 2)
        bf = rng.randrange(0, 2)
        ia = rng.randrange(0, 2)
        wb = rng.randrange(0, 256)
        wp = rng.randrange(0, 256)
        wq = rng.randrange(0, 256)
        we = rng.randrange(0, 256)
        wbs = rng.randrange(0, 256)
        wi = rng.randrange(0, 256)
        sc = score_formula(bn, pn, qd, ef, bf, ia, wb, wp, wq, we, wbs, wi)
        rows.append([bn, pn, qd, ef, bf, ia, wb, wp, wq, we, wbs, wi, sc])
    return rows


def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument("--n", type=int, default=10000)
    p.add_argument("--out", default=os.path.join(REPO_ROOT, "score_test_vectors.csv"))
    args = p.parse_args()

    rows = gen(args.n)
    with open(args.out, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow([
            "byte_rate_norm", "pkt_rate_norm", "queue_depth",
            "ecn_flag", "burst_flag", "ia_compress",
            "w_byte", "w_pkt", "w_qd", "w_ecn", "w_burst", "w_ia",
            "expected_score",
        ])
        for r in rows:
            w.writerow(r)
    print(f"wrote {args.out} ({len(rows)} vectors)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
