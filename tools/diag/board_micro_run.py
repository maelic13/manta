#!/usr/bin/env python3
"""Run `cross-engine-board-v3` microbenchmarks on pinned binaries and record the read.

Adapted from Basilisk's `tools/diag/board_micro_run.py` to Manta's `/local/`
and `tools/harness_common.py` conventions. Each binary is copied into the
output directory before timing, runs alternate across rounds (reversed on odd
rounds), one process per run pinned to one physical logical CPU, and the host
is verified idle before writing anything.

    python tools/diag/board_micro_run.py --out local/tools/results/a51-board-v3 \\
        --binary manta=zig-out/bin/manta-board-micro.exe \\
        --binary basilisk=D:/code/basilisk/build/release/board_micro_bench.exe \\
        [--rounds 3] [--samples 15] [--sample-ms 200] [--cpu 2] [--allow-busy]
"""

from __future__ import annotations

import argparse
import ctypes
import hashlib
import json
import os
import platform
import re
import shutil
import statistics
import subprocess
import sys
import time
from pathlib import Path

DIAG_DIR = Path(__file__).resolve().parent
REPO = DIAG_DIR.parents[1]
POSITIONS = REPO / "tests" / "data" / "board_micro_positions.fen"

COMPETITORS = (
    "manta",
    "basilisk",
    "rarog",
    "colosseum",
    "fastchess",
    "cutechess",
    "stockfish",
    "pawnocchio",
    "cargo",
    "rustc",
    "clang",
    "zig",
    "ninja",
    "cmake",
)


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest().upper()


def git(*args: str) -> str:
    out = subprocess.run(["git", *args], cwd=REPO, capture_output=True, text=True)
    return out.stdout.strip() if out.returncode == 0 else ""


def host_load() -> dict:
    """Measure CPU busy percentage (~3 s) and detect competing processes."""
    if sys.platform == "win32":
        out = subprocess.run(
            ["typeperf", r"\Processor(_Total)\% Processor Time", "-sc", "3"],
            capture_output=True,
            text=True,
        ).stdout
        samples = [float(v) for v in re.findall(r'","([0-9.]+)"', out)]
        busy = statistics.mean(samples) if samples else None
        tasks = subprocess.run(["tasklist", "/fo", "csv", "/nh"], capture_output=True, text=True).stdout
        names = [line.split('","')[0].strip('"') for line in tasks.splitlines() if line]
    else:

        def stat() -> tuple[int, int]:
            fields = [int(x) for x in Path("/proc/stat").read_text(encoding="utf-8").split("\n")[0].split()[1:]]
            return sum(fields), fields[3] + fields[4]

        t0, i0 = stat()
        time.sleep(3)
        t1, i1 = stat()
        busy = 100.0 * (1.0 - (i1 - i0) / max(t1 - t0, 1))
        names = subprocess.run(["ps", "-eo", "comm="], capture_output=True, text=True).stdout.split()
    seen = sorted(
        {
            n
            for n in names
            if any(c in n.lower() for c in COMPETITORS)
            and "board_micro" not in n.lower()
            and "board-micro" not in n.lower()
            and "board-v3" not in n.lower()
        }
    )
    return {"busy_percent": busy, "competitors": seen}


def pin(pid: int, cpu: int) -> None:
    """Pin a process to one logical CPU."""
    if sys.platform == "win32":
        kernel = ctypes.windll.kernel32
        handle = kernel.OpenProcess(0x0200 | 0x0400, False, pid)
        if not handle or not kernel.SetProcessAffinityMask(handle, ctypes.c_size_t(1 << cpu)):
            raise SystemExit(f"cannot pin process {pid} to CPU {cpu}")
        kernel.CloseHandle(handle)
    elif hasattr(os, "sched_setaffinity"):
        os.sched_setaffinity(pid, {cpu})
    else:
        raise SystemExit("no way to pin a process on this platform")


