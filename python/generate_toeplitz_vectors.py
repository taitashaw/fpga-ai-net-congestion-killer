#!/usr/bin/env python3
# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
"""
Generate 1000 random 5-tuples and their RSS Toeplitz hashes for the
flow_hash_engine unit testbench.

Output file (toeplitz_vectors.sv_in) has one row per vector. Format:
    src_ip_u32 dst_ip_u32 src_port dst_port proto expected_hash_u32
"""

from __future__ import annotations

import argparse
import os
import random
import sys

# Import golden hash function.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from golden_model import toeplitz_hash, five_tuple_bytes

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def u32_to_ipv4_str(u: int) -> str:
    return f"{(u >> 24) & 0xFF}.{(u >> 16) & 0xFF}.{(u >> 8) & 0xFF}.{u & 0xFF}"


def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument("--n", type=int, default=1000)
    p.add_argument("--out", default=os.path.join(REPO_ROOT, "toeplitz_vectors.sv_in"))
    p.add_argument("--seed", type=int, default=42)
    args = p.parse_args()

    rng = random.Random(args.seed)
    rows = []
    for _ in range(args.n):
        src = rng.getrandbits(32)
        dst = rng.getrandbits(32)
        sp  = rng.randrange(0, 65536)
        dp  = rng.randrange(0, 65536)
        pr  = rng.choice([6, 17, 1])
        key_bytes = five_tuple_bytes(u32_to_ipv4_str(src), u32_to_ipv4_str(dst), sp, dp, pr)
        h = toeplitz_hash(key_bytes)
        rows.append((src, dst, sp, dp, pr, h))

    with open(args.out, "w") as f:
        for r in rows:
            f.write(" ".join(str(x) for x in r) + "\n")
    print(f"wrote {args.out} ({len(rows)} rows)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
