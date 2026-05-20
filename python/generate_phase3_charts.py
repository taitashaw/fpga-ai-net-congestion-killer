#!/usr/bin/env python3
# Author: John Bagshaw
# SPDX-License-Identifier: Apache-2.0
"""
Generate the four post-implementation summary charts referenced from
docs/SCREENSHOTS.md and the verification report:

  docs/img/post_action_distribution.png
  docs/img/post_score_timeline.png
  docs/img/post_inter_arrival_hist.png
  docs/img/post_ewma_overlay.png

All charts are generated from the Phase 1 / Phase 2 CSV artifacts. The
EWMA overlay re-runs the golden model on trace_microburst.csv so it can
sample per-packet ewma_rate_fast / ewma_rate_slow / burst_flag values
from the burst flow's entry directly.

No third-party deps beyond matplotlib + numpy.
"""

from __future__ import annotations

import argparse
import csv
import os
import sys

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import golden_model as gm

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
IMG_DIR   = os.path.join(REPO_ROOT, "docs", "img")
os.makedirs(IMG_DIR, exist_ok=True)

# ---------------------------------------------------------------------------
# Shared style
# ---------------------------------------------------------------------------
plt.rcParams.update({
    "figure.dpi":        110,
    "savefig.dpi":       150,
    "savefig.bbox":      "tight",
    "font.size":         10,
    "axes.titlesize":    12,
    "axes.titleweight":  "bold",
    "axes.labelsize":    10,
    "axes.grid":         True,
    "grid.linestyle":    ":",
    "grid.alpha":        0.5,
    "axes.spines.top":   False,
    "axes.spines.right": False,
})

ACTIONS = ["PASS", "ECN_MARK", "RATE_LIMIT_HINT", "DROP"]
ACTION_COLORS = {
    "PASS":            "#5b8def",
    "ECN_MARK":        "#f4a261",
    "RATE_LIMIT_HINT": "#e07a5f",
    "DROP":            "#b23a48",
}

TH_MARK       = 96
TH_RATE_LIMIT = 160
TH_DROP       = 224


# ---------------------------------------------------------------------------
# CSV helpers
# ---------------------------------------------------------------------------
def read_expected(path: str) -> list[dict]:
    rows = []
    with open(path) as f:
        for r in csv.DictReader(f):
            if r["pkt_id"].startswith("#"):
                continue
            rows.append({
                "pkt_id":     int(r["pkt_id"]),
                "hit_bucket": int(r["hit_bucket"]),
                "hit_way":    int(r["hit_way"]),
                "score":      int(r["score"]),
                "action":     r["action"],
            })
    return rows


def read_trace(path: str) -> list[dict]:
    rows = []
    with open(path) as f:
        for r in csv.DictReader(f):
            rows.append({
                "pkt_id": int(r["pkt_id"]),
                "ts_ns":  float(r["ts_ns"]),
                "length": int(r["length"]),
            })
    return rows


def count_actions(rows: list[dict]) -> dict[str, int]:
    counts = {a: 0 for a in ACTIONS}
    for r in rows:
        a = r["action"]
        if a in counts:
            counts[a] += 1
    return counts


