#!/usr/bin/env bash
# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# Runs a single xsim test. Args:
#   $1 = test name (smoke|microburst|random|random_bp|rmw_stress)
#   $2 = backpressure percent (0..100). Default 0.

set -euo pipefail

TEST="${1:-smoke}"
BP="${2:-0}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/sim/build"
mkdir -p "$BUILD"

# Map test name to trace / expected files.
case "$TEST" in
  smoke)       TRACE=trace_smoke.sv_in;      EXPECTED=expected_smoke.sv_in ;;
  microburst)  TRACE=trace_microburst.sv_in; EXPECTED=expected_microburst.sv_in ;;
  random)      TRACE=trace_random.sv_in;     EXPECTED=expected_random.sv_in ;;
  random_bp)   TRACE=trace_random.sv_in;     EXPECTED=expected_random.sv_in;     BP=30 ;;
  rmw_stress)  TRACE=trace_rmw_stress.sv_in; EXPECTED=expected_rmw_stress.sv_in ;;
  *) echo "unknown test '$TEST'"; exit 2 ;;
esac

cd "$BUILD"

# Compile if not already compiled (snapshot present).
if [[ ! -d xsim.dir/work.tb_top ]]; then
  echo "[run_xsim.sh] compiling..."
  rm -rf xsim.dir xvlog.* xelab.*
  xvlog -sv -i "$ROOT/rtl" \
    "$ROOT/rtl/packet_metadata_pkg.sv" \
    "$ROOT/rtl/axis_pipeline_register.sv" \
    "$ROOT/rtl/axis_packet_fifo.sv" \
    "$ROOT/rtl/pipe_divu.sv" \
    "$ROOT/rtl/inter_arrival_recip.sv" \
    "$ROOT/rtl/packet_metadata_parser.sv" \
    "$ROOT/rtl/flow_hash_engine.sv" \
    "$ROOT/rtl/flow_table_stats_engine.sv" \
    "$ROOT/rtl/microburst_detector.sv" \
    "$ROOT/rtl/congestion_score_engine_behavioral.sv" \
    "$ROOT/rtl/congestion_score_engine.sv" \
    "$ROOT/rtl/rate_control_policy_engine.sv" \
    "$ROOT/rtl/axi_lite_regs.sv" \
    "$ROOT/rtl/top_ai_net_congestion_killer.sv" \
    "$ROOT/tb/tb_pkg.sv" \
    "$ROOT/tb/tb_top.sv" >/dev/null
  xelab -L work tb_top -timescale 1ns/1ps -debug typical >/dev/null
fi

LOG="$BUILD/${TEST}.log"
WDB="$BUILD/${TEST}.wdb"

echo "[run_xsim.sh] running $TEST  (trace=$TRACE  bp=$BP%)"
xsim --runall tb_top \
  -wdb "$WDB" \
  -tclbatch "$ROOT/sim/waves.tcl" \
  -onerror quit \
  -testplusarg "pkt_trace=$ROOT/$TRACE" \
  -testplusarg "expected=$ROOT/$EXPECTED" \
  -testplusarg "test_name=$TEST" \
  -testplusarg "backpressure=$BP" 2>&1 | tee "$LOG"

# One-line summary from log.
if grep -q "^$TEST : PASS" "$LOG"; then
  exit 0
fi
echo "[run_xsim.sh] $TEST FAILED"
exit 1
