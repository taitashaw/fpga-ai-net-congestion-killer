#!/usr/bin/env python3
# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
"""
Convert trace_*.csv and expected_*.csv into SV-friendly integer-only
.sv_in files for the testbench to ingest via $fscanf("%d ...").

For a trace, output column order is:
    pkt_id ts_cycles src_ip_u32 dst_ip_u32 src_port dst_port proto length qid ecn

For an expected file, output column order is:
    pkt_id hit_bucket hit_way score action_code pfc_emit

ts_cycles is ns_to_cycles_32b(ts_ns) = int(ts_ns * 2 / 5) & 0xFFFFFFFF,
identical to the conversion used in golden_model.py and tb_pkg.sv.
"""

from __future__ import annotations

import argparse
import csv
import os
import sys


def ipv4_to_u32(s: str) -> int:
    parts = s.split(".")
    return (int(parts[0]) << 24) | (int(parts[1]) << 16) | (int(parts[2]) << 8) | int(parts[3])


ACTION_TO_CODE = {
    "PASS": 0,
    "ECN_MARK": 1,
    "RATE_LIMIT_HINT": 2,
    "DROP": 3,
    "PFC_PAUSE_HINT": 4,
}


def convert_trace(in_path: str, out_path: str) -> int:
    rows = 0
    with open(in_path) as f, open(out_path, "w") as g:
        reader = csv.DictReader(f)
        for r in reader:
            ts_ns = float(r["ts_ns"])
            ts_cycles = int(ts_ns * 2.0 / 5.0) & 0xFFFFFFFF
            src_ip = ipv4_to_u32(r["src_ip"])
            dst_ip = ipv4_to_u32(r["dst_ip"])
            g.write(
                f"{r['pkt_id']} {ts_cycles} {src_ip} {dst_ip} "
                f"{r['src_port']} {r['dst_port']} {r['proto']} "
                f"{r['length']} {r['qid']} {r['ecn']}\n"
            )
            rows += 1
    return rows


def convert_expected(in_path: str, out_path: str) -> int:
    rows = 0
    with open(in_path) as f, open(out_path, "w") as g:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#") or line.startswith("pkt_id"):
                continue
            parts = line.split(",")
            if len(parts) < 6:
                continue
            pkt_id, hit_bucket, hit_way, score, action, pfc_emit = parts[:6]
            code = ACTION_TO_CODE.get(action.strip(), 0)
            g.write(f"{pkt_id} {hit_bucket} {hit_way} {score} {code} {pfc_emit}\n")
            rows += 1
    return rows


def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument("--trace", action="append", default=[],
                   help="trace_*.csv to convert; output is alongside as .sv_in")
    p.add_argument("--expected", action="append", default=[],
                   help="expected_*.csv to convert; output is alongside as .sv_in")
    args = p.parse_args()

    for t in args.trace:
        out = t.replace(".csv", ".sv_in")
        n = convert_trace(t, out)
        print(f"trace {t} -> {out} ({n} rows)")

    for e in args.expected:
        out = e.replace(".csv", ".sv_in")
        n = convert_expected(e, out)
        print(f"expected {e} -> {out} ({n} rows)")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
