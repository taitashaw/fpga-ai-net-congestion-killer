#!/usr/bin/env bash
# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# run_all.sh
# Headless Phase 3 driver: synth -> impl -> reports -> summary.
# Exits non-zero on any vivado error or on methodology / DRC criticals.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

mkdir -p build reports

LOG="$ROOT/build/full_flow.log"
: > "$LOG"

run_step () {
  local name="$1"; shift
  echo "============================================================="
  echo "[run_all] $name"
  echo "============================================================="
  if ! "$@" >> "$LOG" 2>&1; then
    echo "[run_all] $name FAILED — last 40 lines:"
    tail -40 "$LOG"
    exit 1
  fi
}

# 1. Synthesis (OOC).
run_step "synthesis" \
  vivado -mode batch -nojournal -nolog -notrace \
         -source "$ROOT/scripts/run_synth.tcl"

# 2. Implementation.
run_step "implementation" \
  vivado -mode batch -nojournal -nolog -notrace \
         -source "$ROOT/scripts/run_impl.tcl"

# 3. Parse reports + write summary.
run_step "summary" \
  vivado -mode batch -nojournal -nolog -notrace \
         -source "$ROOT/scripts/generate_reports.tcl"

# 4. Methodology / DRC sanity check.
METH_RPT="$ROOT/reports/methodology_post_route.rpt"
DRC_RPT="$ROOT/reports/drc_post_route.rpt"

meth_crit=$(grep -cE "(CRITICAL WARNING|^\s*\[CRITICAL\])" "$METH_RPT" 2>/dev/null || echo 0)
drc_crit=$(grep -cE "(CRITICAL WARNING|^\s*\[CRITICAL\])"  "$DRC_RPT"  2>/dev/null || echo 0)

echo
cat "$ROOT/reports/summary.txt"

if [[ "${meth_crit:-0}" -gt 0 || "${drc_crit:-0}" -gt 0 ]]; then
  echo
  echo "[run_all] FAIL — methodology critical=$meth_crit  drc critical=$drc_crit"
  exit 2
fi

echo
echo "[run_all] PASS"
exit 0