# ---------------------------------------------------------------------------
# Chart 1 — action distribution
# ---------------------------------------------------------------------------
def chart_action_distribution() -> None:
    mb = count_actions(read_expected(os.path.join(REPO_ROOT, "expected_microburst.csv")))
    rd = count_actions(read_expected(os.path.join(REPO_ROOT, "expected_random.csv")))

    fig, (ax_lin, ax_log) = plt.subplots(1, 2, figsize=(11, 5),
                                          gridspec_kw={"width_ratios": [1.0, 1.2]})

    # --- Left panel: stacked-percentage view (always reads cleanly even
    # though PASS dominates).
    labels = ["microburst\n(1000 pkts)", "random\n(10,000 pkts)"]
    bottoms = np.zeros(2)
    totals = np.array([sum(mb.values()), sum(rd.values())])

    for a in ACTIONS:
        vals = np.array([mb[a], rd[a]], dtype=float)
        pct  = 100.0 * vals / totals
        ax_lin.bar(labels, pct, bottom=bottoms, color=ACTION_COLORS[a],
                   edgecolor="white", linewidth=0.8, label=a)
        for i, p in enumerate(pct):
            if p >= 0.6:
                ax_lin.text(i, bottoms[i] + p / 2, f"{p:.1f}%",
                            ha="center", va="center",
                            color="white", fontsize=9, fontweight="bold")
        bottoms += pct

    ax_lin.set_ylabel("share of packets (%)")
    ax_lin.set_ylim(0, 108)
    ax_lin.set_title("Action distribution (100% stacked)")
    ax_lin.grid(axis="x")
    ax_lin.legend(loc="lower right", fontsize=8, frameon=True,
                  facecolor="white", edgecolor="#bbb", framealpha=0.9)

    # --- Right panel: log-scale absolute count comparison (so the tiny
    # non-PASS counts are visible alongside the dominant PASS).
    x = np.arange(len(ACTIONS))
    width = 0.38
    mb_vals = np.array([mb[a] for a in ACTIONS]) + 0.1   # +0.1 keeps 0 off log
    rd_vals = np.array([rd[a] for a in ACTIONS]) + 0.1
    bars_mb = ax_log.bar(x - width/2, mb_vals, width,
                         color=[ACTION_COLORS[a] for a in ACTIONS],
                         edgecolor="white", linewidth=0.8,
                         label="microburst", hatch="")
    bars_rd = ax_log.bar(x + width/2, rd_vals, width,
                         color=[ACTION_COLORS[a] for a in ACTIONS],
                         edgecolor="white", linewidth=0.8,
                         label="random", alpha=0.55)

    for bars, vals in ((bars_mb, [mb[a] for a in ACTIONS]),
                       (bars_rd, [rd[a] for a in ACTIONS])):
        for bar, v in zip(bars, vals):
            ax_log.text(bar.get_x() + bar.get_width() / 2,
                        max(bar.get_height(), 0.5) * 1.05,
                        f"{v}",
                        ha="center", va="bottom", fontsize=8)

    ax_log.set_yscale("log")
    ax_log.set_xticks(x)
    ax_log.set_xticklabels(ACTIONS, rotation=20, ha="right")
    ax_log.set_ylabel("packet count (log)")
    ax_log.set_title("Absolute counts, log scale")
    ax_log.set_ylim(0.5, max(max(mb_vals), max(rd_vals)) * 3)
    ax_log.legend(loc="upper right", fontsize=8, frameon=False)

    fig.suptitle("Per-packet action distribution by test", fontsize=13, fontweight="bold")
    fig.text(0.5, -0.03,
             "Both traces remain entirely within PASS / ECN_MARK at default thresholds "
             f"(TH_MARK={TH_MARK}). RATE_LIMIT_HINT and DROP are 0 by construction of "
             "the Phase 1 traces; the engine is verified against all four codes via the "
             "score-vector unit test.",
             ha="center", fontsize=8, style="italic", color="#444")

    out = os.path.join(IMG_DIR, "post_action_distribution.png")
    plt.savefig(out)
    plt.close(fig)
    print(f"wrote {out}")


