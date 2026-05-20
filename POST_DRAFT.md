Microbursts at 400G compress to single-microsecond windows. Software congestion control reacts in milliseconds. The math doesn't work — and AI training clusters pay the tax in tail latency.

I open-sourced a hardware accelerator that detects per-flow congestion at line rate:

→ Per-flow telemetry: 5-tuple Toeplitz hash → 4-way set-associative flow table, 16,384 entries
→ Dual-EWMA microburst detector (α=1/16 fast, α=1/256 slow) on bytes, packets, queue depth, ECN, and inter-arrival
→ 6-input weighted scoring → 0–255 score → PASS / ECN_MARK / RATE_LIMIT_HINT / DROP, plus separate PFC pause stream
→ 512-bit AXI4-Stream @ 400 MHz = 204.8 Gb/s line rate
→ Per-packet latency: ~13 cycles = 32.5 ns

Repo: github.com/taitashaw/fpga-ai-net-congestion-killer (v1.0.0)

What v1.0 ships:

17 SystemVerilog modules (~3,250 LOC), HLS C++ behavioral score engine, cycle-accurate Python golden model, 11,100-packet bit-exact testbench across 3 scenarios, Zynq UltraScale+ block design built and validated in IP Integrator with reproducible Tcl export.

What v1.1 adds (honest call-out):

OOC synth on ZU3EG OOMs in flow_table_stats_engine — Vivado's BRAM inference defeats the 4-way set-associative table's combinational parallel-read pattern even with per-way storage splits. v1.1: sequenced-FSM per-way reads with independent BRAM ports, sim re-verify, then bitstream and on-board validation on ZCU102.

Companion FPGA repos, both 400 MHz timing-closed:
github.com/taitashaw/flashattn-softmax-engine
github.com/taitashaw/kvcache-compress-engine

Building SmartNICs, programmable network silicon, or AI infrastructure where a microsecond matters — let's talk.

John Bagshaw | Senior FPGA Design Engineer (8+ years: CXL 2.0, HFT, AI accelerators, DDR4 pipelines on AMD Zynq UltraScale+ and Intel Agilex 7)

#FPGA #AIInfrastructure #Networking #SmartNIC #OpenSource
