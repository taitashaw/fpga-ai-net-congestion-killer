#!/usr/bin/env python3
# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
"""
Generate verification traces for the FPGA AI-Net Congestion Killer.

Without arguments, regenerates the three Phase 1 traces:

    trace_smoke.csv      100 packets, one flow, steady cadence
    trace_microburst.csv 1000 packets; one flow bursts at packet 500
    trace_random.csv     10,000 packets, ~1000 flows, seeded RNG

With --mode <name>, generates a single named trace:

    --mode rmw_stress    same-flow back-to-back packets (RMW bypass exercise)

CSV columns: pkt_id, ts_ns, src_ip, dst_ip, src_port, dst_port,
             proto, length, qid, ecn

All randomness is seeded so the outputs are bit-reproducible.
"""

from __future__ import annotations

import argparse
import csv
import os
import random
from dataclasses import dataclass
from typing import Iterable

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

HEADER = [
    "pkt_id", "ts_ns", "src_ip", "dst_ip",
    "src_port", "dst_port", "proto", "length", "qid", "ecn",
]


@dataclass
class Flow:
    src_ip: str
    dst_ip: str
    src_port: int
    dst_port: int
    proto: int
    qid: int


def make_flow(rng: random.Random, idx: int) -> Flow:
    return Flow(
        src_ip=f"10.0.{(idx >> 8) & 0xFF}.{idx & 0xFF}",
        dst_ip=f"10.1.{(idx >> 8) & 0xFF}.{idx & 0xFF}",
        src_port=1024 + (rng.randrange(0, 60000)),
        dst_port=rng.choice([80, 443, 8080, 5001, 9000]),
        proto=rng.choice([6, 17]),
        qid=rng.randrange(0, 8),
    )


def write_csv(path: str, rows: Iterable[list]) -> None:
    with open(path, "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(HEADER)
        for r in rows:
            w.writerow(r)


def gen_smoke() -> list[list]:
    rng = random.Random(1)
    flow = make_flow(rng, 0)
    rows = []
    ts = 1000.0
    for i in range(100):
        rows.append([
            i, f"{ts:.1f}",
            flow.src_ip, flow.dst_ip,
            flow.src_port, flow.dst_port,
            flow.proto, 1500, flow.qid, 0,
        ])
        ts += 12000.0
    return rows


def gen_microburst() -> list[list]:
    rng = random.Random(2)
    n_flows = 10
    flows = [make_flow(rng, i) for i in range(n_flows)]
    rows = []
    ts = 1000.0
    n_packets = 1000
    burst_flow_idx = 3
    burst_start_pkt = 500
    burst_len = 50

    for i in range(n_packets):
        if burst_start_pkt <= i < burst_start_pkt + burst_len:
            f_idx = burst_flow_idx
            inter_ns = 60.0
        else:
            f_idx = i % n_flows
            inter_ns = 8000.0

        f = flows[f_idx]
        length = rng.choice([64, 256, 512, 1024, 1500])
        rows.append([
            i, f"{ts:.1f}",
            f.src_ip, f.dst_ip,
            f.src_port, f.dst_port,
            f.proto, length, f.qid, 0,
        ])
        ts += inter_ns
    return rows


def gen_random() -> list[list]:
    rng = random.Random(3)
    n_flows = 1000
    flows = [make_flow(rng, i) for i in range(n_flows)]
    rows = []
    ts = 1000.0
    for i in range(10000):
        f = flows[rng.randrange(0, n_flows)]
        length = rng.choice([64, 64, 128, 256, 512, 1024, 1500, 1500])
        inter_ns = rng.uniform(80.0, 12000.0)
        ecn = rng.choices([0, 1, 2], weights=[90, 9, 1])[0]
        rows.append([
            i, f"{ts:.1f}",
            f.src_ip, f.dst_ip,
            f.src_port, f.dst_port,
            f.proto, length, f.qid, ecn,
        ])
        ts += inter_ns
    return rows


def gen_rmw_stress(n_packets: int) -> list[list]:
    rng = random.Random(11)
    flow = make_flow(rng, 0)
    rows = []
    ts = 1000.0
    for i in range(n_packets):
        rows.append([
            i, f"{ts:.1f}",
            flow.src_ip, flow.dst_ip,
            flow.src_port, flow.dst_port,
            flow.proto, 256, flow.qid, 0,
        ])
        ts += 60.0
    return rows


def main() -> int:
    parser = argparse.ArgumentParser(description="Trace generator.")
    parser.add_argument("--mode", default=None,
                        choices=[None, "smoke", "microburst", "random", "rmw_stress"],
                        help="Single-trace mode. Default: regenerate all three Phase 1 traces.")
    parser.add_argument("--packets", type=int, default=4,
                        help="Packet count for modes that accept it (rmw_stress).")
    parser.add_argument("--out", default=None,
                        help="Output CSV path for single-mode generation.")
    args = parser.parse_args()

    if args.mode is None:
        targets = [
            ("trace_smoke.csv", gen_smoke()),
            ("trace_microburst.csv", gen_microburst()),
            ("trace_random.csv", gen_random()),
        ]
        for name, rows in targets:
            path = os.path.join(REPO_ROOT, name)
            write_csv(path, rows)
            print(f"wrote {path} ({len(rows)} packets)")
        return 0

    rows_by_mode = {
        "smoke": gen_smoke,
        "microburst": gen_microburst,
        "random": gen_random,
        "rmw_stress": lambda: gen_rmw_stress(args.packets),
    }
    rows = rows_by_mode[args.mode]()
    out_path = args.out
    if out_path is None:
        out_path = os.path.join(REPO_ROOT, f"trace_{args.mode}.csv")
    write_csv(out_path, rows)
    print(f"wrote {out_path} ({len(rows)} packets)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
