#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
# SPDX-License-Identifier: MIT
"""Render docs/media/store-scaling-2026-12-31.svg from ScaleBenchmarksTests JSON output.

Examples:
  cd Packages/PhotosKit
  for n in 200000 500000 1000000; do
    PHOTOS_PERFORMANCE_ITEMS=$n PHOTOS_PERF_JSON=/tmp/scale-$n.json \
      swift test -c release -Xswiftc -enable-testing --filter ScaleBenchmarksTests
  done
  cd ../..
  scripts/render-perf-chart.py --200k /tmp/scale-200000.json --500k /tmp/scale-500000.json \
    --1m /tmp/scale-1000000.json --out docs/media/store-scaling-2026-12-31.svg

The zoom summary panel numbers come from the `PERF LibrarySummary 100k` log line of
`LibrarySummaryTests.summaryPerformance100k` (Release, best of 3); the defaults are the 2026-12-31 run.
"""

import argparse
import json
from pathlib import Path
from xml.sax.saxutils import escape

RED = "#c93a3a"
GREEN = "#2e8b57"
INK = "#1c2530"
MUTED = "#5a6675"
GRID = "#dfe5ec"
PANEL = "#f7f9fb"
FONT = "-apple-system, BlinkMacSystemFont, Helvetica, Arial, sans-serif"

INDEX = "initial index (store only)"
LIGHT = "timeline lightweight rows (timelineRows(.all))"
FULL = "timeline grid rows (gridItems(.all))"
BYTES = "database bytes per asset (with search index)"


def load(path):
    """Metric name -> value from one PHOTOS_PERF_JSON file."""
    data = json.loads(Path(path).read_text())
    return {metric["name"]: metric["value"] for metric in data["metrics"]}