# ---------------------------------------------------------------------------
# Chart 2 — burst-flow score timeline
# ---------------------------------------------------------------------------
def chart_score_timeline() -> None:
    rows = read_expected(os.path.join(REPO_ROOT, "expected_microburst.csv"))

    # Identify burst flow bucket by the bucket-id at packet 500
    # (deterministic: pkt 500 is the first burst-window packet, always on
    # the burst flow).
    burst_bucket = next(r["hit_bucket"] for r in rows if r["pkt_id"] == 500)
    burst_way    = next(r["hit_way"]    for r in rows if r["pkt_id"] == 500)
    burst_rows = [r for r in rows
                  if r["hit_bucket"] == burst_bucket and r["hit_way"] == burst_way]

    x = np.array([r["pkt_id"] for r in burst_rows])
    y = np.array([r["score"]  for r in burst_rows])
    actions = [r["action"] for r in burst_rows]
    colors  = [ACTION_COLORS.get(a, "#888") for a in actions]

    fig, ax = plt.subplots(figsize=(11, 5))

    # Shaded burst window.
    ax.axvspan(500, 549, color="#fbe5d6", alpha=0.55,
               label="burst window (pkt 500..549)", zorder=0)

    # Connecting line through all burst-flow packets in pkt_id order.
    ax.plot(x, y, color="#3a4660", lw=1.0, alpha=0.6, zorder=1)
    ax.scatter(x, y, c=colors, s=22, zorder=2, edgecolors="white", linewidths=0.5)

    # Threshold reference lines.
    for th, name, color in [
        (TH_MARK,       f"TH_MARK = {TH_MARK}",             "#f4a261"),
        (TH_RATE_LIMIT, f"TH_RATE_LIMIT = {TH_RATE_LIMIT}", "#e07a5f"),
        (TH_DROP,       f"TH_DROP = {TH_DROP}",             "#b23a48"),
    ]:
        ax.axhline(th, color=color, ls="--", lw=1.0, alpha=0.85)
        ax.text(0.995, th + 3, name, color=color, fontsize=8,
                ha="right", va="bottom", transform=ax.get_yaxis_transform())

    # Action legend (small).
    handles = []
    for a in ["PASS", "ECN_MARK"]:
        if a in actions:
            handles.append(plt.Line2D([], [], color=ACTION_COLORS[a],
                                       marker="o", linestyle="",
                                       markersize=6, label=a))
    handles.append(plt.Rectangle((0, 0), 1, 1, fc="#fbe5d6", alpha=0.55,
                                  label="burst window"))
    ax.legend(handles=handles, loc="upper left", fontsize=9, frameon=False)

    ax.set_xlabel("packet_id (only burst-flow packets shown)")
    ax.set_ylabel("congestion score (8 bit)")
    ax.set_ylim(-5, 260)
    ax.set_xlim(0, max(x) + 5)
    ax.set_title("Burst-flow score timeline (microburst trace)")

    fig.text(0.5, -0.03,
             f"Burst flow occupies bucket {burst_bucket}, way {burst_way}. "
             "Score climbs from ~0 to ~98 during the burst window, "
             f"crossing TH_MARK at packet ~518 and emitting ECN_MARK actions "
             "until the EWMA decays after the burst ends.",
             ha="center", fontsize=8, style="italic", color="#444")

    out = os.path.join(IMG_DIR, "post_score_timeline.png")
    plt.savefig(out)
    plt.close(fig)
    print(f"wrote {out}")


