<!--
  Author: John Bagshaw
  SPDX-License-Identifier: Apache-2.0
-->

# Decisions log

Each pinned decision is numbered. Phase 2 RTL must conform to these; any
change requires a new entry, not an edit, plus a corresponding revision
of the affected spec section.

## 1. Datapath width = 512 bits at 400 MHz

Rationale. 512 b x 400 MHz = 204.8 Gb/s, comfortably above the 200G
demo target and below the 1024 b @ 400 MHz scaling point reserved for
Versal / Agilex. The number is also a clean multiple of one Ethernet
beat-per-cycle for typical jumbo and small-frame mixes, making the
parser's byte-selector logic align to 64-byte boundaries.

## 2. Demo target = ZCU102 (Zynq UltraScale+ ZU9EG)

Rationale. ZCU102 is the most accessible AMD board with sufficient URAM
(96 blocks) and DSP (2520 slices) for this design, and AMD Vivado / Vitis
support is mature. `BOARD_PART` is a top-level parameter so VCK190 and
Alveo U55C are drop-in for the 400G scaling exploration.

## 3. Two clock domains: aclk_data (400 MHz) and aclk_axi (100 MHz)

Rationale. The datapath is fully synchronous to 400 MHz. AXI-Lite at 100
MHz is the standard control-plane rate, lets the host CPU on the PS issue
register reads / writes without timing closure pressure, and keeps the
CDC count small. CDC mechanisms are pinned: `xpm_cdc_handshake` for RW
config writes, `xpm_fifo_async` for status counter readbacks. Every
crossing is enumerated in ARCHITECTURE.md.

## 4. Raw Ethernet bytes on tdata, no pre-parsed metadata

Rationale. Many internal datapaths pre-parse and pass metadata sideband;
this design intentionally parses in hardware so the engine is drop-in
behind any standard 100 / 200G MAC without an external parser. The
parser cost is small (~3.5k LUT) and the integration value is large.

## 5. `s_axis_tuser` SOP-only sideband layout

Rationale. tuser is asserted with SOP only, never per-beat, which keeps
the parser's sideband sampling at one cycle per packet. Fields are: SOP
flag, ECT hint, queue_id (8 bits = 256 qids), reserved. The 256-qid space
matches the PFC enable bitmap dimension.

## 6. Action enum 6 bits, 5 active codes, 58 reserved

Rationale. 6 bits is the minimum that comfortably accommodates the five
defined actions and leaves room for future codes (e.g., per-flow shaping
class, telemetry sampling marker) without changing the tuser layout.

## 7. PFC on a separate action stream, not on the packet stream

Rationale. PFC is an L2 control event addressed to a peer-side scheduler
on a per-qid basis. It is not naturally a per-packet event. Multiplexing
PFC onto the packet stream would force the downstream consumer to inspect
every packet for PFC, which is wasteful and couples back-pressure.
Separating into `m_action_axis_*` keeps the packet stream lean.

## 8. Toeplitz hash, 320-bit programmable key, Microsoft RSS standard default

Rationale. Toeplitz is the de facto NIC RSS standard, well-characterized,
and bit-reproducible across vendors. Programmability of the key is
required for production environments that need DoS resilience by
randomizing the key on boot. The 40-byte Microsoft default is the
interoperable choice for first bring-up.

## 9. Bucket index = hash[11:0], way preference = hash[13:12]

Rationale. 4096 buckets gives a sub-1% collision rate for ~10k flows at
4-way set associativity. Using independent bit-slices of the hash for
bucket and way avoids the way-preference biasing the bucket distribution.

## 10. Flow table = 4096 x 4-way, 256-bit entry, URAM-backed

Rationale. 16k entries cover realistic data-center workloads. 256 b per
entry rounds up from the ~249 b of useful fields and gives a clean 1 Kb
bucket width = one URAM word, allowing a single-cycle 4-way read with no
internal bus splitting.

## 11. Approximate LRU eviction via `last_timestamp` minimum