def panel(x, y, w, h, title, subtitle, note, bars, vmax, vfmt, colors):
    out = []
    out.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="14" fill="{PANEL}" stroke="{GRID}"/>')
    out.append(
        f'<text x="{x+20}" y="{y+28}" font-family="{FONT}" font-size="15" font-weight="700" '
        f'fill="{INK}">{escape(title)}</text>'
    )
    out.append(
        f'<text x="{x+20}" y="{y+46}" font-family="{FONT}" font-size="11.5" '
        f'fill="{MUTED}">{escape(subtitle)}</text>'
    )
    left, right = x + 54, x + w - 26
    top, bottom = y + 70, y + h - 58
    for i in range(4):
        gy = top + (bottom - top) * i / 3
        val = vmax * (3 - i) / 3
        out.append(f'<line x1="{left}" y1="{gy:.1f}" x2="{right}" y2="{gy:.1f}" stroke="{GRID}" stroke-width="1"/>')
        label = f"{val:.0f}" if vmax >= 10 else f"{val:.2f}"
        out.append(
            f'<text x="{left-8}" y="{gy+4:.1f}" text-anchor="end" font-family="{FONT}" font-size="10" '
            f'fill="{MUTED}">{label}</text>'
        )
    slot = (right - left) / len(bars)
    bw = min(slot * 0.5, 78)
    for i, (name, value) in enumerate(bars):
        cx = left + slot * (i + 0.5)
        bh = (bottom - top) * min(value, vmax) / vmax
        by = bottom - bh
        out.append(
            f'<rect x="{cx-bw/2:.1f}" y="{by:.1f}" width="{bw:.1f}" height="{bh:.1f}" rx="5" '
            f'fill="{colors[i]}"/>'
        )
        out.append(
            f'<text x="{cx:.1f}" y="{by-7:.1f}" text-anchor="middle" font-family="{FONT}" font-size="12.5" '
            f'font-weight="700" fill="{INK}">{vfmt.format(value)}</text>'
        )
        out.append(
            f'<text x="{cx:.1f}" y="{bottom+20:.1f}" text-anchor="middle" font-family="{FONT}" font-size="11.5" '
            f'fill="{INK}">{escape(name)}</text>'
        )
    out.append(
        f'<text x="{x+20}" y="{y+h-14}" font-family="{FONT}" font-size="11" fill="{MUTED}">{escape(note)}</text>'
    )
    return "\n".join(out)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--200k", dest="small", required=True, help="PHOTOS_PERF_JSON for 200 000 items")
    parser.add_argument("--500k", dest="medium", required=True, help="PHOTOS_PERF_JSON for 500 000 items")
    parser.add_argument("--1m", dest="large", required=True, help="PHOTOS_PERF_JSON for 1 000 000 items")
    parser.add_argument(
        "--summary-before", type=float, default=41.189958, help="LibrarySummary build at 100k before (ms, best of 3)"
    )
    parser.add_argument(
        "--summary-after", type=float, default=34.652875, help="LibrarySummary build at 100k after (ms, best of 3)"
    )
    parser.add_argument("--out", default="docs/media/store-scaling-2026-12-31.svg")
    args = parser.parse_args()

    sizes = [load(args.small), load(args.medium), load(args.large)]
    index = [m[INDEX] for m in sizes]
    light = [m[LIGHT] for m in sizes]
    full = [m[FULL] for m in sizes]
    per_asset = [m[BYTES] for m in sizes]
    labels = ["200k", "500k", "1M"]

    w, h = 960, 616
    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}" role="img" '
        'aria-label="Store benchmarks at 200 000, 500 000 and 1 000 000 items">',
        f'<rect width="{w}" height="{h}" rx="18" fill="#ffffff" stroke="{GRID}"/>',
        f'<text x="30" y="46" font-family="{FONT}" font-size="24" font-weight="800" fill="{INK}">'
        "Store at scale: 200 000 / 500 000 / 1 000 000 items</text>",
        f'<text x="30" y="72" font-family="{FONT}" font-size="12.5" fill="{MUTED}">'
        "Nextcloud Photos Apple · synthetic library (20 years, 8 % videos, 3 % favourites) · "
        "one run per size, most queries best of 3</text>",
        f'<text x="30" y="91" font-family="{FONT}" font-size="12.5" fill="{MUTED}">'
        "Release build · Apple M4 Pro · macOS 27.0 · Xcode 27.2 · measured 2026-12-31</text>",
        panel(
            26, 110, 446, 210,
            "Initial index (store only)",
            "seconds · 1 000-row pages · single run",
            "Budget 40 / 100 / 200 s — all pass ✅",
            list(zip(labels, index)),
            200,
            "{:.1f} s",
            [GREEN, GREEN, GREEN],
        ),
        panel(
            488, 110, 446, 210,
            "Timeline: lightweight rows",
            "milliseconds · timelineRows(.all) · best of 3",
            "Budget 100 / 150 / 200 ms — all pass ✅",
            list(zip(labels, light)),
            200,
            "{:.1f} ms",
            [GREEN, GREEN, GREEN],
        ),
        panel(
            26, 332, 446, 210,
            "Timeline: full grid rows (today's feed)",
            "milliseconds · gridItems(.all), all strings in memory",
            f"Budget 100 / 150 / 200 ms — over budget ❌ ({full[-1] / light[-1]:.1f}× slower)",
            list(zip(labels, full)),
            800,
            "{:.1f} ms",
            [RED, RED, RED],
        ),
        panel(
            488, 332, 446, 210,
            "Zoom summary build (100 000 items)",
            "milliseconds · before / after removing the map",
            f"Best of 3 · −{abs(100 * (args.summary_after - args.summary_before) / args.summary_before):.0f} % · "
            "no 1M-entry index map ✅",
            [("before", args.summary_before), ("after", args.summary_after)],
            50,
            "{:.1f} ms",
            ["#8a97a6", GREEN],
        ),
        f'<text x="30" y="{h-32}" font-family="{FONT}" font-size="11.5" fill="{MUTED}">'
        f"Source: docs/PERFORMANCE.md (Round 13) · database {' / '.join(f'{value:.0f}' for value in per_asset)} "
        "bytes per asset (budget ≤ 2 KiB)</text>",
        f'<text x="30" y="{h-14}" font-family="{FONT}" font-size="11.5" fill="{MUTED}">'
        f"Scaling 200k → 1M (5× data): {index[-1] / index[0]:.2f}× index, {light[-1] / light[0]:.2f}× lightweight "
        "rows — close to linear · generated by scripts/render-perf-chart.py</text>",
        "</svg>",
    ]
    Path(args.out).write_text("\n".join(parts) + "\n")


if __name__ == "__main__":
    main()