# ---------------------------------------------------------------------------
# Chart 3 — inter-arrival histogram pre-burst vs during burst
# ---------------------------------------------------------------------------
def chart_inter_arrival_hist() -> None:
    rows = read_trace(os.path.join(REPO_ROOT, "trace_microburst.csv"))
    rows.sort(key=lambda r: r["pkt_id"])

    deltas_ns = []
    for i in range(1, len(rows)):
        deltas_ns.append((rows[i]["pkt_id"], rows[i]["ts_ns"] - rows[i-1]["ts_ns"]))

    pre   = [d for pid, d in deltas_ns if pid <= 499]
    burst = [d for pid, d in deltas_ns if 500 <= pid <= 549]

    fig, (ax_pre, ax_burst) = plt.subplots(1, 2, figsize=(11, 5), sharey=False)

    # Use a shared log-x scale so both peaks (60 ns and 8000 ns) sit on
    # the same comparable axis. Linear would either squash the burst
    # panel or stretch the pre-burst one into uselessness.
    log_bins = np.logspace(np.log10(30), np.log10(20000), 50)

    pre_mean   = np.mean(pre)
    pre_median = np.median(pre)
    ax_pre.hist(pre, bins=log_bins, color=ACTION_COLORS["PASS"],
                edgecolor="white", linewidth=0.6)
    ax_pre.set_xscale("log")
    ax_pre.set_xlim(30, 20000)
    ax_pre.set_title("Pre-burst inter-arrival (packets 1..499)")
    ax_pre.set_xlabel("inter-arrival (ns, log scale)")
    ax_pre.set_ylabel("count")
    ax_pre.axvline(pre_median, color="#b23a48", ls=":", lw=1.2,
                   label=f"median = {pre_median:.0f} ns")
    ax_pre.axvline(60, color="#888", ls="-", lw=0.8, alpha=0.5,
                   label="burst-window value (60 ns) for reference")
    ax_pre.legend(loc="upper left", fontsize=8, frameon=False)

    bm   = np.mean(burst)
    bmed = np.median(burst)
    ax_burst.hist(burst, bins=log_bins, color=ACTION_COLORS["ECN_MARK"],
                  edgecolor="white", linewidth=0.6)
    ax_burst.set_xscale("log")
    ax_burst.set_xlim(30, 20000)
    ax_burst.set_title("Burst inter-arrival (packets 500..549)")
    ax_burst.set_xlabel("inter-arrival (ns, log scale)")
    ax_burst.set_ylabel("count")
    ax_burst.axvline(bmed, color="#b23a48", ls=":", lw=1.2,
                     label=f"median = {bmed:.0f} ns")
    ax_burst.axvline(8000, color="#888", ls="-", lw=0.8, alpha=0.5,
                     label="pre-burst value (8000 ns) for reference")
    ax_burst.legend(loc="upper right", fontsize=8, frameon=False)

    fig.suptitle("Inter-arrival distribution: pre-burst vs during burst",
                 fontsize=13, fontweight="bold")
    ratio = pre_median / max(bmed, 1e-9)
    fig.text(0.5, -0.03,
             f"Median compression ratio: {ratio:.1f}x. Pre-burst steady cadence "
             "(~8 us) collapses to a tight 60 ns spacing during the burst window. "
             f"This compression is what trips the IA_COMPRESS_TH={32} cycle "
             "threshold (= 80 ns at 400 MHz) in the microburst detector.",
             ha="center", fontsize=8, style="italic", color="#444")

    out = os.path.join(IMG_DIR, "post_inter_arrival_hist.png")
    plt.savefig(out)
    plt.close(fig)
    print(f"wrote {out}")


