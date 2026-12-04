#!/usr/bin/env python3
"""Cross-engine bench meter and Manta search-rate probe summarizer (A.4.4).

Two diagnostic modes (never strength gates):
  1. `bench`: run `bench <depth>` across one or more engines (`NAME=PATH`, e.g.
     Manta, Stockfish, Rarog, Basilisk) and tabulate nodes, EBF (when reported),
     wall time, NPS, and relative NPS vs the first engine.
  2. `rates`: parse Manta's `search_observe` output (or run a built
     `search_observe` executable) and aggregate deterministic search-rate
     counters with explicit denominators (measurement.md Section 1).

Usage:
    python tools/diag/bench_meters.py bench --depth 13 \\
        --engine Manta=zig-out/bin/manta.exe --engine Rarog=d:/code/rarog/target/release/rarog.exe
    python tools/diag/bench_meters.py rates --observe-bin zig-out/bin/search_observe.exe
"""

from __future__ import annotations

import argparse
import collections
import json
import pathlib
import re
import subprocess
import sys
from typing import Any

DIAG_DIR = pathlib.Path(__file__).resolve().parent
TOOLS_DIR = DIAG_DIR.parent
sys.path.insert(0, str(TOOLS_DIR))
import harness_common as hc  # noqa: E402

NODES_RE = re.compile(r"(?:Nodes searched\s*:\s*|total\s+nodes\s*[:=]\s*)(\d+)", re.I)
NPS_RE = re.compile(r"(?:Nodes/second\s*:\s*|nps\s*[:=]\s*)(\d+)", re.I)
TIME_RE = re.compile(r"(?:Total time \(ms\)\s*:\s*|time\s*\(ms\)\s*[:=]\s*)(\d+)", re.I)
EBF_RE = re.compile(r"Geomean EBF\s*:\s*([0-9.]+)", re.I)
KV_RE = re.compile(r"([a-zA-Z0-9_]+)=([0-9]+(?:/[0-9]+)*)")


