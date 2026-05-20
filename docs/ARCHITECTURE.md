<!--
  Author: John Bagshaw
  SPDX-License-Identifier: Apache-2.0
-->

# Architecture

## 1. Top-level block diagram

```
                          aclk_axi (100 MHz)
                                 |
                                 v
                         +---------------+
              AXI-Lite   |               |  control / status
            ============>|  axi_lite_regs|<================
            (host)       |               |
                         +-------+-------+
                                 | reg fan-out (CDC: xpm_cdc_handshake)
                                 v
        aclk_data (400 MHz) ===========================================
                                                                       
        s_axis_*  +---------+   +-----------+   +-----------------+    
        (512b) -->| parser  |-->| hash      |-->| flow_table_stat |--+ 
                  | (L2/L3/ |   | (Toeplitz)|   | (4096 x 4-way)  |  | 
                  |  L4)    |   | 320b key  |   |                 |  | 
                  +---------+   +-----------+   +-----------------+  | 
                       |                                |             
                       |                                v             
                       |                       +-------------------+   
                       |                       | microburst_detect |   
                       |                       | (fast/slow EWMA)  |   
                       |                       +---------+---------+   
                       |                                 |             
                       v                                 v             
                 +------------+              +--------------------+    
                 | metadata   |------------->| congestion_score   |    
                 | (per pkt)  |   features   | (HLS C++ IP)       |    
                 +------------+              +----------+---------+    
                                                        |              
                                                        v              
                                          +----------------------------+
                                          | rate_control_policy_engine |
                                          +-------+--------------+-----+
                                                  |              |     
                                                  v              v     
                                        m_axis_* (512b)   m_action_axis 
                                        action_code in    (64b PFC hint)
                                        tuser, drop_mark                
```

The packet path is single-rail, single-direction, never gated. The action
stream is a separate AXI-Stream emitted only on PFC pause hints; it does not
share back-pressure with the packet path.

## 2. Pipeline timing (per-packet, SOP-aligned)

```
beat#  | 0           1           2           3           4           5
-------+-----------------------------------------------------------------
parse  | header     header      header      done        -           -
hash   |   -        key_walk    key_walk    hash_out    -           -
table  |   -          -         read_4way   compare     bypass_mux  -
ewma   |   -          -           -         compute     -           -
burst  |   -          -           -         ratio_cmp   -           -
score  |   -          -           -           -         hls_p0      hls_p1
policy |   -          -           -           -           -         decide
emit   |   -          -           -           -           -           -    -> beat6: SOP out
```

Effective latency from SOP-in to SOP-out for a min-sized packet is 6 cycles
at 400 MHz (~15 ns). Larger packets ride through the parser pipeline at
512 b / cycle without additional latency cost beyond the SOP critical path.

The flow_table_stats_engine performs read-modify-write within a single
effective cycle by using a 2-deep bypass register stage. If the in-flight
write address from the previous SOP matches the current read address, the
read port returns the bypassed in-flight value rather than the stale BRAM /
URAM content.

## 3. Clock-domain crossings

| # | From            | To              | Mechanism                | Signals               |
|---|-----------------|-----------------|--------------------------|-----------------------|
| 1 | aclk_axi 100 M  | aclk_data 400 M | xpm_cdc_handshake        | every RW config write |
| 2 | aclk_data 400 M | aclk_axi 100 M  | xpm_fifo_async (depth 8) | global counter sync   |
| 3 | aclk_data 400 M | aclk_axi 100 M  | xpm_cdc_single           | STATUS.overflow flag  |
| 4 | aclk_axi 100 M  | aclk_data 400 M | xpm_cdc_pulse            | CONTROL clear pulses  |

No combinational paths cross domains. No multi-bit buses cross without
handshake or async FIFO. Reset is generated per domain and synchronously
de-asserted by an xpm_cdc_async_rst followed by a synchronizer chain.

## 4. Flow table: BRAM / URAM budget

