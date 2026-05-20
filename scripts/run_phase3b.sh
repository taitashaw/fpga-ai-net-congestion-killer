#!/usr/bin/env bash
# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# run_phase3b.sh — headless Phase 3b driver.
#   1. Package top as IP
#   2. Create BD project + register IP repo
#   3. Build block design (PS + DMA + IP + interconnect)
#   4. Validate BD + generate wrapper
#   5. Synth -> impl -> route -> bitstream
#   6. Export BD diagram (SVG + PDF)
#   7. Parse reports + write reports/bd_summary.txt
#
# Fail-fast: any stage exiting non-zero stops the run.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

LOG_DIR="$ROOT/build"
mkdir -p "$LOG_DIR" "$ROOT/reports" "$ROOT/docs/img" "$ROOT/ip_repo" "$ROOT/bd"

run_step () {
  local label="$1"; local script="$2"
  local log="$LOG_DIR/${label}.log"
  echo
  echo "================================================================="
  echo "[run_phase3b] $label"
  echo "================================================================="
  if ! vivado -mode batch -nojournal -nolog -notrace -source "$script" >"$log" 2>&1; then
    echo "[run_phase3b] $label FAILED — tail of $log:"
    tail -60 "$log"
    exit 1
  fi
  echo "[run_phase3b] $label OK"
}

run_step package_ip       "$ROOT/scripts/package_top_as_ip.tcl"
run_step build_block      "$ROOT/scripts/build_block_design.tcl"
run_step synth_impl       "$ROOT/scripts/synth_impl_bitstream_bd.tcl"
run_step export_diagram   "$ROOT/scripts/export_bd_diagram.tcl"
run_step summary          "$ROOT/scripts/generate_bd_summary.tcl"

# Bitstream existence is the hard gate.
BIT="$ROOT/build/ai_congestion_bd_wrapper.bit"
if [[ ! -f "$BIT" ]]; then
  echo "[run_phase3b] FAIL — bitstream not generated at $BIT"
  exit 2
fi

cat "$ROOT/reports/bd_summary.txt"
echo
echo "[run_phase3b] PASS — bitstream at $BIT"
exit 0