ROW = re.compile(r"^(\S+)\s+([0-9.]+)\s+([0-9.]+)\s+([0-9.]+)%\s+(\d+)$")
WORK = re.compile(r"^work (\S+)\s+(\d+) \S+\s+checksum ([0-9a-f]+)$")
SEMANTIC = re.compile(r"^semantic (\S+) (\d+)$")
NONCOMPARABLE = re.compile(r"^noncomparable (\S+) (.*)$")
MUST_AGREE = ("positions", "legal", "checking", "perft", "quiet_positions", "quiet")


def parse_output(output: str) -> tuple[dict[str, float], dict[str, dict], dict[str, object]]:
    medians: dict[str, float] = {}
    work: dict[str, dict] = {}
    semantic: dict[str, object] = {}
    for line in output.splitlines():
        s = line.strip()
        if m := ROW.match(s):
            medians[m.group(1)] = float(m.group(2))
        if m := WORK.match(s):
            work[m.group(1)] = {"ops": int(m.group(2)), "checksum": m.group(3)}
        if m := SEMANTIC.match(s):
            semantic[m.group(1)] = int(m.group(2))
        if m := NONCOMPARABLE.match(s):
            semantic[f"noncomparable {m.group(1)}"] = m.group(2)
    return medians, work, semantic