Per-entry packed struct = 256 bits (rounded from ~249 b for power-of-two
addressing). Bucket width = 4 ways x 256 b = 1024 b. Total storage = 4096
buckets x 1024 b = 4,194,304 bits = 524,288 bytes = 512 KiB.

| Resource | Per primitive | Needed | Count | Utilization on ZU9EG |
|---|---|---|---|---|
| URAM288 | 288 Kb (32 KiB) | 4 MiB total / 32 KiB | 16 URAM blocks | 16 / 96 (16.7%) |
| BRAM36 (alt) | 36 Kb | 4 MiB / 4.5 KiB | ~117 BRAM36 | ~117 / 912 (12.8%) |

Default mapping: URAM, 16 blocks, organized as 4 banks of 4 URAM (one bank
per way). Synthesis attribute pinned via `ram_style = "ultra"` on the bucket
storage. BRAM mapping is the fallback for boards without URAM (notably
older 7-series; not a target for this project).

## 5. Per-module resource ballpark (ZU9EG, estimates)

| Module | LUT | FF | BRAM36 | URAM | DSP |
|---|---|---|---|---|---|
| packet_metadata_parser | 3,500 | 4,000 | 0 | 0 | 0 |
| flow_hash_engine (Toeplitz) | 2,800 | 1,800 | 0 | 0 | 0 |
| flow_table_stats_engine | 4,500 | 5,000 | 4 (scratch) | 16 (table) | 8 |
| microburst_detector | 1,200 | 1,500 | 0 | 0 | 4 |
| congestion_score_engine (HLS) | 2,000 | 2,500 | 0 | 0 | 6 |
| rate_control_policy_engine | 900 | 1,100 | 0 | 0 | 0 |
| axi_lite_regs | 800 | 1,000 | 0 | 0 | 0 |
| top wrapper / CDC | 600 | 700 | 1 | 0 | 0 |
| **Total estimate** | **~16,300** | **~17,600** | **~5** | **16** | **~18** |

These are pre-synthesis ballparks for budgeting. Actual numbers will be
re-tabulated once Phase 2 RTL is implemented and synthesized.

## 6. Scaling path to 400G

The 200G demo is 512 b @ 400 MHz. The documented scaling path to 400G class
is 1024 b @ 400 MHz, which doubles the parser width and the hash throughput
but does not change the flow table dimensions: the table is one access per
SOP, and SOPs do not arrive faster on a wider bus. Specifically:

- Parser: replicate header-extract slices for two SOPs per cycle in the
  worst case (back-to-back 64 B packets); else widen byte selectors.
- Hash engine: instantiate two Toeplitz cores, share the 320 b key.
- Flow table: dual-port URAM, or duplicate the table for two read ports
  with merge-on-write. The 4-way set associativity already absorbs
  collision pressure at this width.
- Score engine: HLS C++ re-pipelined at II=1 with wider input bus; same
  formula.
- Targets: AMD Versal VCK190 or AMD Alveo U55C / U200; Intel Agilex 7.

The 400G path is documented only. Phase 1 does not implement it.

## 7. Reset, enable, clear

- `CONTROL.b0` enables the datapath; when 0, the parser drops `s_axis_tready`
  to 0 after the in-flight packet completes.
- `CONTROL.b1` clears all global statistics counters in one synchronized
  pulse on aclk_data.
- `CONTROL.b2` clears the flow table by walking valid bits to 0 across all
  16,384 entries. The clear is non-atomic from the host's view; the host
  must hold the engine disabled while a clear is pending. The engine
  raises STATUS.ready=0 during a clear.

## 8. Open items deferred to Phase 2

- ECN re-CRC: the engine sets the ECN bits in tuser. The downstream
  packet-rewriter (Phase 2) modifies the IPv4 / IPv6 header in-place and
  re-computes the L3 / L4 checksum. Phase 1 does not specify the rewriter.
- Drop FIFO: the downstream consumer of drop_mark is out of scope.
- External queue depth input: `queue_depth` is currently a parameter, not
  a live input. Phase 2 wires a `q_depth_in[7:0]` per-qid bus from the
  TX scheduler.
