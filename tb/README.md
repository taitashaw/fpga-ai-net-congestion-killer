<!--
  Author: John Bagshaw
  SPDX-License-Identifier: Apache-2.0
-->

# Phase 2 test plan

Phase 1 contains the testbench scaffolding only: `tb_pkg.sv` is fully
implemented, `tb_top_smoke.sv` has the clock / reset generator and the
DUT-instantiation comment block. The bodies are Phase 2 work. This
document specifies what those bodies must do.

## 1. Test suite layout

| Test | DUT-driven input | Expected source | Pass criterion |
|---|---|---|---|
| smoke | `trace_smoke.csv` (100 pkts, single flow) | `expected_smoke.csv` from `golden_model.py` | 100% rows match on (bucket, way, action); score within +/-1 |
| microburst | `trace_microburst.csv` (1000 pkts, 10 flows, burst @ 500) | `expected_microburst.csv` | action transitions on burst flow match the golden CSV beat-for-beat; non-burst flows stay PASS |
| random | `trace_random.csv` (10k pkts, ~1000 flows) | `expected_random.csv` | per-bucket action histograms equal; total eviction count within +/-1 |
| reg | host-only AXI-Lite scrubber | self | every RW reg reads back what was written; every RO reg resets to its documented value; CONTROL.clear_stats zeros the GLOBAL_* counters |

Each test produces a one-line PASS / FAIL summary at $finish, plus an
optional verbose mismatch dump enabled by `+verbose` plusarg.

## 2. Score tolerance

The golden model uses pure integer arithmetic that exactly matches the
RTL semantics, so scores should be bit-identical. The +/-1 tolerance
above is a guard against round-toward-zero edge cases in the HLS-
exported score engine when the synthesizer chooses signed vs unsigned
intermediate widths. Any tolerance failure flags a real HLS bug, not a
spec ambiguity.

## 3. Stimulus generator

Phase 2 will provide a SystemVerilog packet-byte rasterizer that takes
a `trace_row_t` queue and produces beat-by-beat `s_axis_*` activity:

- one packet per row; first beat at `ts_ns` converted to a cycle count
- beat count = ceil(length / 64)
- last beat sets tlast=1 with the right tkeep
- tuser on SOP carries sop=1, ect=(ecn != 0), queue_id from the row
- payload bytes are deterministic (length-derived pattern); the engine
  parses headers only, so payload pattern is don't-care

A separate IPv4 / IPv6 header builder lives in `tb_pkg.sv` (Phase 2
extension) so the parser sees real Ethernet + IPv4 + TCP / UDP bytes.

## 4. AXI-Lite host model

Phase 2 will instantiate `axi_lite_if.master` and drive a simple host
transactor:

- `write(addr, data)` blocking
- `read(addr)` blocking, returns data
- `poll(addr, mask, value)` blocking until `(read(addr) & mask) == value`

The host's first action in every test is `write(ADDR_CONTROL, 32'h1)`
to enable the datapath, then `poll(ADDR_STATUS, 32'h1, 32'h1)` for
ready.

## 5. Coverage

Functional coverage points to be added in Phase 2:

- Every action_code value emitted at least once over the random test.
- Every bucket touched at least once over the random test (4096 bins).
- Every PFC enable-bit position toggled at least once.
- A hit and a miss on the same bucket on consecutive packets (RMW
  bypass coverage point).
- An eviction event (eviction_count incremented).
- CONTROL.clear_flow_table during enable=0 then re-enable.

These coverage goals validate that the random trace is wide enough; if
they fail to close, the random trace generator parameters need tuning.

## 6. Running

```
# Phase 1 (today): the testbench is a skeleton, run only the golden model.
python3 python/generate_packet_traces.py
python3 python/golden_model.py trace_smoke.csv > expected_smoke.csv
python3 python/golden_model.py trace_microburst.csv > expected_microburst.csv
python3 python/golden_model.py trace_random.csv > expected_random.csv

# Phase 2 (next): a Makefile or run.tcl will invoke an SV simulator
# (Questa / Xcelium / Vivado xsim) with the test list above.
```

## 7. Out of scope for Phase 1

- Simulator-specific run scripts (Makefile, run.tcl, vsim.tcl).
- SystemVerilog DPI for CSV ingest. Phase 2 will use `$fopen` /
  `$fscanf` from native SV; no DPI required.
- UVM harness. The Phase 2 testbench is intentionally direct-driven
  SystemVerilog, not UVM, to keep build dependencies minimal.