def run_once(binary: Path, args: argparse.Namespace) -> tuple[str, dict, dict, dict]:
    command = [
        str(binary),
        str(args.positions),
        "--samples",
        str(args.samples),
        "--sample-ms",
        str(args.sample_ms),
    ]
    if args.columns:
        command += ["--columns", args.columns]
    proc = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    pin(proc.pid, args.cpu)
    output, _ = proc.communicate()
    if proc.returncode != 0:
        raise SystemExit(f"{binary} exited {proc.returncode}:\n{output}")
    medians, work, semantic = parse_output(output)
    if not medians:
        raise SystemExit(f"no summary rows in the output of {binary}")
    if "preflight: PASS" not in output:
        raise SystemExit(f"{binary} did not pass its preflight")
    return output, medians, work, semantic


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--binary", action="append", required=True, metavar="LABEL=PATH")
    parser.add_argument("--revision", action="append", default=[], metavar="LABEL=SHA")
    parser.add_argument("--positions", type=Path, default=POSITIONS)
    parser.add_argument("--rounds", type=int, default=3)
    parser.add_argument("--samples", type=int, default=15)
    parser.add_argument("--sample-ms", type=float, default=200.0)
    parser.add_argument("--columns", default="")
    parser.add_argument("--cpu", type=int, default=2)
    parser.add_argument("--max-busy", type=float, default=15.0)
    parser.add_argument("--allow-busy", action="store_true")
    args = parser.parse_args(argv)

    if args.out.exists() and any(args.out.iterdir()):
        print(f"{args.out} is not empty; a read is never overwritten", file=sys.stderr)
        return 2
    load = host_load()
    busy = load["busy_percent"]
    unfit = (busy is None or busy > args.max_busy) or bool(load["competitors"])
    print(f"host: {busy if busy is None else round(busy, 1)}% busy; competitors {load['competitors'] or 'none'}")
    if unfit and not args.allow_busy:
        print("the host is not idle; stop the other work or pass --allow-busy (recorded)", file=sys.stderr)
        return 3
    args.out.mkdir(parents=True, exist_ok=True)

    revisions = dict(r.split("=", 1) for r in args.revision)
    binaries: list[tuple[str, Path]] = []
    for spec in args.binary:
        label, _, path = spec.partition("=")
        source = Path(path)
        if not label or not source.is_file():
            print(f"bad --binary {spec}", file=sys.stderr)
            return 2
        copy = args.out / f"{label}{source.suffix}"
        shutil.copy2(source, copy)
        binaries.append((label, copy))

    manifest = {
        "profile": "cross-engine-board-v3",
        "started_utc": time.strftime("%Y-%m-%d %H:%M:%SZ", time.gmtime()),
        "repo_revision": git("rev-parse", "HEAD"),
        "repo_dirty": bool(git("status", "--porcelain")),
        "host": {
            "platform": platform.platform(),
            "processor": platform.processor(),
            "load_before": load,
            "allow_busy": args.allow_busy,
            "cpu": args.cpu,
        },
        "positions": {"path": str(args.positions), "sha256": sha256(args.positions)},
        "samples": args.samples,
        "sample_ms": args.sample_ms,
        "rounds": args.rounds,
        "binaries": {
            label: {"sha256": sha256(path), "revision": revisions.get(label, "")} for label, path in binaries
        },
        "runs": [],
    }
    per_binary: dict[str, list[dict]] = {label: [] for label, _ in binaries}
    work_seen: dict[str, dict] = {}
    semantic_seen: dict[str, dict] = {}
    for round_index in range(args.rounds):
        order = binaries if round_index % 2 == 0 else list(reversed(binaries))
        for label, path in order:
            output, medians, work, semantic = run_once(path, args)
            name = f"run{round_index:02d}_{label}.txt"
            (args.out / name).write_text(output, encoding="utf-8")
            per_binary[label].append(medians)
            work_seen.setdefault(label, work)
            semantic_seen.setdefault(label, semantic)
            manifest["runs"].append({"round": round_index, "binary": label, "output": name})
            print(f"round {round_index} {label}: done")

    manifest["completed_utc"] = time.strftime("%Y-%m-%d %H:%M:%SZ", time.gmtime())
    manifest["load_after"] = host_load()
    labels = [label for label, _ in binaries]
    columns: list[str] = []
    for label in labels:
        columns += [c for c in per_binary[label][0] if c not in columns]
    summary = {}
    for column in columns:
        summary[column] = {
            label: statistics.median(run[column] for run in per_binary[label])
            for label in labels
            if column in per_binary[label][0]
        }
    manifest["summary_ns_per_op"] = summary
    manifest["work"] = work_seen
    manifest["semantic"] = semantic_seen
    differing = sorted(
        c
        for c in columns
        if len({json.dumps(work_seen[label].get(c)) for label in labels if c in work_seen[label]}) > 1
    )
    manifest["checksums_differ"] = differing
    disagree = sorted(
        k
        for k in MUST_AGREE
        if len({semantic_seen[label].get(k) for label in labels} - {None}) > 1
    )
    manifest["semantic_disagree"] = disagree
    (args.out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

    header = f"{'column':16s}" + "".join(f"{label:>14s}" for label in labels)
    if len(labels) > 1:
        header += "".join(f"{label + '/' + labels[0]:>16s}" for label in labels[1:])
    print("\nmedian ns/op over runs\n" + header)

    def cell(row: dict, label: str) -> str:
        return f"{row[label]:14.3f}" if label in row else f"{'-':>14s}"

    def ratio(row: dict, label: str) -> str:
        if label in row and labels[0] in row and row[labels[0]] > 0:
            return f"{row[label] / row[labels[0]]:16.4f}"
        return f"{'-':>16s}"

    for column in columns:
        row = summary[column]
        print(
            f"{column:16s}"
            + "".join(cell(row, label) for label in labels)
            + "".join(ratio(row, label) for label in labels[1:])
        )
    if len(labels) > 1:
        keys = sorted({k for label in labels for k in semantic_seen[label]})
        print("\nsemantic counts\n" + f"{'':24s}" + "".join(f"{label:>14s}" for label in labels))
        for key in keys:
            print(f"{key:24s}" + "".join(f"{str(semantic_seen[label].get(key, '-')):>14s}" for label in labels))
    if differing:
        print(f"\nwork or checksums differ between binaries: {', '.join(differing)}")
    print(f"\nrecorded in {args.out}")
    if disagree:
        print(f"\nSEMANTIC DISAGREEMENT, the read is not comparable: {', '.join(disagree)}")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
