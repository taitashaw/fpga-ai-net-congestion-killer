#!/usr/bin/env python3
# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
"""
Golden reference model for the FPGA AI-Net Congestion Killer.

This model is the verification ground truth for the Phase 2 RTL. It
maintains a Python flow table with the same field widths as the RTL
packet_metadata_pkg, computes the Toeplitz hash with the Microsoft RSS
standard key, runs the score formula in integer arithmetic, and emits
one CSV row per input packet with the resulting bucket, way, score, and
action code.

Input CSV columns (header row required):
    pkt_id, ts_ns, src_ip, dst_ip, src_port, dst_port, proto, length, qid, ecn

src_ip and dst_ip are dotted-quad IPv4 or colon-hex IPv6 strings.
proto is 6 (TCP), 17 (UDP), or anything else (treated as L3-only).
length is the on-wire frame length in bytes (Ethernet + IP + L4 + payload).
qid is 0..255. ecn is 0 (Non-ECT) or 1 (ECT) or 2 (CE-seen).

Output CSV columns:
    pkt_id, hit_bucket, hit_way, score, action

action is a string from {PASS, ECN_MARK, RATE_LIMIT_HINT, DROP, PFC_PAUSE_HINT}.

The model is bit-exact for the score formula and the hash bucket. The
EWMA arithmetic is Q12.12 integer; floats are not used in the score path.
"""

from __future__ import annotations

import csv
import ipaddress
import sys
from dataclasses import dataclass, field
from typing import Optional

# ---------------------------------------------------------------------------
# Constants pinned to match packet_metadata_pkg.sv
# ---------------------------------------------------------------------------

NUM_BUCKETS = 4096
WAYS_PER_BUCKET = 4

TAG_W = 20
PKT_COUNT_W = 32
BYTE_COUNT_W = 40
RATE_W = 24          # Q12.12
RATE_FRAC_BITS = 12
TIMESTAMP_W = 32
IA_W = 16
SCORE_W = 8
ACTION_W = 6
LRU_W = 6

PKT_COUNT_MAX = (1 << PKT_COUNT_W) - 1
BYTE_COUNT_MAX = (1 << BYTE_COUNT_W) - 1
RATE_MAX = (1 << RATE_W) - 1
IA_MAX = (1 << IA_W) - 1

EWMA_FAST_SHIFT = 4    # alpha = 1/16
EWMA_SLOW_SHIFT = 8    # alpha = 1/256

CLOCK_NS = 2.5         # 400 MHz, 2.5 ns per cycle
NS_PER_CYCLE_NUM = 2   # delta_cycles = delta_ns * 2 / 5
NS_PER_CYCLE_DEN = 5

# Microsoft RSS standard 40-byte Toeplitz key, network byte order.
RSS_STANDARD_KEY_BYTES = bytes.fromhex(
    "6d5a56da255b0ec24167253d43a38fb0"
    "d0ca2bcbae7b30b477cb2da38030f20c"
    "6a42b73bbeac01fa"
)
assert len(RSS_STANDARD_KEY_BYTES) == 40
KEY_BITS_W = 320

# Default thresholds (REGISTER_MAP.md).
TH_MARK = 96
TH_RATE_LIMIT = 160
TH_DROP = 224

BURST_RATIO_TH = 4
IA_COMPRESS_TH = 32

# Default score weights.
W_BYTE = 48
W_PKT = 32
W_QD = 64
W_ECN = 64
W_BURST = 48
W_IA = 32

# Inter-arrival sliding-window length.
IA_WINDOW = 8

# Default PFC enable bitmap is all zero; no qid has PFC enabled.
PFC_ENABLE_BMP = [0] * 8   # 256 bits

# Default queue_depth input (Phase 1 placeholder; Phase 2 wires this live).
QUEUE_DEPTH_FIXED = 0


# ---------------------------------------------------------------------------
# Toeplitz hash, RSS standard
# ---------------------------------------------------------------------------

def _key_to_bitstring(key_bytes: bytes, width: int) -> int:
    """Pack key_bytes MSB-first into a big integer of `width` bits."""
    val = int.from_bytes(key_bytes, byteorder="big")
    return val & ((1 << width) - 1)


