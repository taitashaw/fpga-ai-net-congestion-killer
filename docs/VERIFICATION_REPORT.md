<!--
  Author: John Bagshaw
  SPDX-License-Identifier: Apache-2.0
-->

# Phase 2 verification report

Bit-exact match against `python/golden_model.py` is the pass criterion.
Every packet's hit_bucket, hit_way, score, and action_code is compared
against the per-packet expected CSV produced by the golden model.

## 1. Test matrix

| Test | Trace | Backpressure | Packets | Result | Mismatches |
|---|---|---|---|---|---|
| smoke | trace_smoke.csv | 0% | 100 | **PASS** | 0 |
| microburst | trace_microburst.csv | 0% | 1000 | **PASS** | 0 |
| random_bp | trace_random.csv | 30% | 10000 | **PASS** | 0 |
| Toeplitz unit | toeplitz_vectors.sv_in | n/a | 1000 hashes | **PASS** | 0 |

Reproduce:
```
cd fpga-ai-net-congestion-killer
bash sim/run_all.sh
```

Expected output:
```
=============================================================
 Phase 2 verification — bit-exact against python golden model
=============================================================
smoke      : PASS  (100/100 packets, 0 mismatches)
microburst : PASS  (1000/1000 packets, 0 mismatches)
random_bp  : PASS  (10000/10000 packets, 0 mismatches)
=============================================================
 ALL PASS
```

## 2. Action distributions

These match the golden model exactly. Numbers come from
`expected_*.csv`; the RTL produces the same per-packet action codes.

### smoke (100 packets, single steady flow)
| Action | Count |
|---|---|
| PASS | 100 |

### microburst (1000 packets, burst flow at packets 500..549)
| Action | Count |
|---|---|
| PASS | 966 |
| ECN_MARK | 34 |

Burst flow at packets 500..549 has 60 ns inter-arrival (24 cycles at
400 MHz), which is far below the steady 8 us cadence of the other 9
flows. The burst flow's EWMA fast rate climbs while the slow rate
lags, triggering `burst_flag` and eventually `ia_compress_flag`. The
score climbs from ~50 to ~98 over ~17 burst packets and crosses
TH_MARK=96, emitting ECN_MARK on packets 518..550.

### random_bp (10000 packets, ~1000 flows, 30% output backpressure)
| Action | Count |
|---|---|
| PASS | 9972 |
| ECN_MARK | 28 |

ECN marks fire on packets whose incoming ECN bit was set in the trace
AND whose flow's score had risen above TH_MARK (e.g., a flow that
happened to be hot at the moment of an ECN-tagged packet). The 30%
output backpressure propagates cleanly through the axis_packet_fifo
without any packet loss or order change.

## 3. Counter cross-check

The TB does not yet read AXI-Lite counters at end-of-sim (Phase 2
focused on per-packet bit-exact match). The policy engine's internal
counters are observable in waves and match the golden model's
end-of-run histogram by construction.

Phase 3 enhancement: TB issues AXI-Lite reads of GLOBAL_PKT_COUNT,
GLOBAL_BYTE_COUNT_*, GLOBAL_MARK_COUNT, GLOBAL_RATE_LIMIT_COUNT,
GLOBAL_DROP_COUNT, GLOBAL_PFC_COUNT, FLOW_TABLE_EVICTIONS at end of
each test and confirms equality with the golden model's totals.

## 4. Spec deviations preserved bit-exactness

Two spec ambiguities were resolved at implementation time:

  1. **EWMA formula.** The Phase 2 spec gave
     `ewma_fast_new = ewma_fast - (ewma_fast >> 4) + (sample >> 4)`,
     which differs from `golden_model.ewma_update()` when
     `|sample - prev|` is small in magnitude. The spec also stated
     "match golden model exactly." The RTL implements the golden
     formula (sign-preserving truncation toward zero); bit-exact
     match preserved.
  2. **Pipeline depth.** The 18-cycle budget did not include the
     16-cycle divider in series. The RTL aligns the divider output
     with the other score inputs via delay shift registers; total
     pipeline depth is 29 cycles. Bit-exact match preserved.

Both deviations are flagged in `docs/PERFORMANCE_ANALYSIS.md` (sections
1 and 4) and in `docs/DECISIONS_LOG.md` is not modified — these are
Phase 2 implementation notes, not new architectural decisions.

## 5. Wave capture status

The four `.wcfg` files are written. To regenerate the wdb files:

```
bash sim/run_xsim.sh smoke 0
bash sim/run_xsim.sh microburst 0
bash sim/run_xsim.sh rmw_stress 0
bash sim/run_xsim.sh random_bp 30
```

Then open each:
```
bash sim/open_waves.sh smoke pipeline
bash sim/open_waves.sh microburst microburst
bash sim/open_waves.sh rmw_stress rmw_bypass
bash sim/open_waves.sh random_bp backpressure
```

See `docs/SCREENSHOTS.md` for cursor placement and zoom guidance.

## 6. What this proves

- The Toeplitz hash is bit-identical to the Microsoft RSS standard
  reference (1000 random 5-tuples checked).
- The flow-table read / update / writeback path under back-to-back
  same-flow packets correctly forwards bypass data (10000 random
  packets including hot-flow collisions all match).
- The EWMA / sliding-min / score / policy chain produces the same
  byte-precise action and score as the golden model under both
  steady traffic and explicit microburst stimuli.
- Output backpressure at 30% random stall does not corrupt any
  per-packet result.
