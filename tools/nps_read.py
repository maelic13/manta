#!/usr/bin/env python3
"""Two-step interleaved pooled NPS read (`bench 13` and 200-position game cohort).

Portable Python adaptation of Rarog's `tools/nps_read.py` for Manta, using
`tools/harness_common.py` for idle-host checks and Manta's open-stdin bench
protocol.

    python tools/nps_read.py --base <pool> --cand <pool> --out <dir> --label "..."
    python tools/nps_read.py --base <pool> --cand <pool> --positions tools/nps_positions_v1.jsonl --out <dir>
    python tools/nps_read.py --extend <dir>          # step 2: four more cycles
    python tools/nps_read.py --report <dir>          # recompute from raw.json

Step 1 (2 cycles, +-0.4%): accept >= +0.9%, close NO_CHANGE <= +0.1%, else --extend.
Step 2 (6 cycles, +-0.3%): accept >= +0.5% with 95% CI > 0; reject disturbed cycles (> 1% from arm median).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import re
import statistics
import subprocess
import sys
import time
from pathlib import Path

TOOLS_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(TOOLS_DIR))
import harness_common as hc  # noqa: E402

MANIFEST_ROW = re.compile(r"^([0-9A-F]{64})\s+(\S+)$", re.M)
MANIFEST_FINGERPRINT = re.compile(r"^fingerprint\s*:\s*(\d+)\b", re.M)
MANIFEST_FIELD = re.compile(r"^(\w+)\s*:\s*(.+?)\s*$", re.M)
T95 = {
    2: 4.303,
    3: 3.182,
    4: 2.776,
    5: 2.571,
    6: 2.447,
    7: 2.365,
    8: 2.306,
    9: 2.262,
    10: 2.228,
    12: 2.179,
    14: 2.145,
    16: 2.120,
    20: 2.086,
    30: 2.042,
}
MAX_BUSY_PERCENT = 15.0
WARMUP_DEPTH = 6
QUIET_CEILING_PERCENT = 10.0
GAME_HASH_MB = 64
QUIET_SECONDS = 60
MAX_QUIET_MINUTES = 30


def pool_manifest(directory: Path) -> Path:
    manifests = sorted(directory.glob("manifest-*.txt"))
    if len(manifests) != 1:
        raise SystemExit(
            f"{directory}: expected one manifest-<tier>.txt, found {[m.name for m in manifests] or 'none'}"
        )
    return manifests[0]


def pool_fingerprint(directory: Path) -> int:
    manifest = pool_manifest(directory)
    m = MANIFEST_FINGERPRINT.search(manifest.read_text(encoding="utf-8"))
    if not m:
        raise SystemExit(f"{manifest}: records no fingerprint")
    return int(m.group(1))


def pool(directory: Path) -> list[Path]:
    manifest = pool_manifest(directory)
    rows = MANIFEST_ROW.findall(manifest.read_text(encoding="utf-8"))
    if not rows:
        raise SystemExit(f"{manifest}: no build rows")
    if len(rows) < 2:
        raise SystemExit(f"{manifest}: one build gives no spread; a pool needs at least two copies/builds")
    pool_fingerprint(directory)
    builds = []
    for digest, name in rows:
        exe = directory / name
        if not exe.is_file():
            raise SystemExit(f"{exe}: missing from pool directory")
        if hashlib.sha256(exe.read_bytes()).hexdigest().upper() != digest:
            raise SystemExit(f"{exe}: does not match its manifest")
        builds.append(exe)
    return builds


def parse_option(text: str) -> tuple[str, str]:
    name, sep, value = text.partition("=")
    if not sep or not name.strip() or not value.strip():
        raise SystemExit(f"option {text!r}: expected NAME=VALUE")
    return name.strip(), value.strip()


def read_bench(exe: Path, fingerprint: int | None, options=(), *, depth: int = 13, repeats: int = 3) -> list[dict]:
    res = hc.run_manta_bench(exe, depth=depth, repeats=repeats, options=list(options), timeout_seconds=900.0)
    runs = [{"nodes": int(r["nodes"]), "ms": int(r["ms"]), "nps": int(r["nps"])} for r in res["runs"]]
    if len(runs) != repeats:
        raise SystemExit(f"{exe}: expected {repeats} bench runs, got {len(runs)}")
    for run in runs:
        if fingerprint is None:
            if run["nodes"] <= 0:
                raise SystemExit(f"{exe}: a run searched no nodes")
        elif run["nodes"] != fingerprint:
            raise SystemExit(f"{exe}: benched {run['nodes']}, not {fingerprint}: wrong binary")
    return runs


def game_positions(path: Path) -> dict:
    manifest = path.with_name(path.name + ".manifest.txt")
    if not manifest.exists():
        raise SystemExit(f"{path}: no manifest {manifest.name}")
    fields = dict(MANIFEST_FIELD.findall(manifest.read_text(encoding="utf-8")))
    data = path.read_bytes().replace(b"\r\n", b"\n")
    if hashlib.sha256(data).hexdigest() != fields.get("set_sha256"):
        raise SystemExit(f"{path}: does not match its manifest's set_sha256")
    fens = [json.loads(line)["fen"] for line in data.decode("utf-8").splitlines() if line.strip()]
    if not fens:
        raise SystemExit(f"{path}: no positions")
    return {"path": str(path), "sha256": fields["set_sha256"], "nodes": int(fields["nodes"]), "fens": fens}


def search_position(exe: Path, fen: str, nodes: int, hash_mb: int, options=()) -> dict:
    proc = subprocess.Popen(
        [str(exe)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        bufsize=1,
    )
    assert proc.stdin is not None and proc.stdout is not None

    def send(line: str) -> None:
        proc.stdin.write(line + "\n")
        proc.stdin.flush()

    def until(token: str) -> list[str]:
        lines = []
        while True:
            line = proc.stdout.readline()
            if not line:
                raise SystemExit(f"{exe}: exited before {token!r}")
            lines.append(line)
            if line.startswith(token):
                return lines

    try:
        send("uci")
        until("uciok")
        for name, value in [("Threads", "1"), ("Hash", str(hash_mb)), *options]:
            send(f"setoption name {name} value {value}")
        elapsed = 0.0
        lines: list[str] = []
        for go in ("depth 1", f"nodes {nodes}"):
            send("ucinewgame")
            send("isready")
            until("readyok")
            send(f"position fen {fen}")
            started = time.perf_counter()
            send(f"go {go}")
            lines = until("bestmove")
            elapsed = time.perf_counter() - started
        send("quit")
        proc.wait(timeout=30)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()

    last_nodes, last_depth = 0, 0
    for line in lines:
        tokens = line.split()
        if tokens[:1] == ["info"] and "nodes" in tokens:
            last_nodes = int(tokens[tokens.index("nodes") + 1])
            if "depth" in tokens:
                last_depth = int(tokens[tokens.index("depth") + 1])
    return {"seconds": elapsed, "best": lines[-1].split()[1], "last_nodes": last_nodes, "depth": last_depth}


def read_games(exe: Path, workload: dict, options=()) -> list[dict]:
    rows = [search_position(exe, fen, workload["nodes"], workload["hash"], options) for fen in workload["fens"]]
    seconds = sum(r["seconds"] for r in rows)
    nodes = workload["nodes"] * len(rows)
    return [
        {
            "nodes": nodes,
            "ms": round(1000 * seconds, 3),
            "nps": int(nodes / seconds) if seconds > 0 else nodes,
            "tree": [[r["best"], r["last_nodes"]] for r in rows],
            "depths": [r["depth"] for r in rows],
        }
    ]


def check_tree(record: dict, arm: str, runs: list[dict], exe: Path) -> None:
    tree = runs[0]["tree"]
    known = record["arms"][arm].get("game_tree")
    if known is None:
        record["arms"][arm]["game_tree"] = tree
    elif tree != known:
        moved = sum(1 for a, b in zip(tree, known) if a != b)
        raise SystemExit(
            f"{exe}: searched another tree on {moved} of {len(tree)} positions: non-deterministic or wrong binary"
        )


def warm_up(exe: Path, options=()) -> dict:
    res = hc.run_manta_bench(exe, depth=WARMUP_DEPTH, repeats=1, options=list(options), timeout_seconds=300.0)
    return {"exe": str(exe), "depth": WARMUP_DEPTH, "nodes": res["nodes"], "ms": res["time_ms"], "nps": res["nps"]}


def check_threads(options: dict, smp: bool) -> None:
    threads = {arm: max([int(v) for n, v in options[arm] if n.lower() == "threads"] or [1]) for arm in options}
    multi = {arm for arm, count in threads.items() if count > 1}
    if smp and multi != set(options):
        raise SystemExit("--smp is for arms that both set Threads above 1")
    if not smp and multi:
        raise SystemExit("an arm sets Threads above 1: Lazy SMP node counts vary, pass --smp")


def check_arms(base_dir: Path, cand_dir: Path, builds: dict, options: dict, *, allow_identical_arms: bool = False) -> None:
    if base_dir.resolve() == cand_dir.resolve():
        if list(options["base"]) == list(options["cand"]) and not allow_identical_arms:
            raise SystemExit("one pool on both arms needs the arms' options to differ")
        return
    base_hashes = {hashlib.sha256(e.read_bytes()).hexdigest() for e in builds["base"]}
    cand_hashes = {hashlib.sha256(e.read_bytes()).hexdigest() for e in builds["cand"]}
    if base_hashes & cand_hashes and not allow_identical_arms:
        raise SystemExit("base and cand pools share identical binary bytes (pass --allow-identical-arms for a null smoke)")


def host_state() -> dict:
    busy_procs = hc.get_busy_processes()
    busy_pct = hc.get_host_busy_percent(window_seconds=1.5, settle_seconds=0.5)
    return {
        "busy_percent": None if busy_pct is None else round(float(busy_pct), 1),
        "busy_processes": busy_procs,
    }


def idle_refusal(state: dict, max_busy: float = MAX_BUSY_PERCENT) -> list[str]:
    reasons = []
    if state["busy_processes"]:
        reasons.append("engine, harness or build processes are running: " + ", ".join(state["busy_processes"]))
    if state["busy_percent"] is not None and state["busy_percent"] > max_busy:
        reasons.append(f"host CPU is {state['busy_percent']:.0f}%, over the {max_busy:.0f}% ceiling")
    return reasons


def check_host(record: dict, allow_busy: bool) -> None:
    state = host_state()
    reasons = idle_refusal(state)
    record.setdefault("host_checks", []).append(
        {**state, "at": time.strftime("%Y-%m-%dT%H:%M:%S"), "waived": bool(reasons and allow_busy)}
    )
    if reasons and not allow_busy:
        raise SystemExit(
            "HOST NOT IDLE - " + "; ".join(reasons) + ". Stop the other work and re-run, or pass --allow-busy-host."
        )
    if reasons:
        print("WARNING: host not idle, check waived: " + "; ".join(reasons), flush=True)
    else:
        print(f"host idle: {state['busy_percent']}% CPU, no engine, harness or build process", flush=True)


def wait_quiet(record: dict, allow_busy: bool, seconds: float, clock=time.monotonic) -> None:
    if seconds <= 0:
        return
    print(f"waiting for {seconds:.0f} s of host load at most {QUIET_CEILING_PERCENT:.0f}% ...", flush=True)
    started = clock()
    quiet_since = None
    readings = []
    while True:
        state = host_state()
        readings.append(state["busy_percent"])
        quiet = not state["busy_processes"] and (
            state["busy_percent"] is None or state["busy_percent"] <= QUIET_CEILING_PERCENT
        )
        now = clock()
        if quiet:
            quiet_since = now if quiet_since is None else quiet_since
            if now - quiet_since >= seconds:
                break
        else:
            quiet_since = None
        if now - started > 60 * MAX_QUIET_MINUTES:
            reasons = idle_refusal(state, QUIET_CEILING_PERCENT) or ["host load never stayed down"]
            record.setdefault("quiet_waits", []).append(
                {"seconds": round(now - started, 1), "busy_percent": readings, "quiet": False, "waived": allow_busy}
            )
            if not allow_busy:
                raise SystemExit(f"HOST NOT QUIET - {'; '.join(reasons)} for {MAX_QUIET_MINUTES} min.")
            print("WARNING: host never quiet, wait waived: " + "; ".join(reasons), flush=True)
            return
    record.setdefault("quiet_waits", []).append(
        {"seconds": round(clock() - started, 1), "busy_percent": readings, "quiet": True, "waived": False}
    )
    print(f"host quiet after {clock() - started:.0f} s", flush=True)


def best_readings(record: dict, arm: str) -> list[list[float]]:
    builds = record["arms"][arm]["builds"]
    return [
        [max(run["nps"] for run in cycle["readings"][arm][str(i)]) for cycle in record["cycles"]]
        for i in range(len(builds))
    ]


def estimate(record: dict) -> dict:
    base = best_readings(record, "base")
    cand = best_readings(record, "cand")
    base_medians = [statistics.median(rows) for rows in base]
    cand_medians = [statistics.median(rows) for rows in cand]
    base_level = statistics.mean(base_medians)
    cand_level = statistics.mean(cand_medians)
    delta = 100.0 * (cand_level / base_level - 1.0)
    nb, nc = len(base_medians), len(cand_medians)
    pooled = (
        (nb - 1) * statistics.variance(base_medians) + (nc - 1) * statistics.variance(cand_medians)
    ) / (nb + nc - 2)
    se = 100.0 * math.sqrt(pooled * (1 / nb + 1 / nc)) / base_level
    df = nb + nc - 2
    t = T95.get(df) or T95[max(k for k in T95 if k <= df)]
    cycles = len(record["cycles"])
    disturbed = []
    for arm, rows in (("base", base), ("cand", cand)):
        cycle_means = [statistics.mean(rows[b][c] for b in range(len(rows))) for c in range(cycles)]
        reference = statistics.median(cycle_means)
        for c, mean in enumerate(cycle_means):
            if abs(mean / reference - 1.0) > 0.01:
                disturbed.append((arm, c))
    if cycles == 2:
        disturbed = [
            (arm, 1)
            for arm, rows in (("base", base), ("cand", cand))
            if abs(statistics.mean(r[1] for r in rows) / statistics.mean(r[0] for r in rows) - 1.0) > 0.01
        ]
    return {
        "cycles": cycles,
        "builds": [nb, nc],
        "base_level": base_level,
        "cand_level": cand_level,
        "base_medians": base_medians,
        "cand_medians": cand_medians,
        "delta_percent": delta,
        "se_percent": se,
        "t": t,
        "df": df,
        "low_percent": delta - t * se,
        "high_percent": delta + t * se,
        "disturbed": disturbed,
    }


def decide(est: dict, no_regression: bool) -> str:
    cycles, delta, low = est["cycles"], est["delta_percent"], est["low_percent"]
    disturbed_cycles = {c for _, c in est["disturbed"]}
    if (cycles == 2 and disturbed_cycles) or (cycles >= 6 and len(disturbed_cycles) >= 3):
        return "disturbed: repeat the step, do not interpret"
    if no_regression:
        if cycles < 6:
            if delta >= -0.1:
                return "pass: regression excluded by step 1"
            if delta <= -0.9:
                return "fail: regression by step 1"
            return "between: run step 2 (--extend, four more cycles)"
        return "pass: no regression" if delta > -0.5 else "fail: regression"
    if cycles < 6:
        if delta >= 0.9:
            return "accepted by step 1"
        if delta <= 0.1:
            return "closed NO_CHANGE by step 1"
        return "between: run step 2 (--extend, four more cycles)"
    return "accepted" if delta >= 0.5 and low > 0 else "closed NO_CHANGE"


def game_tree_warning(record: dict) -> str | None:
    base, cand = (record["arms"][arm].get("game_tree") for arm in ("base", "cand"))
    if base is None or cand is None or base == cand:
        return None
    moved = sum(1 for a, b in zip(base, cand) if a != b)
    return (
        f"WARNING: the arms search different trees on {moved} of {len(base)} game positions; "
        "their NPS is not a pure speed read"
    )


def tree_warning(fingerprints: dict) -> str | None:
    base, cand = fingerprints.get("base"), fingerprints.get("cand")
    if base is None or cand is None or base == cand:
        return None
    return f"WARNING: the arms search different trees ({base:,} vs {cand:,}); read time-to-depth too"


def report(record: dict, no_regression: bool) -> str:
    est = estimate(record)
    verdict = (
        "none: a multi-thread cell (--smp), its node counts vary by run; no speed rule reads it"
        if record.get("smp")
        else decide(est, no_regression)
    )
    lines = [
        f"== {record['label']}",
        f"base {record['arms']['base']['pool']} ({est['builds'][0]} builds)  "
        f"cand {record['arms']['cand']['pool']} ({est['builds'][1]} builds)",
        "options: "
        + "; ".join(
            f"{arm} "
            + (", ".join(f"{n}={v}" for n, v in record["arms"][arm].get("options", [])) or "defaults")
            + f" at {record['arms'][arm].get('fingerprint', '?')}"
            for arm in ("base", "cand")
        ),
        f"cycles {est['cycles']}; CPU before each: {[c.get('cpu_before') for c in record['cycles']]}; "
        f"after {record.get('cpu_after')}",
        "per-build medians (nps): base "
        + ", ".join(f"{m:,.0f}" for m in est["base_medians"])
        + " | cand "
        + ", ".join(f"{m:,.0f}" for m in est["cand_medians"]),
        f"levels: base {est['base_level']:,.0f}  cand {est['cand_level']:,.0f}",
        f"delta {est['delta_percent']:+.2f}%  95% t-interval {est['low_percent']:+.2f}% .. "
        f"{est['high_percent']:+.2f}% (t {est['t']}, df {est['df']})",
        f"disturbed cycles: {est['disturbed'] or 'none'}",
        f"verdict: {verdict}",
    ]
    workload = record.get("workload")
    if workload:
        lines.insert(
            1,
            f"workload: {len(workload['fens'])} game positions ({workload['path']}, {workload['sha256'][:12]}), "
            f"go nodes {workload['nodes']}, Hash {workload['hash']}, fresh process per position",
        )
    for warning in (
        tree_warning({arm: record["arms"][arm].get("fingerprint") for arm in ("base", "cand")}),
        game_tree_warning(record),
    ):
        if warning:
            lines.append(warning)
    return "\n".join(lines)


def run_cycles(
    record: dict,
    out: Path,
    builds: dict[str, list[Path]],
    cycles: int,
    fingerprints: dict[str, int | None],
    options: dict | None = None,
    *,
    depth: int = 13,
    repeats: int = 3,
) -> None:
    options = options or {}
    arms = list(builds)
    order_forward = [(arm, i) for arm in arms for i in range(len(builds[arm]))]
    for _ in range(cycles):
        number = len(record["cycles"])
        cpu = host_state()["busy_percent"]
        order = order_forward if number % 2 == 0 else order_forward[::-1]
        readings: dict[str, dict[str, list[dict]]] = {arm: {} for arm in arms}
        workload = record.get("workload")
        for arm, i in order:
            if workload:
                runs = read_games(builds[arm][i], workload, options.get(arm, ()))
                check_tree(record, arm, runs, builds[arm][i])
            else:
                runs = read_bench(builds[arm][i], fingerprints[arm], options.get(arm, ()), depth=depth, repeats=repeats)
            readings[arm][str(i)] = runs
        record["cycles"].append(
            {
                "cycle": number,
                "cpu_before": cpu,
                "readings": readings,
                "finished": time.strftime("%Y-%m-%dT%H:%M:%S"),
            }
        )
        (out / "raw.json").write_text(json.dumps(record, indent=1), encoding="utf-8")
        print(f"cycle {number + 1}: CPU {cpu}% before", flush=True)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--base", type=Path)
    parser.add_argument("--cand", type=Path)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--label", default="")
    parser.add_argument("--cycles", type=int, default=2, help="step 1 cycles (default 2)")
    parser.add_argument("--depth", type=int, default=13, help="bench depth (default 13)")
    parser.add_argument("--repeats", type=int, default=3, help="bench repeats per reading (default 3)")
    parser.add_argument("--extend", type=Path, help="add four cycles to this read (step 2)")
    parser.add_argument("--report", type=Path, help="recompute a read from raw.json")
    parser.add_argument("--no-regression", action="store_true")
    parser.add_argument("--allow-busy-host", action="store_true")
    parser.add_argument("--allow-identical-arms", action="store_true")
    parser.add_argument("--quiet-seconds", type=float, default=QUIET_SECONDS)
    parser.add_argument("--base-option", action="append", default=[], metavar="NAME=VALUE")
    parser.add_argument("--cand-option", action="append", default=[], metavar="NAME=VALUE")
    parser.add_argument("--base-fingerprint", type=int)
    parser.add_argument("--cand-fingerprint", type=int)
    parser.add_argument("--positions", type=Path)
    parser.add_argument("--max-positions", type=int, default=0, help="optional prefix slice for smoke checks")
    parser.add_argument("--nodes", type=int)
    parser.add_argument("--hash", type=int, default=GAME_HASH_MB)
    parser.add_argument("--smp", action="store_true")
    args = parser.parse_args(argv)

    if args.report:
        record = json.loads((args.report / "raw.json").read_text(encoding="utf-8"))
        print(report(record, args.no_regression or record.get("no_regression", False)))
        return 0

    if args.extend:
        out = args.extend
        record = json.loads((out / "raw.json").read_text(encoding="utf-8"))
        if len(record["cycles"]) != 2:
            raise SystemExit(f"{out}: step 2 extends a two-cycle read, this one has {len(record['cycles'])}")
        builds = {arm: pool(Path(record["arms"][arm]["pool"])) for arm in ("base", "cand")}
        fingerprints = {
            arm: None
            if record.get("smp")
            else record["arms"][arm].get("fingerprint") or pool_fingerprint(Path(record["arms"][arm]["pool"]))
            for arm in builds
        }
        options = {arm: [tuple(o) for o in record["arms"][arm].get("options", [])] for arm in builds}
        check_host(record, args.allow_busy_host)
        cycles = 4
        depth = int(record.get("bench_depth", 13))
        repeats = int(record.get("bench_repeats", 3))
    else:
        if not (args.base and args.cand and args.out):
            parser.error("--base, --cand and --out are required for a new read")
        out = args.out
        out.mkdir(parents=True, exist_ok=True)
        if (out / "raw.json").exists():
            raise SystemExit(f"{out}/raw.json exists: --extend it or choose another directory")
        builds = {"base": pool(args.base), "cand": pool(args.cand)}
        options = {
            "base": [parse_option(o) for o in args.base_option],
            "cand": [parse_option(o) for o in args.cand_option],
        }
        check_threads(options, args.smp)
        if args.smp and (args.positions or args.base_fingerprint or args.cand_fingerprint):
            parser.error("--smp reads bench with no fingerprint")
        fingerprints = (
            {"base": None, "cand": None}
            if args.smp
            else {
                "base": args.base_fingerprint or pool_fingerprint(args.base),
                "cand": args.cand_fingerprint or pool_fingerprint(args.cand),
            }
        )
        check_arms(args.base, args.cand, builds, options, allow_identical_arms=args.allow_identical_arms)
        warning = tree_warning(fingerprints)
        if warning:
            print(warning, flush=True)
        if args.nodes is not None and not args.positions:
            parser.error("--nodes requires --positions")
        record = {
            "label": args.label,
            "started": time.strftime("%Y-%m-%dT%H:%M:%S"),
            "no_regression": args.no_regression,
            "smp": args.smp,
            "bench_depth": args.depth,
            "bench_repeats": args.repeats,
            "arms": {
                arm: {
                    "pool": str(path),
                    "builds": [str(e) for e in builds[arm]],
                    "fingerprint": fingerprints[arm],
                    "options": options[arm],
                }
                for arm, path in (("base", args.base), ("cand", args.cand))
            },
            "cycles": [],
        }
        if args.positions:
            workload = game_positions(args.positions)
            if args.max_positions > 0:
                workload["fens"] = workload["fens"][: args.max_positions]
            workload["nodes"] = args.nodes or workload["nodes"]
            workload["hash"] = args.hash
            record["workload"] = workload
        check_host(record, args.allow_busy_host)
        record["warmup"] = [warm_up(exe, options[arm]) for arm in builds for exe in builds[arm]]
        cycles = args.cycles
        depth = args.depth
        repeats = args.repeats

    wait_quiet(record, args.allow_busy_host, args.quiet_seconds)
    run_cycles(record, out, builds, cycles, fingerprints, options, depth=depth, repeats=repeats)
    record["cpu_after"] = host_state()["busy_percent"]
    record["finished"] = time.strftime("%Y-%m-%dT%H:%M:%S")
    (out / "raw.json").write_text(json.dumps(record, indent=1), encoding="utf-8")
    for arm in builds:
        pool(Path(record["arms"][arm]["pool"]))
    text = report(record, record.get("no_regression", False))
    (out / "read.txt").write_text(text + "\n", encoding="utf-8")
    print(text)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