def toeplitz_hash(input_bytes: bytes, key_bytes: bytes = RSS_STANDARD_KEY_BYTES) -> int:
    """
    Standard Microsoft RSS Toeplitz hash.

    For each input bit i (MSB-first across input_bytes), if the bit is 1
    XOR the 32-bit window of the key starting at bit i into the result.
    Returns a 32-bit unsigned integer.
    """
    key_int = _key_to_bitstring(key_bytes, len(key_bytes) * 8)
    n_input_bits = len(input_bytes) * 8
    result = 0
    for i in range(n_input_bits):
        # Bit i of input, MSB-first across the whole byte string.
        byte_idx = i >> 3
        bit_idx_in_byte = 7 - (i & 7)
        if (input_bytes[byte_idx] >> bit_idx_in_byte) & 1:
            # 32-bit key window starting at bit i.
            shift = (len(key_bytes) * 8) - 32 - i
            if shift >= 0:
                window = (key_int >> shift) & 0xFFFFFFFF
            else:
                # Should not occur for the input sizes we use (max 288 b).
                window = (key_int << (-shift)) & 0xFFFFFFFF
            result ^= window
    return result & 0xFFFFFFFF


def five_tuple_bytes(src_ip: str, dst_ip: str, src_port: int, dst_port: int, proto: int) -> bytes:
    """
    Pack the 5-tuple as the hash engine sees it. For IPv4 the IPs are
    zero-extended to 16 bytes so that v4 and v6 hashes use a common key
    window; this matches typical RSS implementations on dual-stack NICs.
    """
    src = ipaddress.ip_address(src_ip)
    dst = ipaddress.ip_address(dst_ip)
    src_bytes = src.packed.rjust(16, b"\x00") if src.version == 4 else src.packed
    dst_bytes = dst.packed.rjust(16, b"\x00") if dst.version == 4 else dst.packed
    sp = (src_port & 0xFFFF).to_bytes(2, "big")
    dp = (dst_port & 0xFFFF).to_bytes(2, "big")
    pr = (proto & 0xFF).to_bytes(1, "big")
    return src_bytes + dst_bytes + sp + dp + pr


# ---------------------------------------------------------------------------
# Flow table entry, mirrors packet_metadata_pkg.flow_entry_t
# ---------------------------------------------------------------------------

@dataclass
class FlowEntry:
    valid: int = 0
    tag: int = 0                  # 20-bit upper hash slice
    packet_count: int = 0         # 32-bit, saturating
    byte_count: int = 0           # 40-bit, saturating
    ewma_rate_fast: int = 0       # 24-bit Q12.12
    ewma_rate_slow: int = 0       # 24-bit Q12.12
    last_timestamp: int = 0       # 32-bit lower-bits of 400 MHz counter
    min_inter_arrival: int = IA_MAX  # 16-bit sliding-min over 8 samples
    congestion_score: int = 0     # 8-bit
    last_action: int = 0          # 6-bit
    lru_counter: int = 0          # 6-bit (unused in Phase 1, reserved)

    # Auxiliary state not in the RTL packed struct, used to compute
    # the sliding-min over IA_WINDOW samples.
    ia_samples: list = field(default_factory=lambda: [IA_MAX] * IA_WINDOW)
    ia_ptr: int = 0


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def sat(value: int, max_value: int) -> int:
    if value < 0:
        return 0
    if value > max_value:
        return max_value
    return value


def sat8(value: int) -> int:
    return sat(value, 255)


def ns_to_cycles_32b(ts_ns: float) -> int:
    """Convert simulated timestamp in ns to a 32-bit cycle counter."""
    cycles = int(ts_ns * NS_PER_CYCLE_NUM / NS_PER_CYCLE_DEN)
    return cycles & 0xFFFFFFFF


def cycle_delta_32b(curr: int, prev: int) -> int:
    return (curr - prev) & 0xFFFFFFFF


def ewma_update(prev: int, sample: int, shift: int) -> int:
    """Standard EWMA: new = prev + (sample - prev) >> shift, saturating."""
    delta = sample - prev
    # Arithmetic right shift in two's complement; Python ints are unbounded,
    # so emulate by branch.
    if delta >= 0:
        new = prev + (delta >> shift)
    else:
        new = prev - ((-delta) >> shift)
    return sat(new, RATE_MAX)


def update_ia_window(entry: FlowEntry, sample_cycles: int) -> int:
    """Push a new sample, return the sliding-min over the window."""
    sample = sat(sample_cycles, IA_MAX)
    entry.ia_samples[entry.ia_ptr] = sample
    entry.ia_ptr = (entry.ia_ptr + 1) % IA_WINDOW
    return min(entry.ia_samples)


# ---------------------------------------------------------------------------
# Score formula (REGISTER_MAP.md, ARCHITECTURE.md)
# ---------------------------------------------------------------------------

