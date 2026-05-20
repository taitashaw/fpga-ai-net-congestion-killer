#!/usr/bin/env bash
# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
#
# Launches the xsim GUI on a previously captured .wdb.
# Usage: open_waves.sh <test_name> <wave_config>
#   test_name   : smoke | microburst | random_bp | rmw_stress
#   wave_config : pipeline | microburst | rmw_bypass | backpressure

set -euo pipefail

TEST="${1:-smoke}"
CFG="${2:-pipeline}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WDB="$ROOT/sim/build/${TEST}.wdb"
WCFG="$ROOT/sim/wave_${CFG}.wcfg"

if [[ ! -f "$WDB" ]]; then
  echo "missing $WDB — run sim/run_xsim.sh $TEST first"
  exit 2
fi
if [[ ! -f "$WCFG" ]]; then
  echo "missing $WCFG"
  exit 2
fi

xsim --gui "$WDB" -view "$WCFG"
