#!/usr/bin/env bash
###############################################################################
# publish.sh - Stage v1.0.0 release commit + tag (DOES NOT push)
#
# After this runs cleanly, review the commit with `git log -1 --stat` and then
# push manually:
#
#   git push -u origin main
#   git push origin v1.0.0
#
# Manual push is intentional - last-mile sanity check before the repo goes live.
###############################################################################

set -euo pipefail

VERSION="v1.0.0"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

echo "============================================================"
echo "Publishing $VERSION from $REPO_ROOT"
echo "============================================================"

# ---- Pre-flight checks -----------------------------------------------------

required_files=(
    "README.md"
    "LICENSE"
    ".gitignore"
    "POST_DRAFT.md"
    "FIRST_COMMENT.md"
    "rtl/top_ai_net_congestion_killer.sv"
    "rtl/flow_table_stats_engine.sv"
    "rtl/packet_metadata_pkg.sv"
    "ip_wrap/ai_net_congestion_killer_ip.sv"
    "scripts/create_bd.tcl"
    "scripts/bd_ai_net_congestion_killer_bd.tcl"
    "docs/img/block_diagram.png"
    "docs/img/block_diagram.pdf"
    "docs/img/block_diagram.svg"
)

echo ""
echo "Checking required files..."
missing=()
for f in "${required_files[@]}"; do
    if [[ ! -f "$f" ]]; then
        missing+=("$f")
        echo "  MISSING: $f"
    else
        echo "  OK     : $f"
    fi
done

if (( ${#missing[@]} > 0 )); then
    echo ""
    echo "ABORT: ${#missing[@]} required file(s) missing. Fix and re-run."
    exit 1
fi

# ---- Confirm remote is configured correctly --------------------------------

EXPECTED_REMOTE="github.com/taitashaw/fpga-ai-net-congestion-killer"
echo ""
echo "Git remote status:"
if git remote -v | grep -q "$EXPECTED_REMOTE"; then
    echo "  OK: origin points at $EXPECTED_REMOTE"
else
    echo "  WARN: no remote matches '$EXPECTED_REMOTE'"
    echo "  Current remotes:"
    git remote -v | sed 's/^/    /'
    echo ""
    echo "  If this is first push, add the remote first:"
    echo "    git remote add origin git@github.com:taitashaw/fpga-ai-net-congestion-killer.git"
    echo "    (or use https URL if SSH not set up)"
fi

# ---- Stage everything ------------------------------------------------------

echo ""
echo "Staging files..."
git add -A
echo "  Done. Tracked changes:"
git status --short | sed 's/^/    /'

# ---- Commit ----------------------------------------------------------------

# Don't commit if working tree is empty after add
if git diff --cached --quiet; then
    echo ""
    echo "Nothing to commit (working tree clean against HEAD). Skipping commit."
else
    echo ""
    echo "Creating commit..."
    git commit -m "Release $VERSION

FPGA AI-Net Congestion Killer v1.0.0

- 17 SystemVerilog modules (~3,250 LOC) + HLS C++ behavioral score engine
- 11,100-packet bit-exact verification against Python golden model
  (smoke 100, microburst 1000, random+backpressure 10000)
- Block design built and validated in Vivado IP Integrator 2025.2 for
  Zynq UltraScale+ (xczu3eg-sbva484-2-e), reproducible Tcl export
- 4 matplotlib analyses + XSim waveforms in docs/img/

v1.1 roadmap (open call): synth + impl + bitstream + on-board validation
on ZCU102, gated by sequenced-FSM restructuring of flow_table_stats_engine
to bypass Vivado's 4-parallel-read BRAM inference limitation.

Author: John Bagshaw
Companion repos:
  - github.com/taitashaw/flashattn-softmax-engine
  - github.com/taitashaw/kvcache-compress-engine
"
fi

# ---- Tag --------------------------------------------------------------------

if git rev-parse "$VERSION" >/dev/null 2>&1; then
    echo ""
    echo "Tag $VERSION already exists. Skipping tag creation."
else
    echo ""
    echo "Creating annotated tag $VERSION..."
    git tag -a "$VERSION" -m "Release $VERSION - hardware-accelerated network congestion control for AI clusters. Module-level RTL complete and bit-exact verified; Zynq UltraScale+ BD validated; OOC synth pending architectural rework (see v1.1 roadmap)."
fi

# ---- Final instructions ----------------------------------------------------

echo ""
echo "============================================================"
echo "DONE. Local commit + tag staged. NOTHING HAS BEEN PUSHED YET."
echo ""
echo "Review the commit:"
echo "    git log -1 --stat"
echo ""
echo "Then push to GitHub:"
echo "    git push -u origin main"
echo "    git push origin $VERSION"
echo ""
echo "After push, the repo is live at:"
echo "    https://github.com/taitashaw/fpga-ai-net-congestion-killer"
echo "    https://github.com/taitashaw/fpga-ai-net-congestion-killer/releases/tag/$VERSION"
echo "============================================================"
