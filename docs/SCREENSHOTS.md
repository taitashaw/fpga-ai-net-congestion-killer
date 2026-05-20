<!--
  Author: John Bagshaw
  SPDX-License-Identifier: Apache-2.0
-->

# Wave screenshot capture guide

Four pre-configured screenshots. Each tells one story in one screen.

## Setup

```
cd fpga-ai-net-congestion-killer
bash sim/run_all.sh            # produces smoke.wdb, microburst.wdb, random_bp.wdb
bash sim/run_xsim.sh rmw_stress 0   # produces rmw_stress.wdb
```

The `run_all.sh` script regenerates the trace + expected CSVs and the
.sv_in files automatically before running each sim.

## Shot 1 — `pipeline` — "end-to-end pipeline executes one packet"

```
bash sim/open_waves.sh smoke pipeline
```

What to do in the GUI:
  - Set zoom range to 0 to 50 ns after the first SOP (typically near
    150 ns simtime in the smoke run).
  - The Score group's `score_out` is configured ANALOG, height 32.
  - The `action_code` is ASCII radix; you should see `PASS` for every
    packet in this test.
  - Cursor at the SOP edge on s_axis_tvalid is the natural point
    to caption; the screenshot demonstrates the parser->hash->flow
    table->score->policy chain executing on one packet.

## Shot 2 — `microburst` — "burst detected, action escalates"

```
bash sim/open_waves.sh microburst microburst
```

What to do in the GUI:
  - Zoom to the region around packet 500..550 (the burst window).
    This is roughly simtime 8 us to 12 us in the microburst run.
  - Set `burst_flow_bucket` and `burst_flow_way` in the TB so the
    debug-peek signals follow the burst flow (default 0 / 0; for the
    microburst trace the burst flow is at bucket assigned at runtime
    by the hash — examine the trace metadata or use FLOW_SEL_INDEX
    if needed).
  - The Score group is ANALOG, height 64; the threshold reference
    lines are also ANALOG. Watch score climb past TH_MARK = 96 around
    packet 518.
  - The Action escalation row shows action_code as ASCII; you should
    see it step from PASS to ECN_MARK.

Caption point: cursor on the first ECN_MARK transition.

## Shot 3 — `rmw_bypass` — "back-to-back same-flow, no stall"

```
bash sim/open_waves.sh rmw_stress rmw_bypass
```

What to do in the GUI:
  - Zoom from the first SOP through ~10 cycles of activity.
  - The four addresses (s0_read_addr, s2_write_addr, s3_write_addr)
    should track the same bucket index across consecutive packets.
  - `bypass_hit_s2` and / or `bypass_hit_s3` should pulse high on
    packets 1, 2, 3 (the second through fourth packets) because the
    in-flight write to the same bucket is being forwarded to the
    read port.
  - `packet_count_read` is what came back from BRAM; `packet_count_
    writeback` is what's being written. The increment per packet
    should be exactly 1 even though the BRAM hasn't committed yet.

Caption point: cursor on a cycle where bypass_hit_s2 is high. This
is the "I actually handled hardware hazards" shot.

## Shot 4 — `backpressure` — "30% stall, no packet loss"

```
bash sim/open_waves.sh random_bp backpressure
```

What to do in the GUI:
  - Pick any 5 to 10 us window of the run.
  - `m_axis_tready` toggles randomly at 30%; `m_axis_tvalid` waits
    when downstream is not ready.
  - `axis_packet_fifo` fill_level is ANALOG height 64; you should
    see it oscillate as backpressure builds and drains.
  - `s_axis_tready` (the input back-pressure) drops to 0 when the
    FIFO fills, propagating the stall cleanly upstream.

Caption point: cursor on a stretch where fill_level peaks but never
hits full (wr_full stays 0).

## Notes

  - The .wcfg files are minimal: signal list per group. Color, height,
    and radix overrides for ANALOG / ASCII are inline where supported,
    but the XSim GUI may need a Save Wave Config to fully match.
  - If the GUI shows "wave config file not found," check that the
    .wdb exists in sim/build/ first (run_xsim.sh produces it).