# ---------------------------------------------------------------------------
# Chart 4 — EWMA fast / slow overlay with burst_flag panel
# ---------------------------------------------------------------------------
def chart_ewma_overlay() -> None:
    """
    Re-run the golden model on trace_microburst.csv. First pass finds
    the burst flow's bucket / way (deterministic: identified by the
    first burst-window packet). Second pass captures the burst flow's
    EWMA state from packet 0 onwards.
    """
    trace_path = os.path.join(REPO_ROOT, "trace_microburst.csv")

    # --- Pass 1: identify the burst flow bucket / way.
    table = gm.FlowTable()
    burst_bucket = None
    burst_way    = None
    with open(trace_path) as f:
        for row in csv.DictReader(f):
            result = gm.process_packet(table, row)
            if int(row["pkt_id"]) == 500:
                burst_bucket = result["hit_bucket"]
                burst_way    = result["hit_way"]
                break

    if burst_bucket is None:
        raise RuntimeError("could not identify burst flow bucket")

    # --- Pass 2: re-run from scratch, capture burst-flow state every
    # packet (the entry is updated on packets that belong to the burst
    # flow; on other packets the burst flow's stored state is unchanged
    # but EWMA is sampled as-is so the line plots remain monotonic
    # between hits).
    table = gm.FlowTable()
    pkt_ids    = []
    ewma_fast  = []
    ewma_slow  = []
    burst_flag = []

    with open(trace_path) as f:
        for row in csv.DictReader(f):
            gm.process_packet(table, row)
            entry = table.buckets[burst_bucket][burst_way]
            bf = 1 if (entry.ewma_rate_fast > gm.BURST_RATIO_TH * entry.ewma_rate_slow
                       and entry.ewma_rate_slow > 0) else 0
            pkt_ids.append(int(row["pkt_id"]))
            ewma_fast.append(entry.ewma_rate_fast)
            ewma_slow.append(entry.ewma_rate_slow)
            burst_flag.append(bf)

    fig, (ax_ewma, ax_flag) = plt.subplots(2, 1, figsize=(11, 6.5),
                                            sharex=True,
                                            gridspec_kw={"height_ratios": [3, 1]})

    pkt_arr  = np.array(pkt_ids)
    fast_arr = np.array(ewma_fast)
    slow_arr = np.array(ewma_slow)
    flag_arr = np.array(burst_flag)

    # Shaded burst window across both panels.
    for a in (ax_ewma, ax_flag):
        a.axvspan(500, 549, color="#fbe5d6", alpha=0.55, zorder=0)

    ax_ewma.plot(pkt_arr, fast_arr, color="#5b8def", lw=1.6,
                 label="ewma_rate_fast  (alpha = 1/16)", zorder=2)
    ax_ewma.plot(pkt_arr, slow_arr, color="#e07a5f", lw=1.6,
                 label="ewma_rate_slow  (alpha = 1/256)", zorder=2)
    ax_ewma.set_ylabel("EWMA rate (Q12.12, bytes/cycle units)")
    ax_ewma.set_title("Burst-flow EWMA overlay (microburst trace)")
    ax_ewma.legend(loc="upper left", fontsize=9, frameon=False)

    # Annotate the rate ratio in the burst region.
    burst_idx = [i for i, p in enumerate(pkt_arr) if 500 <= p <= 549]
    if burst_idx:
        peak_ratio = max(
            (fast_arr[i] / max(slow_arr[i], 1)) for i in burst_idx
        )
        ax_ewma.annotate(
            f"peak fast/slow ratio in burst: {peak_ratio:.1f}x  (threshold = {gm.BURST_RATIO_TH}x)",
            xy=(525, max(fast_arr) * 0.9),
            xytext=(640, max(fast_arr) * 0.95),
            arrowprops=dict(arrowstyle="->", color="#444", lw=0.8),
            fontsize=9, color="#333",
        )

    ax_flag.fill_between(pkt_arr, 0, flag_arr, step="post",
                         color="#b23a48", alpha=0.75, label="burst_flag = 1")
    ax_flag.set_ylim(-0.1, 1.2)
    ax_flag.set_yticks([0, 1])
    ax_flag.set_xlabel("packet_id (all microburst packets)")
    ax_flag.set_ylabel("burst_flag")
    ax_flag.legend(loc="upper left", fontsize=9, frameon=False)

    fig.text(0.5, -0.02,
             f"Burst flow lives in bucket {burst_bucket}, way {burst_way}. "
             "ewma_rate_fast spikes within ~5 burst packets while ewma_rate_slow lags; "
             "their ratio crossing the 4x burst threshold is what drives the "
             "burst_flag pulse in the lower panel.",
             ha="center", fontsize=8, style="italic", color="#444")

    out = os.path.join(IMG_DIR, "post_ewma_overlay.png")
    plt.savefig(out)
    plt.close(fig)
    print(f"wrote {out}")


# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------
def main() -> int:
    p = argparse.ArgumentParser()
    p.add_argument("--only", choices=["actions", "score", "ia", "ewma"], default=None,
                   help="render a single chart instead of all four")
    args = p.parse_args()

    todo = {
        "actions": chart_action_distribution,
        "score":   chart_score_timeline,
        "ia":      chart_inter_arrival_hist,
        "ewma":    chart_ewma_overlay,
    }
    if args.only:
        todo[args.only]()
    else:
        for name in ["actions", "score", "ia", "ewma"]:
            todo[name]()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