def compute_score(
    byte_rate_norm: int,
    pkt_rate_norm: int,
    queue_depth: int,
    ecn_flag: int,
    burst_flag: int,
    ia_compress_flag: int,
) -> int:
    raw = (
        W_BYTE  * sat8(byte_rate_norm)
        + W_PKT   * sat8(pkt_rate_norm)
        + W_QD    * sat8(queue_depth)
        + W_ECN   * (ecn_flag    & 1) * 255
        + W_BURST * (burst_flag  & 1) * 192
        + W_IA    * (ia_compress_flag & 1) * 128
    )
    return sat8(raw >> 8)


def classify_action(score: int) -> str:
    if score >= TH_DROP:
        return "DROP"
    if score >= TH_RATE_LIMIT:
        return "RATE_LIMIT_HINT"
    if score >= TH_MARK:
        return "ECN_MARK"
    return "PASS"


def pfc_enabled_for_qid(qid: int) -> bool:
    word = (qid >> 5) & 0x7
    bit = qid & 0x1F
    return ((PFC_ENABLE_BMP[word] >> bit) & 1) == 1


# ---------------------------------------------------------------------------
# Flow table model
# ---------------------------------------------------------------------------

class FlowTable:
    def __init__(self) -> None:
        self.buckets: list[list[FlowEntry]] = [
            [FlowEntry() for _ in range(WAYS_PER_BUCKET)]
            for _ in range(NUM_BUCKETS)
        ]
        self.evictions: int = 0

    @staticmethod
    def split_hash(h32: int) -> tuple[int, int, int]:
        bucket = h32 & 0xFFF                  # bits [11:0]
        way_pref = (h32 >> 12) & 0x3          # bits [13:12]
        tag = (h32 >> 12) & ((1 << TAG_W) - 1)  # bits [31:12], 20 bits
        return bucket, way_pref, tag

    def lookup_or_allocate(self, h32: int, curr_cycles: int) -> tuple[int, int, FlowEntry, bool]:
        bucket_idx, way_pref, tag = self.split_hash(h32)
        bucket = self.buckets[bucket_idx]

        # 1. Hit detection across all 4 ways.
        for w_idx, entry in enumerate(bucket):
            if entry.valid and entry.tag == tag:
                return bucket_idx, w_idx, entry, True

        # 2. Miss: prefer empty way at way_pref, then any empty way.
        if not bucket[way_pref].valid:
            target = way_pref
        else:
            target = None
            for w_idx, entry in enumerate(bucket):
                if not entry.valid:
                    target = w_idx
                    break

        # 3. Still no space: evict by smallest last_timestamp (approx LRU).
        if target is None:
            oldest_w = 0
            oldest_ts = bucket[0].last_timestamp
            for w_idx in range(1, WAYS_PER_BUCKET):
                if bucket[w_idx].last_timestamp < oldest_ts:
                    oldest_ts = bucket[w_idx].last_timestamp
                    oldest_w = w_idx
            target = oldest_w
            self.evictions += 1

        # 4. Re-init the entry.
        bucket[target] = FlowEntry(
            valid=1,
            tag=tag,
            last_timestamp=curr_cycles,
            min_inter_arrival=IA_MAX,
        )
        return bucket_idx, target, bucket[target], False


# ---------------------------------------------------------------------------
# Per-packet processing
# ---------------------------------------------------------------------------

