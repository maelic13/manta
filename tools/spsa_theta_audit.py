#!/usr/bin/env python3
"""Audit fitted SPSA constants (full-step movers, rails, reversals, z-scores) before baking theta.

    python tools/spsa_theta_audit.py <run dir> <config.json> --at <K> [--movement-config <config.json>]
                                     [--out audit.json] [--draws 2000]

Adapted from Rarog's `tools/spsa_theta_audit.py` using pure Python stdlib so it
runs identically without third-party packages.
"""

from __future__ import annotations

import argparse
import importlib.util
import json
import math
import pathlib
import random
import statistics
import sys

TOOLS = pathlib.Path(__file__).resolve().parent
DEFAULT_CLI = TOOLS / "bin" / ("colosseum-cli.exe" if sys.platform == "win32" else "colosseum-cli")


def _load_spsa_read():
    spec = importlib.util.spec_from_file_location("spsa_read", TOOLS / "spsa_read.py")
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules["spsa_read"] = module
    spec.loader.exec_module(module)
    return module


def load_checkpoint(
    run_dir: pathlib.Path,
    config: dict,
    at: int,
    cli: pathlib.Path | None = DEFAULT_CLI,
    history_json: pathlib.Path | None = None,
) -> dict:
    sr = _load_spsa_read()
    run = sr.load_run(run_dir, cli=cli, history_json=history_json)
    assert 0 < at <= run.completed, f"--at {at}: the run has {run.completed} completed iterations"
    names = run.names
    assert names == list(config), "the run's knobs are not the config's, in order"
    start = [float(x) for x in run.centres[0]]
    assert start == [float(config[n]["value"]) for n in names], "seeds differ from the config"
    c0 = [float(x) for x in run.c0]
    step = [float(config[n]["step"]) for n in names]
    for c, s in zip(c0, step):
        assert c >= s * (1 - 1e-3) and c <= 2 * s * (1 + 1e-6), "c0 is not one to two registered steps"
    path = [[float(x) for x in row] for row in run.centres[: at + 1]]
    steps = [[path[k + 1][i] - path[k][i] for i in range(len(names))] for k in range(at)]
    clamped = sum(1 for k in range(at) for i in range(run.n) if run.arm_clamped(k, i))
    return {
        "names": names,
        "path": path,
        "steps": steps,
        "c0": c0,
        "horizon": at,
        "tuned": [float(sr.round_half_away(x)) for x in path[-1]],
        "low": [float(x) for x in run.minimum],
        "high": [float(x) for x in run.maximum],
        "clamped_arms": int(clamped),
        "step": step,
    }


def load_result(result: dict, config: dict) -> dict:
    tuned = result["tuned_result"]
    iterations = result["driver"]["completed_iterations"]
    horizon = int(tuned["settings"]["iterations"])
    assert result["driver"]["status"] == "completed", "the run did not complete"
    assert len(iterations) == horizon == int(tuned["completed_iterations"]), "the journal is incomplete"
    assert [it["iteration"] for it in iterations] == list(range(horizon)), "the journal is out of order"
    params = tuned["parameters"]
    names = [p["name"] for p in params]
    knobs = result["schedule"]["knobs"]
    assert [k["name"] for k in knobs] == names
    assert names == list(config), "the run's knobs are not the config's, in order"
    start = [float(p["original"]) for p in params]
    assert start == [float(config[n]["value"]) for n in names], "seeds differ from the config"
    c0 = [float(k["c0"]) for k in knobs]
    for c, n in zip(c0, names):
        s = float(config[n]["step"])
        assert abs(c - s) <= 1e-3 * max(abs(s), 1.0), "c0 differs from registered steps"
    centres = [[float(x) for x in it["centers_after"]] for it in iterations]
    diffs = [float(it["score"]["difference"]) for it in iterations]
    path = [start, *centres]
    steps = [[path[k + 1][i] - path[k][i] for i in range(len(names))] for k in range(horizon)]
    sched = result["schedule"]["schedule"]
    alpha, gamma, stability = float(sched["alpha"]), float(sched["gamma"]), float(sched["stability_constant"])
    a0 = [float(kn["a0"]) for kn in knobs]
    off_count = 0
    total_entries = horizon * len(names)
    for k in range(horizon):
        kf = float(k + 1)
        abs_d = abs(diffs[k])
        for i in range(len(names)):
            exp = (a0[i] / (kf + stability) ** alpha) / (c0[i] / kf**gamma) * abs_d
            if abs(abs(steps[k][i]) - exp) > 1e-6 * max(1.0, exp):
                off_count += 1
    assert off_count / max(1, total_entries) < 0.002, f"{off_count} steps differ from the schedule"
    tuned_values = [float(p["tuned"]) for p in params]
    rounded = [math.copysign(math.floor(abs(x) + 0.5), x) if x != 0 else 0.0 for x in path[-1]]
    assert rounded == tuned_values, "last centres do not round to tuned values"
    return {
        "names": names,
        "path": path,
        "steps": steps,
        "c0": c0,
        "horizon": horizon,
        "tuned": tuned_values,
        "low": [float(p["min"]) for p in params],
        "high": [float(p["max"]) for p in params],
        "clamped_steps": int(off_count),
    }


