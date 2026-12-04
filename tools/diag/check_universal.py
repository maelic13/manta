#!/usr/bin/env python3
"""Verify Manta's universal x86-64 binary tier selection (under Intel SDE or natively).

Under Intel SDE (`--sde <dir>`), each emulated CPU must auto-select the tier
defined by `universal/dispatch.zig`, report it on the startup banner, and
reproduce the exact declared bench node count:
  - Pentium 4 Prescott (`p4p`, Linux only): `base`
  - Nehalem (`nhm`, Linux only), Sandy Bridge (`snb`), Ivy Bridge (`ivb`): `sse42`
  - Haswell (`hsw`), Skylake (`skl`), Ice Lake (`icl`), Alder Lake (`adl`): `pext`

Additionally, forcing an unsupported tier (`MANTA_ISA=pext` on Sandy Bridge)
must be refused with exit code 1 and an `info string` explanation before any
engine code starts. (AMD slow-PEXT families `0x15`/`0x17` are covered by unit
tests in `universal/dispatch.zig`, because Intel SDE does not emulate AMD.)

Under `--native-only`, verifies auto-selection, all four forced tiers
(`MANTA_ISA=base|sse42|avx2|pext`) matching one bench node count, and unknown
`MANTA_ISA` refusal directly on an x86-64-v3 host.
"""

from __future__ import annotations

import argparse
import os
import platform
import queue
import re
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

SELECTION: tuple[tuple[str, str], ...] = (
    ("snb", "sse42"),
    ("ivb", "sse42"),
    ("hsw", "pext"),
    ("skl", "pext"),
    ("icl", "pext"),
    ("adl", "pext"),
)
LINUX_ONLY: tuple[tuple[str, str], ...] = (
    ("p4p", "base"),
    ("nhm", "sse42"),
)
ALL_TIERS: tuple[str, ...] = ("base", "sse42", "avx2", "pext")

BANNER_RE = re.compile(r"^Manta .+ \((base|sse42|avx2|pext),.*\)\s*$", re.MULTILINE)
NODES_RE = re.compile(r"^Nodes searched\s*:\s*(\d+)\s*$", re.MULTILINE)
FORCE_VAR = "MANTA_ISA"


def parse_banner_and_nodes(output: str) -> tuple[str | None, str | None]:
    banner = BANNER_RE.search(output)
    nodes = NODES_RE.findall(output)
    return (banner.group(1) if banner else None, nodes[-1] if nodes else None)


def find_sde_launcher(sde_path: Path) -> Path:
    if sde_path.is_file():
        return sde_path
    if sde_path.is_dir():
        for name in ("sde64", "sde64.exe", "sde.exe", "sde"):
            cand = sde_path / name
            if cand.is_file():
                return cand
    raise FileNotFoundError(f"no SDE launcher found at {sde_path}")


def run_uci_bench(
    cmd: list[str],
    depth: int,
    forced: str | None,
    timeout: int,
) -> tuple[int, str]:
    """Run Manta via UCI stdin (`bench <depth>`, wait `Nodes/second`, `quit`)."""
    env = dict(os.environ)
    env.pop(FORCE_VAR, None)
    if forced is not None:
        env[FORCE_VAR] = forced

    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
        bufsize=1,
        env=env,
    )
    assert proc.stdin is not None and proc.stdout is not None

    lines_q: queue.Queue[str | None] = queue.Queue()

    def reader() -> None:
        for line in proc.stdout:
            lines_q.put(line.rstrip("\r\n"))
        lines_q.put(None)

    threading.Thread(target=reader, daemon=True).start()
    collected: list[str] = []

    try:
        try:
            proc.stdin.write(f"bench {depth}\n")
            proc.stdin.flush()
        except BrokenPipeError:
            pass

        deadline = time.monotonic() + timeout
        saw_done = False
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                proc.kill()
                proc.wait()
                return -1, f"timed out after {timeout}s\n" + "\n".join(collected[-20:])
            try:
                line = lines_q.get(timeout=min(remaining, 1.0))
            except queue.Empty:
                if proc.poll() is not None:
                    break
                continue
            if line is None:
                break
            collected.append(line)
            if line.startswith("Nodes/second"):
                saw_done = True
                break

        if saw_done:
            try:
                proc.stdin.write("quit\n")
                proc.stdin.flush()
            except BrokenPipeError:
                pass

        try:
            rc = proc.wait(timeout=30)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
            return -1, "engine did not exit after quit\n" + "\n".join(collected[-20:])
        # Drain any trailing output lines briefly.
        while True:
            try:
                extra = lines_q.get(timeout=0.05)
                if extra is None:
                    break
                collected.append(extra)
            except queue.Empty:
                break
        return rc, "\n".join(collected)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()