Rationale. True LRU costs N-way counters on every access; approximate LRU
via timestamp comparison costs one subtract per way and is enough for
flow-table eviction policy where the cost of an occasional sub-optimal
eviction is one extra miss, not a correctness issue.

## 12. RMW with 2-deep bypass register stage

Rationale. URAM read latency is 2 cycles. With back-to-back SOPs to the
same bucket the read would return stale data. A 2-deep bypass register
forwards the in-flight write to the read port when addresses match,
restoring single-cycle effective semantics. The depth of 2 matches the
URAM read latency.

## 13. Dual-timescale EWMA, alpha = 1/16 fast, 1/256 slow

Rationale. The fast EWMA captures microburst dynamics on the order of
~16 packets; the slow EWMA tracks the baseline over ~256 packets. Their
ratio is a robust burst detector because both numerator and denominator
are in the same unit and offsets cancel. Powers-of-two alpha give
shift-only update arithmetic.

## 14. Q12.12 fixed-point for EWMA rates

Rationale. 24-bit Q12.12 covers a dynamic range from ~2e-4 to ~4096 in
fixed units, sufficient for normalized rate tracking. Integer shifts
implement the EWMA update with no DSP.

## 15. Inter-arrival compression detector: sliding-min over 8 samples

Rationale. A single short inter-arrival can be noise. The sliding-min
over 8 packets distinguishes a true compression event (sustained short
gaps) from outliers. Window of 8 is one URAM word at the per-flow row,
so the storage cost is in the structural noise.

## 16. Congestion score engine in Vitis HLS C++ as a black-box IP

Rationale. The score formula will iterate during tuning (weight
trade-offs, signal additions). HLS lets us re-spin the IP from a single
C++ source. The RTL wrapper is a thin pass-through. There is **no**
parallel hand-RTL implementation; we are committing to HLS for this
block specifically.

## 17. Integer arithmetic for the score formula

Rationale. The formula uses 8-bit unsigned signals and 8-bit unsigned
weights summing to <= 256 + saturation, fits comfortably in fixed-point
without DSP, and is deterministic across simulation and silicon.

## 18. Default thresholds = 96 / 160 / 224

Rationale. Roughly mid-points of the four score quartiles: 0..95 PASS,
96..159 MARK, 160..223 RATE_LIMIT, 224..255 DROP. Tunable by the host.

## 19. Default weights sum = 288 (> 256), saturation enabled

Rationale. 288 > 256 means a saturated score requires multiple signals
simultaneously, which is the desired behavior: no single signal can
drive the score to DROP alone, but combined signals can.

## 20. Counters saturate, never wrap

Rationale. A wrapping counter is hostile to the host's rate
calculations. Saturation at 0xFFFF_FFFF is a clean signal that the host
should poll faster or clear stats and restart its rate window.

## 21. Engine is non-gating: DROP emits packet with drop_mark

Rationale. The engine is on a shared inline path. Gating mid-packet can
back-pressure upstream and cascade. The contract is: every packet that
enters exits; DROP is a label, and a downstream block (not in scope for
Phase 1) consumes drop_mark.

## 22. PFC hint is emitted in parallel with DROP, not in place of

Rationale. When the policy engine decides DROP and the PFC_ENABLE bit
for that qid is set, both effects occur: the packet emits with DROP
labeling, and a separate beat fires on `m_action_axis_*` with
PFC_PAUSE_HINT. The two signals address different layers and should not
be mutually exclusive.

## 23. Flow inspection via FLOW_SEL_* is best-effort, not atomic

Rationale. Atomic readback would require gating the datapath, which
violates decision 21. The best-effort latch is acceptable for
telemetry. Atomic flow dumps are a Phase 2 DMA feature.

## 24. The 400G figure is a documented scaling path, never a demo claim

Rationale. At pinned parameters (512 b @ 400 MHz) the demo is 200G. The
400G scaling path is 1024 b @ 400 MHz on Versal / Agilex; calling the
200G demo "400G" would be misleading. Documentation must state the
distinction every time.