def classify(run: dict, unit: list[float]) -> dict:
    names, path, tuned = run["names"], run["path"], run["tuned"]
    n = len(names)
    travel = [[(row[i] - path[0][i]) / unit[i] for i in range(n)] for row in path]
    net = travel[-1]
    movers = [names[i] for i in range(n) if abs(net[i]) >= 1.0]
    rails = []
    for i, name in enumerate(names):
        if tuned[i] <= run["low"][i] + unit[i] or tuned[i] >= run["high"][i] - unit[i]:
            end = "min" if (tuned[i] - run["low"][i]) <= (run["high"][i] - tuned[i]) else "max"
            edge = run["low"][i] if end == "min" else run["high"][i]
            rails.append(
                {
                    "name": name,
                    "end": end,
                    "tuned": float(tuned[i]),
                    "edge": float(edge),
                    "at_edge": bool(tuned[i] == edge),
                }
            )
    reversals = []
    for i, name in enumerate(names):
        col = [row[i] for row in travel]
        high, low = max(col), min(col)
        turned = (low <= -1.0 or high >= net[i] + 1.0) if net[i] >= 0 else (high >= 1.0 or low <= net[i] - 1.0)
        if turned:
            reversals.append({"name": name, "net": float(net[i]), "peak": float(high), "trough": float(low)})
    return {
        "steps_moved": {names[i]: float(net[i]) for i in range(n)},
        "full_step_movers": movers,
        "rails": rails,
        "reversals": reversals,
    }


def z_scores(steps: list[list[float]], draws: int) -> tuple[list[float], float, list[float]]:
    n = len(steps[0]) if steps else 0
    norms = [math.sqrt(sum(row[i] ** 2 for row in steps)) for i in range(n)]
    safe = [v if v > 0 else 1.0 for v in norms]
    z = [sum(row[i] for row in steps) / safe[i] for i in range(n)]
    stat = sum(v * v for v in z) / n if n else 0.0
    rng = random.Random(20261021)
    mags = [[abs(row[i]) for row in steps] for i in range(n)]
    null: list[float] = []
    for _ in range(draws):
        total = 0.0
        for i in range(n):
            signed_sum = sum(m if rng.getrandbits(1) else -m for m in mags[i])
            total += (signed_sum / safe[i]) ** 2
        null.append(total / n if n else 0.0)
    return z, stat, null


def _quantile(values: list[float], q: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    pos = q * (len(ordered) - 1)
    lo = int(math.floor(pos))
    hi = min(len(ordered) - 1, lo + 1)
    frac = pos - lo
    return ordered[lo] * (1.0 - frac) + ordered[hi] * frac


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("run_dir", type=pathlib.Path)
    ap.add_argument("config", type=pathlib.Path)
    ap.add_argument("--movement-config", type=pathlib.Path, default=None)
    ap.add_argument("--out", type=pathlib.Path, default=None)
    ap.add_argument("--draws", type=int, default=2000)
    ap.add_argument("--at", type=int, default=None)
    ap.add_argument("--cli", type=pathlib.Path, default=DEFAULT_CLI)
    ap.add_argument("--history-json", type=pathlib.Path, default=None)
    args = ap.parse_args(argv)
    config = json.loads(args.config.read_text(encoding="utf-8"))
    if args.at is not None:
        run = load_checkpoint(args.run_dir, config, args.at, cli=args.cli, history_json=args.history_json)
        unit = run["step"]
    else:
        result = json.loads((args.run_dir / "result.json").read_text(encoding="utf-8"))
        run = load_result(result, config)
        unit = run["c0"]
    names = run["names"]
    if args.movement_config is not None:
        movement = json.loads(args.movement_config.read_text(encoding="utf-8"))
        missing = [n for n in names if n not in movement]
        assert not missing, f"movement config lacks {missing}"
        unit = [float(movement[n]["step"]) for n in names]
    lists = classify(run, unit)
    z, stat, null = z_scores(run["steps"], args.draws)
    p95 = _quantile(null, 0.95)
    null_mean = statistics.fmean(null) if null else 0.0
    p_val = (sum(1 for v in null if v >= stat) + 1) / (args.draws + 1)
    report = {
        "run_dir": str(args.run_dir),
        "coordinates": len(names),
        "iterations": run["horizon"],
        "clamped": run.get("clamped_steps", run.get("clamped_arms")),
        **lists,
        "mean_z2": stat,
        "null_mean": null_mean,
        "null_p95": p95,
        "p": p_val,
        "abs_z_ge_2": [n for n, v in zip(names, z) if abs(v) >= 2.0],
        "z": {n: float(v) for n, v in zip(names, z)},
    }
    if args.out is not None:
        args.out.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    clamps = (
        f"{run['clamped_steps']} clamped steps"
        if "clamped_steps" in run
        else f"{run['clamped_arms']} clamped arms; theta at iteration {run['horizon']}"
    )
    print(f"{len(names)} coordinates x {run['horizon']} iterations ({clamps})")
    print(
        f"full-step movers ({len(lists['full_step_movers'])}): "
        + (", ".join(f"{n} {lists['steps_moved'][n]:+.2f}" for n in lists["full_step_movers"]) or "none")
    )
    print(
        f"rails ({len(lists['rails'])}): "
        + (
            ", ".join(
                f"{r['name']} {r['tuned']:g} {'at' if r['at_edge'] else 'near'} {r['end']} {r['edge']:g}"
                for r in lists["rails"]
            )
            or "none"
        )
    )
    print(
        f"reversals ({len(lists['reversals'])}): "
        + (
            ", ".join(
                f"{r['name']} net {r['net']:+.2f} (range {r['trough']:+.2f}..{r['peak']:+.2f})"
                for r in lists["reversals"]
            )
            or "none"
        )
    )
    print(f"mean z^2 {stat:.3f}  null mean {null_mean:.3f}  null 95% {p95:.3f}  p {p_val:.4f}")
    print(f"|z| >= 2 ({len(report['abs_z_ge_2'])}): {', '.join(report['abs_z_ge_2']) or 'none'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