def run_refusal(cmd: list[str], forced: str, timeout: int) -> tuple[int, str]:
    env = dict(os.environ)
    env[FORCE_VAR] = forced
    try:
        res = subprocess.run(
            cmd,
            input="uci\nquit\n",
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            env=env,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired:
        return -1, f"timed out after {timeout}s"
    return res.returncode, res.stdout + res.stderr


def check_sde_selection(
    sde: Path,
    binary: Path,
    cpu: str,
    expected_tier: str,
    expected_nodes: str,
    depth: int,
    timeout: int,
) -> str | None:
    rc, output = run_uci_bench([str(sde), f"-{cpu}", "--", str(binary)], depth, None, timeout)
    tier, got_nodes = parse_banner_and_nodes(output)
    if rc != 0 or tier != expected_tier or got_nodes != expected_nodes:
        tail = "\n".join(output.splitlines()[-15:])
        return f"CPU {cpu}: expected {expected_tier}/{expected_nodes}, got {tier or '-'}/{got_nodes or '-'} (exit {rc})\n{tail}"
    print(f"CPU {cpu}: {tier}, bench {depth} = {got_nodes}", flush=True)
    return None


def check_sde_refusal(sde: Path, binary: Path, timeout: int) -> str | None:
    rc, output = run_refusal([str(sde), "-snb", "--", str(binary)], "pext", timeout)
    tier, _ = parse_banner_and_nodes(output)
    if rc != 1 or "cannot run" not in output or "info string" not in output or tier is not None:
        return f"CPU snb with {FORCE_VAR}=pext: not refused cleanly (exit {rc})\n{output[-2000:]}"
    print(f"CPU snb with {FORCE_VAR}=pext: refused cleanly (exit 1)", flush=True)
    return None


def check_native(binary: Path, expected_nodes: str, depth: int, timeout: int) -> list[str]:
    failures: list[str] = []
    rc, output = run_uci_bench([str(binary)], depth, None, timeout)
    auto_tier, auto_nodes = parse_banner_and_nodes(output)
    if rc != 0 or auto_tier not in ALL_TIERS or auto_nodes != expected_nodes:
        failures.append(
            f"auto-select: expected tier in {ALL_TIERS} and {expected_nodes} nodes, "
            f"got {auto_tier}/{auto_nodes} (exit {rc})"
        )
    else:
        print(f"native auto: {auto_tier}, bench {depth} = {auto_nodes}", flush=True)

    for tier in ALL_TIERS:
        rc, output = run_uci_bench([str(binary)], depth, tier, timeout)
        got_tier, got_nodes = parse_banner_and_nodes(output)
        if rc != 0 or got_tier != tier or got_nodes != expected_nodes:
            failures.append(
                f"forced {tier}: expected {tier}/{expected_nodes}, got {got_tier}/{got_nodes} (exit {rc})"
            )
        else:
            print(f"native forced {tier}: {got_tier}, bench {depth} = {got_nodes}", flush=True)

    for bad in ("none", "avx512", "PEXT"):
        rc, output = run_refusal([str(binary)], bad, timeout)
        got_tier, _ = parse_banner_and_nodes(output)
        if rc != 1 or "names no tier" not in output or "info string" not in output or got_tier is not None:
            failures.append(f"{FORCE_VAR}={bad}: not refused cleanly (exit {rc})\n{output[-1000:]}")
        else:
            print(f"native {FORCE_VAR}={bad}: refused cleanly (exit 1)", flush=True)
    return failures


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--binary", required=True, type=Path)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--sde", type=Path, help="Intel SDE launcher or directory")
    group.add_argument("--native-only", action="store_true", help="Run forced-tier checks natively without SDE")
    parser.add_argument("--bench", required=True, help="Expected bench node count (or 'auto' to measure natively first)")
    parser.add_argument("--depth", type=int, default=13, help="Bench depth (default: 13)")
    parser.add_argument("--timeout", type=int, default=1800, help="Timeout per run in seconds")
    parser.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    args = parser.parse_args(argv)

    if not args.binary.is_file():
        parser.error(f"binary not found: {args.binary}")

    if args.native_only:
        failures = check_native(args.binary, args.bench, args.depth, args.timeout)
        for fail in failures:
            print(f"FAIL: {fail}", file=sys.stderr)
        if failures:
            return 1
        print("universal native check: PASS")
        return 0

    try:
        sde = find_sde_launcher(args.sde)
    except FileNotFoundError as err:
        parser.error(str(err))

    expected_nodes = args.bench
    if expected_nodes == "auto":
        rc, output = run_uci_bench([str(args.binary)], args.depth, None, args.timeout)
        _, measured = parse_banner_and_nodes(output)
        if rc != 0 or not measured or int(measured) <= 0:
            print(f"FAIL: could not measure native reference bench {args.depth} (exit {rc})", file=sys.stderr)
            return 1
        expected_nodes = measured
        print(f"native reference bench {args.depth} = {expected_nodes}", flush=True)

    pairs = list(SELECTION) + (list(LINUX_ONLY) if platform.system() == "Linux" else [])
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        jobs = [
            pool.submit(check_sde_selection, sde, args.binary, cpu, tier, expected_nodes, args.depth, args.timeout)
            for cpu, tier in pairs
        ]
        jobs.append(pool.submit(check_sde_refusal, sde, args.binary, args.timeout))
        failures = [fail for job in jobs if (fail := job.result())]

    for fail in failures:
        print(f"FAIL: {fail}", file=sys.stderr)
    if failures:
        return 1
    print(f"universal SDE selection: PASS on {len(pairs)} CPUs + refusal")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