def run_generic_bench(binary: pathlib.Path, depth: int = 13, timeout_seconds: float = 600.0) -> dict[str, Any]:
    """Run UCI `bench <depth>` keeping stdin open until Nodes/second (works for Manta, SF, Rarog, Basilisk)."""
    full = binary.resolve()
    proc = subprocess.Popen(
        [str(full)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
        cwd=str(full.parent),
        bufsize=1,
    )
    assert proc.stdin is not None and proc.stdout is not None
    lines: list[str] = []
    nodes = nps = time_ms = None
    ebf = None
    try:
        proc.stdin.write(f"bench {depth}\n")
        proc.stdin.flush()
        for raw in proc.stdout:
            line = raw.rstrip("\r\n")
            lines.append(line)
            if (m := NODES_RE.search(line)):
                nodes = int(m.group(1))
            if (m := TIME_RE.search(line)):
                time_ms = int(m.group(1))
            if (m := EBF_RE.search(line)):
                ebf = float(m.group(1))
            if (m := NPS_RE.search(line)):
                nps = int(m.group(1))
                proc.stdin.write("quit\n")
                proc.stdin.flush()
                break
        proc.wait(timeout=30)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()

    if nodes is None or nps is None:
        raise hc.HarnessError(f"Could not parse bench summary from {binary}:\n" + "\n".join(lines[-10:]))
    return {
        "binary": str(full),
        "sha256": hc.file_sha256(full),
        "depth": depth,
        "nodes": nodes,
        "time_ms": time_ms,
        "nps": nps,
        "ebf": ebf,
    }


def parse_search_observe_rates(text: str) -> dict[str, Any]:
    """Aggregate numeric counters and explicit-denominator rates from `search_observe` output."""
    totals: collections.Counter[str] = collections.Counter()
    cases = 0
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.startswith("case="):
            cases += 1
        for key, val in KV_RE.findall(stripped):
            if "/" in val:
                parts = val.split("/")
                if len(parts) == 2 and parts[0].isdigit() and parts[1].isdigit():
                    totals[f"{key}_num"] += int(parts[0])
                    totals[f"{key}_den"] += int(parts[1])
            elif val.isdigit():
                totals[key] += int(val)

    def safe_rate(num: int, den: int) -> float | None:
        return round(num / den, 4) if den > 0 else None

    main_nodes = totals.get("main", 0)
    q_nodes = totals.get("qsearch", 0)
    total_nodes = totals.get("nodes", main_nodes + q_nodes)
    rates: dict[str, Any] = {
        "qsearch_share": {"value": safe_rate(q_nodes, total_nodes), "num": q_nodes, "den": total_nodes},
    }
    for key in sorted(totals):
        if key.endswith("_num"):
            base = key[:-4]
            den_key = f"{base}_den"
            if den_key in totals:
                rates[base] = {
                    "value": safe_rate(totals[key], totals[den_key]),
                    "num": totals[key],
                    "den": totals[den_key],
                }
    return {"cases": cases, "totals": dict(sorted(totals.items())), "rates": rates}


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_bench = sub.add_parser("bench", help="compare bench across one or more engines")
    p_bench.add_argument("--depth", type=int, default=13)
    p_bench.add_argument("--engine", action="append", required=True, metavar="NAME=PATH")
    p_bench.add_argument("--json", type=pathlib.Path, default=None)

    p_rates = sub.add_parser("rates", help="summarize Manta search_observe rate probes")
    p_rates.add_argument("--observe-bin", type=pathlib.Path, default=None)
    p_rates.add_argument("--input", type=pathlib.Path, default=None)
    p_rates.add_argument("--json", type=pathlib.Path, default=None)

    args = ap.parse_args(argv)
    if args.cmd == "bench":
        rows = []
        for item in args.engine:
            name, sep, path_s = item.partition("=")
            if not sep:
                ap.error(f"--engine expects NAME=PATH, got {item!r}")
            res = run_generic_bench(pathlib.Path(path_s), depth=args.depth)
            res["name"] = name
            rows.append(res)
        ref_nps = rows[0]["nps"]
        print(f"Cross-engine bench {args.depth}:")
        print(f"  {'engine':<18} {'nodes':>12} {'ebf':>7} {'time_ms':>9} {'nps':>11} {'rel_nps':>8}")
        for r in rows:
            rel = r["nps"] / ref_nps if ref_nps else 0.0
            r["rel_nps"] = round(rel, 4)
            ebf_s = f"{r['ebf']:.3f}" if r["ebf"] is not None else "-"
            t_s = str(r["time_ms"]) if r["time_ms"] is not None else "-"
            print(f"  {r['name']:<18} {r['nodes']:>12,} {ebf_s:>7} {t_s:>9} {r['nps']:>11,} {rel:>7.3f}x")
        if args.json:
            args.json.parent.mkdir(parents=True, exist_ok=True)
            args.json.write_text(json.dumps({"depth": args.depth, "engines": rows}, indent=2) + "\n", encoding="utf-8")
        return 0

    if args.input:
        text = args.input.read_text(encoding="utf-8", errors="replace")
    elif args.observe_bin:
        proc = subprocess.run([str(args.observe_bin.resolve())], capture_output=True, text=True, check=False)
        text = proc.stdout + "\n" + proc.stderr
        if proc.returncode != 0:
            raise SystemExit(f"search_observe exited {proc.returncode}:\n{text[-500:]}")
    else:
        ap.error("rates requires --observe-bin or --input")
    summary = parse_search_observe_rates(text)
    print(f"Search rate probe summary ({summary['cases']} cases):")
    for k, info in summary["rates"].items():
        val_s = f"{info['value']:.4f}" if info["value"] is not None else "n/a"
        print(f"  {k:<28} {val_s:>8}  ({info['num']:,} / {info['den']:,})")
    if args.json:
        args.json.parent.mkdir(parents=True, exist_ok=True)
        args.json.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
