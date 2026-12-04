#!/usr/bin/env python3
"""Zero-game 5-coordinate SPSA pre-screen curvature sweep (gating.md Section 3).

Before proposing any SPSA run, sweep up to 5 representative coordinates across
[0.5x, 0.75x, 1.0x, 1.5x, 2.0x] of their default values (clamped to UCI bounds)
using deterministic zero-game probes (bench depth N: node count and EBF) against
a measured noise floor. If all swept coordinates are flat or monotone, skip SPSA.

Usage:
    python tools/spsa_curvature_sweep.py \\
        --exe tools/test_engines/manta-tune.exe \\
        --config tools/spsa_configs/config_<group>.json \\
        --coords ParamA ParamB ParamC ParamD ParamE \\
        --depth 10 --out local/tools/results/curvature.json
"""

from __future__ import annotations

import argparse
import json
import math
import pathlib
import statistics
import sys
from typing import Any

TOOLS_DIR = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS_DIR))
import harness_common as hc  # noqa: E402

DEFAULT_MULTIPLIERS = (0.5, 0.75, 1.0, 1.5, 2.0)


def sweep_values(default: int, minimum: int, maximum: int, multipliers: tuple[float, ...] = DEFAULT_MULTIPLIERS) -> list[tuple[float, int]]:
    """Compute clamped integer sweep values for each multiplier."""
    points: list[tuple[float, int]] = []
    for mult in multipliers:
        if default == 0:
            span = max(1, (maximum - minimum) // 4)
            raw = int(round((mult - 1.0) * span))
        else:
            raw = int(round(default * mult))
        clamped = max(minimum, min(maximum, raw))
        points.append((mult, clamped))
    return points


def classify_curve(
    values: list[float],
    noise_floor: float,
    *,
    min_rel_effect: float = 0.005,
) -> dict[str, Any]:
    """Classify a 5-point response curve as `flat`, `monotone`, or `curved`.

    `values` is ordered from lowest multiplier (0.5x) to highest (2.0x) and
    measures a deterministic scalar cost/metric (e.g. bench nodes; lower is better).
    """
    if len(values) < 3:
        raise ValueError("Need at least 3 sweep points to classify curvature.")
    baseline = values[len(values) // 2]
    scale = max(abs(baseline), 1.0)
    threshold = max(2.0 * noise_floor, min_rel_effect * scale)
    span = max(values) - min(values)
    if span <= threshold:
        return {
            "classification": "flat",
            "span": span,
            "rel_span": span / scale,
            "threshold": threshold,
            "interior_extremum": False,
        }

    # Check if sequence is non-decreasing or non-increasing within noise tolerance.
    diffs = [values[i + 1] - values[i] for i in range(len(values) - 1)]
    non_dec = all(d >= -threshold * 0.25 for d in diffs)
    non_inc = all(d <= threshold * 0.25 for d in diffs)
    min_idx = min(range(len(values)), key=lambda i: values[i])
    max_idx = max(range(len(values)), key=lambda i: values[i])
    interior_min = 0 < min_idx < len(values) - 1 and (min(values[0], values[-1]) - values[min_idx]) > threshold * 0.5
    interior_max = 0 < max_idx < len(values) - 1 and (values[max_idx] - max(values[0], values[-1])) > threshold * 0.5

    if (interior_min or interior_max) and not (non_dec or non_inc):
        cls = "curved"
    else:
        cls = "monotone"
    return {
        "classification": cls,
        "span": span,
        "rel_span": span / scale,
        "threshold": threshold,
        "interior_extremum": bool(interior_min or interior_max),
        "best_index": min_idx,
    }


def summarize_sweep(results: list[dict[str, Any]]) -> dict[str, Any]:
    counts = {"curved": 0, "monotone": 0, "flat": 0}
    for row in results:
        counts[row["classification"]] = counts.get(row["classification"], 0) + 1
    recommend_spsa = counts["curved"] > 0
    verdict = "CURVATURE_DETECTED" if recommend_spsa else "SKIP_SPSA_FLAT_OR_MONOTONE"
    return {
        "verdict": verdict,
        "recommend_spsa": recommend_spsa,
        "counts": counts,
        "coordinates": results,
    }


def run_sweep(
    exe: pathlib.Path,
    surface: dict[str, dict[str, Any]],
    coords: list[str],
    *,
    depth: int = 10,
    baseline_repeats: int = 3,
    fixed: dict[str, Any] | None = None,
    multipliers: tuple[float, ...] = DEFAULT_MULTIPLIERS,
) -> dict[str, Any]:
    fixed_opts = [(k, str(v)) for k, v in (fixed or {}).items()]
    advertised = hc.get_engine_uci_options(exe)
    hc.assert_advertised_options(advertised, [f"{c}={surface[c]['value']}" for c in coords], exe.name)

    # Measure deterministic noise floor (nodes are exact, NPS/time carries host noise;
    # for nodes, baseline repeats verify exact determinism and establish floor = 0).
    base_nodes: list[float] = []
    base_ebfs: list[float] = []
    for _ in range(max(1, baseline_repeats)):
        res = hc.run_manta_bench(exe, depth=depth, repeats=1, options=fixed_opts)
        base_nodes.append(float(res["nodes"]))
        if res["ebf"] is not None:
            base_ebfs.append(float(res["ebf"]))
    node_noise = statistics.pstdev(base_nodes) if len(base_nodes) > 1 else 0.0

    coord_reports: list[dict[str, Any]] = []
    for name in coords:
        spec = surface[name]
        default = int(spec["value"])
        lo = int(spec["min_value"])
        hi = int(spec["max_value"])
        pts = sweep_values(default, lo, hi, multipliers)
        measured: list[dict[str, Any]] = []
        cache: dict[int, dict[str, Any]] = {}
        for mult, val in pts:
            if val not in cache:
                opts = [*fixed_opts, (name, str(val))]
                cache[val] = hc.run_manta_bench(exe, depth=depth, repeats=1, options=opts)
            r = cache[val]
            measured.append(
                {
                    "multiplier": mult,
                    "value": val,
                    "nodes": r["nodes"],
                    "ebf": r["ebf"],
                    "time_ms": r["time_ms"],
                }
            )
        cls = classify_curve([float(m["nodes"]) for m in measured], noise_floor=node_noise)
        coord_reports.append(
            {
                "name": name,
                "default": default,
                "min": lo,
                "max": hi,
                "points": measured,
                **cls,
            }
        )

    summary = summarize_sweep(coord_reports)
    summary["exe"] = str(exe.resolve())
    summary["exe_sha256"] = hc.file_sha256(exe)
    summary["depth"] = depth
    summary["baseline_nodes"] = base_nodes
    summary["node_noise_floor"] = node_noise
    return summary


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--exe", required=True, type=pathlib.Path)
    ap.add_argument("--config", required=True, type=pathlib.Path)
    ap.add_argument("--fixed", type=pathlib.Path, default=None)
    ap.add_argument("--coords", nargs="+", default=None, help="up to 5 coordinates (defaults to first 5 in config)")
    ap.add_argument("--depth", type=int, default=10)
    ap.add_argument("--baseline-repeats", type=int, default=2)
    ap.add_argument("--out", type=pathlib.Path, default=None)
    args = ap.parse_args(argv)

    surface = json.loads(args.config.read_text(encoding="utf-8"))
    fixed = json.loads(args.fixed.read_text(encoding="utf-8")) if args.fixed and args.fixed.is_file() else None
    coords = args.coords or list(surface.keys())[:5]
    missing = [c for c in coords if c not in surface]
    if missing:
        raise SystemExit(f"Coordinates not found in {args.config}: {', '.join(missing)}")

    summary = run_sweep(
        args.exe,
        surface,
        coords,
        depth=args.depth,
        baseline_repeats=args.baseline_repeats,
        fixed=fixed,
    )
    print(f"Curvature sweep ({len(coords)} coords, depth {args.depth}): {summary['verdict']}")
    for row in summary["coordinates"]:
        pts = ", ".join(f"{p['multiplier']:g}x({p['value']})={p['nodes']}" for p in row["points"])
        print(f"  {row['name']:28} {row['classification']:9} rel_span={row['rel_span']:.2%}  [{pts}]")
    if args.out is not None:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
        print(f"Wrote {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
