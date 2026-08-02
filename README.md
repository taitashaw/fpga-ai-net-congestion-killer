# FPGA AI-Net Congestion Killer

Hardware-accelerated network congestion control for AI training clusters and SmartNIC-class deployments. Detects microbursts and per-flow congestion at line rate, classifies each packet into a 4-action policy (PASS / ECN_MARK / RATE_LIMIT_HINT / DROP) plus a separate PFC pause stream, all in single-microsecond response time.

Author: **John Bagshaw** — Senior FPGA Design Engineer (8+ years)

![Block diagram](docs/img/block_diagram.png?v=2)

---

## The problem

At 400 GbE line rate, a single microburst lasts about 1 µs. Software-based congestion control (TCP, BBR, DCQCN, etc.) reacts in milliseconds — a 1,000× latency gap. AI training clusters running collective operations across hundreds of GPUs pay this gap as p99 tail latency, which determines the wall-clock duration of every training step. Closing this gap requires hardware that observes traffic and emits congestion decisions in the data plane.

## Architecture

```
   [ 512-bit AXI4-Stream packet input @ 400 MHz target ]
                            │
                            ▼
              ┌───────────────────────────┐
              │  packet_metadata_parser   │  raw Ethernet → 5-tuple + meta
              └───────────────────────────┘
                            │
                            ▼
              ┌───────────────────────────┐
              │     flow_hash_engine      │  Toeplitz 5-tuple hash
              └───────────────────────────┘
                            │
                            ▼
              ┌───────────────────────────┐    ┌──────────────────────┐
              │  flow_table_stats_engine  │←──→│  16,384-entry        │
              │  (4-way set-associative)  │    │  per-flow stats      │
              └───────────────────────────┘    └──────────────────────┘
                            │
                            ▼
              ┌───────────────────────────┐
              │   microburst_detector     │  dual-EWMA (fast α=1/16,
              │                           │   slow α=1/256)
              └───────────────────────────┘
                            │
                            ▼
              ┌───────────────────────────┐
              │  congestion_score_engine  │  6-input weighted score
              │   (HLS-derived, 0-255)    │
              └───────────────────────────┘
                            │
                            ▼
              ┌───────────────────────────┐
              │ rate_control_policy_engine│  threshold ladder →
              │                           │   PASS/ECN/RATE/DROP
              └───────────────────────────┘
                            │
                            ├──→ tagged packet output (512-bit AXIS)
                            └──→ PFC action stream (side channel)
```

### Per-packet processing budget

| Module | Latency budget |
|---|---|
| Packet metadata parse | 2 cycles |
| Toeplitz 5-tuple hash | 1 cycle |
| Flow table read + EWMA update | 3 cycles |
| Microburst dual-EWMA | 2 cycles |
| Score (6-input weighted sum) | 4 cycles |
| Threshold + action emit | 1 cycle |
| **Total module latency** | **~13 cycles @ 400 MHz = 32.5 ns** |

### Score engine inputs and default weights

| Input | Weight | Rationale |
|---|---|---|
| Bytes (fast EWMA) | 48 | volume-based congestion signal |
| Packets (fast EWMA) | 32 | rate-based congestion signal |
| Queue depth | 64 | direct backpressure signal |
| ECN markings | 64 | downstream congestion notification |
| Microburst delta | 48 | fast-EWMA − slow-EWMA |
| Inter-arrival 1/Δ | 32 | rate proxy when packets are sparse |

Action thresholds: PASS < 96 ≤ ECN_MARK < 160 ≤ RATE_LIMIT_HINT < 224 ≤ DROP.

---

## Verification status

| Test bench | Packets | Result |
|---|---|---|
| smoke | 100 | **100/100 bit-exact** vs golden |
| microburst | 1,000 | **1,000/1,000 bit-exact** vs golden |
| random+backpressure | 10,000 | **10,000/10,000 bit-exact** vs golden |
| Toeplitz unit | 1,000 | **1,000/1,000 PASS** |
| **Total** | **12,100 packets** | **all bit-exact** |

The Python golden model (`python/golden_model.py`) is the ground truth. It implements integer-exact EWMA, Toeplitz hashing, and the score formula. The RTL passes every scenario with zero deviation from the golden's per-cycle output.

See `docs/img/` for the matplotlib analyses:
- `post_score_timeline.png` — score over time, all 11,100 packets
- `post_ewma_overlay.png` — fast vs slow EWMA during microburst
- `post_action_distribution.png` — PASS/ECN/RATE/DROP breakdown
- `post_inter_arrival_hist.png` — 1/Δ proxy distribution

---

## Block design (Zynq UltraScale+ integration)

The IP integrates into a Zynq UltraScale+ MPSoC system via AXI DMA over PS HP0_FPD (data plane) and AXI-Lite over PS HPM0_FPD (control plane). Target part: `xczu3eg-sbva484-2-e`.