def process_packet(table: FlowTable, row: dict) -> dict:
    pkt_id = int(row["pkt_id"])
    ts_ns = float(row["ts_ns"])
    length = int(row["length"])
    qid = int(row["qid"]) & 0xFF
    ecn_in = int(row["ecn"]) & 0x3
    proto = int(row["proto"])

    # Hash the 5-tuple.
    key_input = five_tuple_bytes(
        row["src_ip"], row["dst_ip"],
        int(row["src_port"]), int(row["dst_port"]),
        proto,
    )
    h32 = toeplitz_hash(key_input)

    curr_cycles = ns_to_cycles_32b(ts_ns)
    bucket_idx, way_idx, entry, hit = table.lookup_or_allocate(h32, curr_cycles)

    # Inter-arrival in cycles since the prior packet on this flow.
    if hit:
        delta_cycles = cycle_delta_32b(curr_cycles, entry.last_timestamp)
        if delta_cycles == 0:
            delta_cycles = 1
    else:
        # First packet on this flow: treat as "max gap" so burst flags are
        # quiet on the first packet of a new flow.
        delta_cycles = IA_MAX

    # Saturating counter updates.
    entry.packet_count = sat(entry.packet_count + 1, PKT_COUNT_MAX)
    entry.byte_count = sat(entry.byte_count + length, BYTE_COUNT_MAX)

    # Rate sample in Q12.12. We model "byte rate per 1024 cycles" so a
    # 1500 B packet arriving every 64 cycles gives a rate sample around
    # (1500 * 1024) / 64 << 12 -> scaled to fit comfortably below RATE_MAX
    # for typical traffic. Saturation handles pathological short gaps.
    sample = (length << RATE_FRAC_BITS) // max(delta_cycles, 1)
    sample = sat(sample, RATE_MAX)

    entry.ewma_rate_fast = ewma_update(entry.ewma_rate_fast, sample, EWMA_FAST_SHIFT)
    entry.ewma_rate_slow = ewma_update(entry.ewma_rate_slow, sample, EWMA_SLOW_SHIFT)

    # Inter-arrival sliding-min.
    entry.min_inter_arrival = update_ia_window(entry, delta_cycles)

    # Burst flags from microburst_detector.
    burst_flag = 1 if (entry.ewma_rate_fast > BURST_RATIO_TH * entry.ewma_rate_slow
                       and entry.ewma_rate_slow > 0) else 0
    ia_compress_flag = 1 if entry.min_inter_arrival < IA_COMPRESS_TH else 0

    # Score inputs.
    #
    # byte_rate_norm: ewma_rate_fast is bytes-per-cycle in Q12.12. Shifting
    # by 10 (not 12) gives a value that saturates at 8 bits when the byte
    # rate approaches ~256 bytes/cycle, which is ~819 Gb/s on the 512 b
    # bus — well above the 200G demo line rate, so realistic loads land
    # mid-range and saturated values mean true congestion.
    #
    # pkt_rate_norm: derived from the sliding-min inter-arrival time. A
    # short min_inter_arrival is a direct proxy for packet rate.
    # pkt_rate_norm = sat8(2^16 / max(min_ia, 1)). min_ia=256 cycles
    # saturates the field at 255; min_ia=4096 cycles gives 16; min_ia=
    # 65536 cycles gives 1.
    byte_rate_norm = sat8(entry.ewma_rate_fast >> 10)
    pkt_rate_norm = sat8((1 << 16) // max(entry.min_inter_arrival, 1))
    ecn_flag = 1 if ecn_in != 0 else 0

    score = compute_score(
        byte_rate_norm=byte_rate_norm,
        pkt_rate_norm=pkt_rate_norm,
        queue_depth=QUEUE_DEPTH_FIXED,
        ecn_flag=ecn_flag,
        burst_flag=burst_flag,
        ia_compress_flag=ia_compress_flag,
    )

    action = classify_action(score)

    # PFC hint fires in parallel with DROP if PFC enabled for this qid.
    pfc_emit = (action == "DROP") and pfc_enabled_for_qid(qid)

    # Store back into the entry.
    entry.congestion_score = score & ((1 << SCORE_W) - 1)
    action_code = {"PASS": 0, "ECN_MARK": 1, "RATE_LIMIT_HINT": 2, "DROP": 3, "PFC_PAUSE_HINT": 4}[action]
    entry.last_action = action_code & ((1 << ACTION_W) - 1)
    entry.last_timestamp = curr_cycles

    return {
        "pkt_id": pkt_id,
        "hit_bucket": bucket_idx,
        "hit_way": way_idx,
        "score": score,
        "action": action,
        "pfc_emit": int(pfc_emit),
    }


# ---------------------------------------------------------------------------
# CSV driver
# ---------------------------------------------------------------------------

def run(input_path: str, output_stream) -> None:
    table = FlowTable()
    writer = csv.writer(output_stream)
    writer.writerow(["pkt_id", "hit_bucket", "hit_way", "score", "action", "pfc_emit"])

    with open(input_path, "r", newline="") as f:
        reader = csv.DictReader(f)
        for row in reader:
            result = process_packet(table, row)
            writer.writerow([
                result["pkt_id"],
                result["hit_bucket"],
                result["hit_way"],
                result["score"],
                result["action"],
                result["pfc_emit"],
            ])

    # Trailer line as a comment-style row so downstream diff tools can
    # ignore it. We use a leading '#' which is not a valid pkt_id.
    output_stream.write(f"# evictions={table.evictions}\n")


def main(argv: list[str]) -> int:
    if len(argv) < 2:
        sys.stderr.write("usage: golden_model.py <input.csv> [output.csv]\n")
        return 2
    input_path = argv[1]
    if len(argv) >= 3:
        with open(argv[2], "w", newline="") as f:
            run(input_path, f)
    else:
        run(input_path, sys.stdout)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
