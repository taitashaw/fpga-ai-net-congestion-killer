#!/usr/bin/env bash
# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# Runs the three core Phase 2 tests and prints a one-line summary per
# test. Exits non-zero if any test fails.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# Regenerate traces + expected (idempotent; cheap).
python3 python/generate_packet_traces.py >/dev/null
python3 python/generate_packet_traces.py --mode rmw_stress --packets 4 --out trace_rmw_stress.csv >/dev/null
for t in smoke microburst random rmw_stress; do
  python3 python/golden_model.py "trace_${t}.csv" > "expected_${t}.csv"
done
python3 python/csv_to_sv_input.py \
  --trace trace_smoke.csv --trace trace_microburst.csv --trace trace_random.csv --trace trace_rmw_stress.csv \
  --expected expected_smoke.csv --expected expected_microburst.csv --expected expected_random.csv --expected expected_rmw_stress.csv \
  >/dev/null

FAIL=0
echo "============================================================="
echo " Phase 2 verification — bit-exact against python golden model"
echo "============================================================="
for spec in "smoke 0" "microburst 0" "random_bp 30"; do
  test_name="${spec% *}"
  bp="${spec##* }"
  bash sim/run_xsim.sh "$test_name" "$bp" > /tmp/${test_name}_run.log 2>&1
  rc=$?
  line=$(grep -E "^${test_name} : (PASS|FAIL)" /tmp/${test_name}_run.log | tail -1)
  if [[ "$rc" -ne 0 || -z "$line" ]]; then
    echo "${test_name}      : FAIL (run error)"
    FAIL=1
  else
    printf "%-10s : %s\n" "$test_name" "${line#${test_name} : }"
    [[ "$line" == *FAIL* ]] && FAIL=1
  fi
done

if [[ $FAIL -eq 0 ]]; then
  echo "============================================================="
  echo " ALL PASS"
  exit 0
fi
echo "============================================================="
echo " FAILURES PRESENT"
exit 1