The BD canvas is captured at `docs/img/block_diagram.{png,pdf,svg}`. The reproducible Tcl that builds this BD from scratch is at `scripts/bd_ai_net_congestion_killer_bd.tcl` (auto-generated by `write_bd_tcl`).

To rebuild the BD on your own machine:

```bash
cd ai_net_congestion_killer_soc   # the Vivado project
vivado -mode gui &
# In Tcl console:
source scripts/create_bd.tcl
```

---

## What v1.0.0 ships

- 17 SystemVerilog modules (~3,250 LOC) including the IP packaging wrapper
- HLS C++ behavioral reference for `congestion_score_engine`
- Cycle-accurate Python golden model + 11,100-packet generated traffic CSV
- Three full Phase-2 SystemVerilog testbenches with scoreboards
- Block design built and **validated** in Vivado IP Integrator 2025.2, with reproducible Tcl export
- Matplotlib analyses, XSim waveform configurations (`sim/*.wcfg`)
- Vivado Tcl flow scripts for OOC synthesis, IP packaging, BD construction

## What v1.1 will add

| Item | Status / blocker |
|---|---|
| OOC synth + post-route timing/utilization | Currently blocked by Vivado BRAM inference on the 4-way set-associative `flow_table_stats_engine`. Per-way storage splits are already in place — the remaining blocker is the *combinational 4-parallel-read* logic, which still forces FF inference. Fix is structural: sequence the 4 reads via a small FSM so each per-way BRAM presents a single-port read. Sim must be re-verified bit-exact because cycle latency may shift. |
| BD synth + impl + bitstream on ZU3EG | Gated by OOC fix above. |
| Hardware-in-loop validation on ZCU102 | Gated by bitstream. |
| AMD `div_gen` IP for inter-arrival reciprocal | Currently behavioral. |
| IPv6 packet parser path | v1.0 is IPv4 only. |

## Companion FPGA repositories (both 400 MHz timing-closed, same author)

- `github.com/taitashaw/flashattn-softmax-engine` — single-pass softmax with online statistics, WNS +0.413 ns, 16/16 tests
- `github.com/taitashaw/kvcache-compress-engine` — 8× KV-cache compression engine for transformer inference

---

## Repository layout

```
rtl/                  # 15 SystemVerilog modules + 1 package + 1 sim-only ref
ip_wrap/              # IP packaging wrapper with AXI interface inference
hls/                  # C++ behavioral score engine + testbench
tb/                   # Phase-2 SystemVerilog testbenches + scoreboards
sim/                  # run_all.sh driver + waveform configs
scripts/              # Vivado Tcl: OOC synth, IP packaging, BD construction
constraints/          # XDC timing + I/O constraints
python/               # Golden model + traffic generator + analysis
docs/                 # Architecture, register map, decisions, performance, BD image
reports/              # Synth + impl reports (populated after Phase 3 OOC)
```

## Build & run

OOC simulation:
```bash
bash sim/run_all.sh                    # 11,100-packet bit-exact verification
```

OOC synthesis (target ZU3EG-2-e):
```bash
bash scripts/run_all.sh                # synth + impl + reports
```

Block design + IP packaging:
```bash
vivado -mode gui &
# In Tcl console:
source scripts/setup_env.tcl
source scripts/create_bd.tcl
```

---

## License

Apache License 2.0 — see `LICENSE`.

Copyright 2026 John Bagshaw.

## Author

**John Bagshaw** — Senior FPGA Design Engineer, North York, Toronto.

8+ years across CXL 2.0, HFT, GNSS, quantum tech, AI accelerators, and DDR4 pipelines on AMD Zynq UltraScale+ and Intel Agilex 7.

LinkedIn: [linkedin.com/in/jotshaw](https://www.linkedin.com/in/jotshaw/)
GitHub: [github.com/taitashaw](https://github.com/taitashaw)

---

## Author

**John Bagshaw** -- Founder, [ShawSilicon](https://shawsilicon.ai) | Senior FPGA Design Engineer, 8+ years in production FPGA/RTL design

CXL protocol integration, DDR4 memory controllers, multi-clock domain architectures, AXI4/Avalon-MM interfaces, and production verification on Intel Agilex 7 and AMD Zynq UltraScale+ platforms.

ShawSilicon runs fixed-scope RTL audits and verifies chip engineers on a four-stage technical screen. [shawsilicon.ai](https://shawsilicon.ai)

[![GitHub](https://img.shields.io/badge/GitHub-taitashaw-181717?style=flat-square&logo=github)](https://github.com/taitashaw)
[![LinkedIn](https://img.shields.io/badge/LinkedIn-jotshaw-0A66C2?style=flat-square&logo=linkedin)](https://www.linkedin.com/in/jotshaw/)
[![Website](https://img.shields.io/badge/Website-shawsilicon.ai-FF6B35?style=flat-square&logo=safari)](https://shawsilicon.ai)
