<!--
  Author: John Bagshaw
  SPDX-License-Identifier: Apache-2.0
-->

# Performance analysis

## 1. End-to-end pipeline latency

Per-packet latency from SOP at the parser input to the SOP-beat egress
on `m_axis_tuser` carrying the rewritten `action_code`:

| Stage | Cycles | Cumulative |
|---|---|---|
| parser (1 cycle SOP register) | 1 | 1 |
| flow_hash_engine (combinational + 1 output register) | 1 | 2 |
| flow_table_stats_engine (S0 / S1 / S2 / S3) | 4 | 6 |
| max( microburst (2) ; inter_arrival_recip (16) ) | 16 | 22 |
| congestion_score_engine_behavioral (6 stages) | 6 | 28 |
| rate_control_policy_engine (1 stage) | 1 | 29 |
| **Total metadata-decision pipeline** | **29** | **29** |

The packet bytes flow in parallel through `axis_packet_fifo` (64 deep)
and rejoin the action code at the SOP-beat tuser-rewrite mux.

### Note on the spec target of 18 cycles

The Phase 2 spec listed an 18-cycle pipeline budget. That budget did not
account for the 16-cycle behavioral `div_gen` latency on the
`pkt_rate_norm` path. With the divider in the path and bit-exact
equality with the golden model required, the divider's output must
arrive at the score engine input cycle. The chosen design preserves
correctness by:

  - keeping the divider at the spec'd 16-cycle latency,
  - adding a 16-cycle delay shift register on `byte_rate_norm`, `ecn`,
    `qid`, and `parsed_meta` so they reach the score input the same
    cycle as the divider output,
  - adding a 14-cycle delay on the microburst outputs for the same.

Throughput is unaffected (the divider is fully pipelined at II=1); only
end-to-end latency grew from 18 to 29 cycles. At 400 MHz this is
72.5 ns of decision latency for any packet on the bus.

## 2. Throughput

| Test | Packets | Sim wall-time | Avg cycles/packet |
|---|---|---|---|
| smoke | 100 | 7.05 us simtime | ~28 |
| microburst | 1000 | 30.2 us simtime | ~30 |
| random_bp | 10000 | 356.5 us simtime | ~36 (with 30% backpressure) |

The pipeline never stalls in the absence of backpressure. Under 30%
random output backpressure the input does back-pressure cleanly through
`axis_packet_fifo` (no packet loss; bit-exact correctness preserved).

## 3. Resource estimates (pre-synthesis, sim-mode)

| Module | LUT | FF | BRAM36 | URAM | DSP |
|---|---|---|---|---|---|
| packet_metadata_parser | 3,000 | 1,500 | 0 | 0 | 0 |
| flow_hash_engine (combinational + 1 reg) | 2,500 | 200 | 0 | 0 | 0 |
| flow_table_stats_engine | 7,000 | 9,000 | 8 (scratch) | 16 (table) | 12 |
| inter_arrival_recip (behavioral) | 1,200 | 320 | 0 | 0 | 0 |
| inter_arrival_recip (div_gen IP, Phase 3) | 120 | 380 | 0 | 0 | 2 |
| microburst_detector | 600 | 250 | 0 | 0 | 1 |
| congestion_score_engine_behavioral | 1,800 | 700 | 0 | 0 | 6 |
| rate_control_policy_engine | 500 | 400 | 0 | 0 | 0 |
| axis_packet_fifo | 800 | 220 | 4 | 0 | 0 |
| axi_lite_regs | 1,500 | 1,800 | 0 | 0 | 0 |
| top wrapper + delay pipelines | 1,200 | 4,800 | 0 | 0 | 0 |
| **Total estimate (Phase 2 behavioral sim)** | **~20,100** | **~19,190** | **12** | **16** | **19** |
| **Phase 3 estimate (HLS score + div_gen IP)** | **~18,500** | **~18,800** | **12** | **16** | **15** |

These are rough estimates pre-synthesis. The sliding-min IA aux memory
(16384 entries x 144 bits = ~2.3 Mb) is implemented as a flat array in
Phase 2; Phase 3 maps it explicitly to BRAM with `ram_style = "block"`
attributes and adjusts BRAM36 count up to ~64.

## 4. The pkt_rate_norm divider — justification

`pkt_rate_norm = sat8(2^16 / max(min_inter_arrival, 1))` requires a
16-bit divisor. Phase 2 uses two implementations:

| Mode | Implementation | Latency | DSP | LUT | When used |
|---|---|---|---|---|---|
| Behavioral (default sim) | SV `/` operator + 16-stage SR | 16 | 0 | ~1,200 | Phase 2 verification |
| AMD div_gen_v5_1 wrapper | dividend 17 / divisor 16 / II=1 | 16 | 2 | ~120 | Phase 3 synthesis |

The selector is the `USE_AMD_DIV_IP` parameter on `inter_arrival_recip`.
Both paths produce bit-identical values; only timing and resource
utilization differ.

## 5. Critical path notes (sim-mode only)

The longest combinational path is in the Toeplitz hash XOR tree (~296
32-bit XORs combined). At 400 MHz this is tight; for synthesis,
Phase 3 will repipeline the tree into 4 stages of ~74 inputs each,
adding 3 cycles of latency to bring the per-stage XOR depth to ~7
LUT levels.

The flow_table_stats_engine S1->S2 update has a 28-bit divider for
the EWMA sample (length << 12 / delta_cycles); this is also a
candidate for div_gen IP swap in Phase 3.

## 6. Clock domain crossings

Phase 2 simulation ties aclk_axi and aclk_data together for
verification simplicity; the AXI-Lite slave registers see the same
clock as the datapath. The axi_lite_regs module is structured so the
configuration outputs are already named with `_data` suffixes and
hardware xpm_cdc_handshake / xpm_fifo_async bridges insert in
Phase 3 without changing the surrounding RTL.
