#!/usr/bin/env python3
"""Shared preflight, provenance, topology, and post-run guards for Manta harnesses.

Portable Python counterpart to Rarog's and Manta's `harness_common.ps1`, keeping
every guard shared across `colosseum.py`, `nps_read.py`, `profile.py`, and
backup `fastchess`/`weather-factory` workflows.

Zero adjudication (ADR-0071, natural-v1): measured games end only by the rules
of chess.
"""

from __future__ import annotations

import ctypes
import dataclasses
import fnmatch
import hashlib
import json
import math
import os
import pathlib
import random
import re
import shutil
import struct
import subprocess
import sys
import time
from typing import Any

TOOLS_DIR = pathlib.Path(__file__).resolve().parent
REPO_ROOT = TOOLS_DIR.parent
DEFAULT_COLOSSEUM_PIN = TOOLS_DIR / "colosseum" / "colosseum.pin.json"
DEFAULT_COLOSSEUM_CLI = TOOLS_DIR / "bin" / ("colosseum-cli.exe" if sys.platform == "win32" else "colosseum-cli")
DEFAULT_BOOK = TOOLS_DIR / "books" / "UHO_Lichess_4852_v1.epd"

MINIMUM_AFFINITY_FASTCHESS_VERSION = (1, 7, 0)
MAX_HOST_BUSY_PERCENT_DEFAULT = 15.0

BUSY_PROCESS_PATTERNS = (
    "manta*",
    "rarog*",
    "fastchess*",
    "colosseum-cli*",
    "cutechess*",
    "stockfish*",
    "basilisk*",
    "reckless*",
    "zig*",
    "clang*",
    "cargo*",
    "rustc*",
    "pext-[0-9]*",
    "avx2-[0-9]*",
    "sse42-[0-9]*",
    "x86-64-[0-9]*",
    "base-[0-9]*",
)

BUILD_CONTRACT_RE = re.compile(
    r"^(?P<target>auto|base|sse42|avx2|pext|avx512|universal|arm64|native|portable)(?P<pgo>-pgo)?(?:-|$)"
)
UCI_OPTION_RE = re.compile(r"^\s*option\s+name\s+(?P<name>.+?)\s+type\s+(?P<type>\S+)(?P<tail>.*)$")
UCI_DEFAULT_RE = re.compile(r"(?:^|\s)default\s+(?P<value>\S+)")
UCI_MIN_RE = re.compile(r"(?:^|\s)min\s+(?P<value>-?\d+)")
UCI_MAX_RE = re.compile(r"(?:^|\s)max\s+(?P<value>-?\d+)")
UCI_ID_NAME_RE = re.compile(r"(?m)^\s*id\s+name\s+(?P<name>.+?)\s*$")
FASTCHESS_VERSION_RE = re.compile(r"(?P<major>\d+)\.(?P<minor>\d+)\.(?P<patch>\d+)")
SHA256_RE = re.compile(r"^[0-9a-fA-F]{64}$")


class HarnessError(RuntimeError):
    """Raised when a preflight, policy, provenance, or post-run guard fails."""


@dataclasses.dataclass(frozen=True)
class CpuCore:
    cpu: int
    efficiency_class: int = 0


@dataclasses.dataclass(frozen=True)
class UciOption:
    name: str
    type: str
    default: str | None = None
    min: int | None = None
    max: int | None = None
    raw: str = ""


@dataclasses.dataclass(frozen=True)
class HostIdleState:
    busy_percent: float | None
    busy_processes: list[str]
    reasons: list[str]
    waived: bool


@dataclasses.dataclass(frozen=True)
class ColosseumCliInfo:
    path: pathlib.Path
    sha256: str
    version: str
    pin: dict[str, Any]


@dataclasses.dataclass(frozen=True)
class ColosseumExit:
    kind: str
    verdict: str | None


@dataclasses.dataclass(frozen=True)
class ColosseumFaults:
    split: bool
    time_losses: int | None
    other: int


def game_end_profile() -> dict[str, Any]:
    return {
        "name": "natural-v1",
        "adjudicated": False,
        "description": "chess rules only: mate, stalemate, fifty-move, threefold, insufficient material",
    }


def game_end_args() -> list[str]:
    """Deliberately empty: zero adjudication (ADR-0071)."""
    return []


def normalize_option_name(name: str) -> str:
    return re.sub(r"\s+", " ", name).strip().lower()


def build_contract(flavor: str) -> str:
    match = BUILD_CONTRACT_RE.match(flavor)
    if not match:
        raise HarnessError(
            f"Unrecognized engine build flavor '{flavor}'; expected a valid Manta tier, optionally with PGO."
        )
    pgo = "-pgo" if match.group("pgo") else ""
    return f"{match.group('target')}{pgo}"


def file_sha256(path: pathlib.Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest().upper()


def write_json_atomic(path: pathlib.Path, value: Any, *, indent: int = 2) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    try:
        tmp.write_text(json.dumps(value, indent=indent) + "\n", encoding="utf-8")
        os.replace(tmp, path)
    finally:
        if tmp.exists():
            tmp.unlink(missing_ok=True)


def choose_seed(requested: int = 0) -> int:
    if requested != 0:
        return requested
    return random.SystemRandom().randint(1, 2**31 - 1)


# ─── CPU topology and affinity ───────────────────────────────────────────────

def _windows_physical_cpus() -> list[CpuCore]:
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    relation_processor_core = 0
    returned_length = ctypes.c_uint32(0)
    kernel32.GetLogicalProcessorInformationEx(
        relation_processor_core, None, ctypes.byref(returned_length)
    )
    if returned_length.value == 0:
        raise ctypes.WinError(ctypes.get_last_error())

    buf = (ctypes.c_ubyte * returned_length.value)()
    if not kernel32.GetLogicalProcessorInformationEx(
        relation_processor_core, buf, ctypes.byref(returned_length)
    ):
        raise ctypes.WinError(ctypes.get_last_error())

    raw = bytes(buf[: returned_length.value])
    ptr_size = ctypes.sizeof(ctypes.c_void_p)
    ga_size = ptr_size + 8
    offset = 0
    result: list[CpuCore] = []
    while offset < len(raw):
        relationship, size = struct.unpack_from("<II", raw, offset)
        if size <= 0 or offset + size > len(raw):
            raise HarnessError("Invalid Windows CPU-topology record.")
        if relationship == relation_processor_core:
            efficiency_class = raw[offset + 9]
            group_count = struct.unpack_from("<H", raw, offset + 30)[0]
            logical: list[int] = []
            for group_index in range(group_count):
                ga_offset = offset + 32 + group_index * ga_size
                mask = (
                    struct.unpack_from("<Q", raw, ga_offset)[0]
                    if ptr_size == 8
                    else struct.unpack_from("<I", raw, ga_offset)[0]
                )
                group = struct.unpack_from("<H", raw, ga_offset + ptr_size)[0]
                for bit in range(ptr_size * 8):
                    if mask & (1 << bit):
                        logical.append(group * 64 + bit)
            if not logical:
                raise HarnessError("A physical core has no logical processors.")
            result.append(CpuCore(cpu=min(logical), efficiency_class=efficiency_class))
        offset += size

    result.sort(key=lambda c: (-c.efficiency_class, c.cpu))
    return result


def get_physical_cpus() -> list[CpuCore]:
    if sys.platform == "win32":
        return _windows_physical_cpus()

    lscpu = shutil.which("lscpu")
    if lscpu:
        proc = subprocess.run([lscpu, "-p=CPU,CORE,SOCKET"], capture_output=True, text=True, check=False)
        if proc.returncode == 0:
            seen: set[tuple[str, str]] = set()
            cores: list[CpuCore] = []
            for line in proc.stdout.splitlines():
                if not line or line.startswith("#"):
                    continue
                parts = line.split(",")
                if len(parts) >= 3:
                    cpu, core, socket = parts[0], parts[1], parts[2]
                    key = (socket, core)
                    if key not in seen:
                        seen.add(key)
                        cores.append(CpuCore(cpu=int(cpu), efficiency_class=0))
            if cores:
                cores.sort(key=lambda c: c.cpu)
                return cores

    count = os.cpu_count() or 1
    return [CpuCore(cpu=i, efficiency_class=0) for i in range(count)]


def get_game_cpus() -> list[CpuCore]:
    """Physical cores excluding lowest-numbered CPU 0 (reserved for OS interrupts)."""
    cores = get_physical_cpus()
    if len(cores) <= 1:
        return cores
    ordered = sorted(cores, key=lambda c: c.cpu)
    return ordered[1:]


def resolve_concurrency(
    requested: int = 0,
    *,
    reserve_physical_cores: int = 2,
    threads_per_game: int = 1,
    allow_oversubscribe: bool = False,
) -> dict[str, Any]:
    if threads_per_game < 1:
        raise HarnessError(f"threads_per_game must be >= 1 (got {threads_per_game}).")
    physical = max(1, len(get_physical_cpus()))
    ceiling = (os.cpu_count() or physical) if allow_oversubscribe else max(1, len(get_game_cpus()))
    budget_base = ceiling if allow_oversubscribe else physical
    budget = max(1, budget_base - reserve_physical_cores)
    recommended = max(1, budget // threads_per_game)
    resolved = requested if requested > 0 else recommended
    needed = resolved * threads_per_game
    if needed > ceiling:
        kind = "logical processors" if allow_oversubscribe else "game cores (physical cores except CPU 0)"
        raise HarnessError(
            f"Concurrency {resolved} x Threads {threads_per_game} = {needed}, "
            f"which exceeds the detected {ceiling} {kind}."
        )
    return {
        "concurrency": int(resolved),
        "physical_cores": int(physical),
        "cores_used": int(needed),
        "threads_per_game": int(threads_per_game),
        "auto_selected": requested <= 0,
    }


def get_affinity_cpu_list(concurrency: int, threads_per_game: int = 1) -> str:
    cores = get_game_cpus()
    needed = concurrency * threads_per_game
    if needed > len(cores):
        raise HarnessError(
            f"Concurrency {concurrency} x Threads {threads_per_game} = {needed} exceeds "
            f"{len(cores)} game cores (physical cores except CPU 0)."
        )
    return ",".join(str(c.cpu) for c in cores[:needed])


# ─── Idle-host guard ─────────────────────────────────────────────────────────

def _windows_list_processes() -> list[tuple[str, int]]:
    class PROCESSENTRY32W(ctypes.Structure):
        _fields_ = [
            ("dwSize", ctypes.c_uint32),
            ("cntUsage", ctypes.c_uint32),
            ("th32ProcessID", ctypes.c_uint32),
            ("th32DefaultHeapID", ctypes.c_void_p),
            ("th32ModuleID", ctypes.c_uint32),
            ("cntThreads", ctypes.c_uint32),
            ("th32ParentProcessID", ctypes.c_uint32),
            ("pcPriClassBase", ctypes.c_int32),
            ("dwFlags", ctypes.c_uint32),
            ("szExeFile", ctypes.c_wchar * 260),
        ]

    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    snap = kernel32.CreateToolhelp32Snapshot(0x2, 0)
    invalid_handle = ctypes.c_void_p(-1).value
    if not snap or snap == invalid_handle:
        return []
    result: list[tuple[str, int]] = []
    try:
        entry = PROCESSENTRY32W()
        entry.dwSize = ctypes.sizeof(PROCESSENTRY32W)
        if kernel32.Process32FirstW(snap, ctypes.byref(entry)):
            while True:
                exe = entry.szExeFile
                stem = exe[:-4] if exe.lower().endswith(".exe") else exe
                result.append((stem, int(entry.th32ProcessID)))
                if not kernel32.Process32NextW(snap, ctypes.byref(entry)):
                    break
    finally:
        kernel32.CloseHandle(snap)
    return result


def _linux_list_processes(proc_root: pathlib.Path = pathlib.Path("/proc")) -> list[tuple[str, int]]:
    if not proc_root.is_dir():
        return []
    result: list[tuple[str, int]] = []
    for entry in proc_root.iterdir():
        if not entry.name.isdigit():
            continue
        try:
            name = (entry / "comm").read_text(encoding="utf-8", errors="replace").strip()
        except OSError:
            continue
        result.append((name, int(entry.name)))
    return result


def get_busy_processes(patterns: tuple[str, ...] = BUSY_PROCESS_PATTERNS) -> list[str]:
    self_pid = os.getpid()
    procs = _windows_list_processes() if sys.platform == "win32" else _linux_list_processes()
    busy: list[str] = []
    for name, pid in procs:
        if pid == self_pid:
            continue
        lower = name.lower()
        if any(fnmatch.fnmatch(lower, pat) for pat in patterns):
            busy.append(f"{name}:{pid}")
    return sorted(busy)


def _windows_host_busy_percent(window_seconds: float, settle_seconds: float) -> float | None:
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.GetCurrentProcess.restype = ctypes.c_void_p
    proc_handle = kernel32.GetCurrentProcess()

    def sample() -> tuple[float, float, float] | None:
        idle = ctypes.c_uint64(0)
        kernel = ctypes.c_uint64(0)
        user = ctypes.c_uint64(0)
        if not kernel32.GetSystemTimes(ctypes.byref(idle), ctypes.byref(kernel), ctypes.byref(user)):
            return None
        c = ctypes.c_uint64(0)
        e = ctypes.c_uint64(0)
        pk = ctypes.c_uint64(0)
        pu = ctypes.c_uint64(0)
        self_ticks = 0.0
        if kernel32.GetProcessTimes(
            ctypes.c_void_p(proc_handle),
            ctypes.byref(c),
            ctypes.byref(e),
            ctypes.byref(pk),
            ctypes.byref(pu),
        ):
            self_ticks = float(pk.value + pu.value)
        return float(idle.value), float(kernel.value + user.value), self_ticks

    if settle_seconds > 0:
        time.sleep(settle_seconds)
    first = sample()
    if window_seconds > 0:
        time.sleep(window_seconds)
    second = sample()
    if first is None or second is None:
        return None
    total = second[1] - first[1]
    if total <= 0:
        return None
    busy = 100.0 * (1.0 - (second[0] - first[0]) / total)
    self_share = 100.0 * (second[2] - first[2]) / total
    return max(0.0, busy - self_share)


def _linux_host_busy_percent(window_seconds: float, settle_seconds: float) -> float | None:
    stat_path = pathlib.Path("/proc/stat")
    if not stat_path.is_file():
        return None

    def sample() -> tuple[int, int] | None:
        for line in stat_path.read_text(encoding="utf-8", errors="replace").splitlines():
            if line.startswith("cpu "):
                parts = [int(x) for x in line.split()[1:]]
                idle = parts[3] + (parts[4] if len(parts) > 4 else 0)
                return idle, sum(parts)
        return None

    if settle_seconds > 0:
        time.sleep(settle_seconds)
    first = sample()
    if window_seconds > 0:
        time.sleep(window_seconds)
    second = sample()
    if first is None or second is None:
        return None
    total = second[1] - first[1]
    if total <= 0:
        return None
    return max(0.0, 100.0 * (1.0 - (second[0] - first[0]) / total))


def get_host_busy_percent(window_seconds: float = 2.0, settle_seconds: float = 1.0) -> float | None:
    if sys.platform == "win32":
        return _windows_host_busy_percent(window_seconds, settle_seconds)
    if sys.platform.startswith("linux"):
        return _linux_host_busy_percent(window_seconds, settle_seconds)
    return None


def assert_host_idle(
    *,
    max_busy_percent: float = MAX_HOST_BUSY_PERCENT_DEFAULT,
    allow_busy: bool = False,
    quiet: bool = False,
    window_seconds: float = 2.0,
    settle_seconds: float = 1.0,
) -> HostIdleState:
    busy = get_busy_processes()
    percent = get_host_busy_percent(window_seconds=window_seconds, settle_seconds=settle_seconds)
    reasons: list[str] = []
    if busy:
        reasons.append("engine, harness or build processes are running: " + ", ".join(busy))
    if percent is not None and percent > max_busy_percent:
        reasons.append(f"host CPU is {percent:.0f}%, over the {max_busy_percent:.0f}% ceiling")

    state = HostIdleState(
        busy_percent=None if percent is None else round(percent, 1),
        busy_processes=busy,
        reasons=reasons,
        waived=bool(allow_busy and reasons),
    )
    if not reasons:
        if not quiet:
            cpu_str = "CPU unreadable" if percent is None else f"{percent:.0f}% CPU"
            print(f"  Host idle: {cpu_str} (no engine, harness or build process)")
        return state
    if allow_busy:
        print(
            "WARNING: HOST NOT IDLE and check waived: " + "; ".join(reasons)
            + ". The result carries this in its manifest and is not comparable with an idle-host run.",
            file=sys.stderr,
        )
        return state
    raise HarnessError(
        "HOST NOT IDLE - " + "; ".join(reasons) + ".\n"
        "A timed game measures the host as much as the engine. Stop the other work and "
        "re-run, or pass --allow-busy-host and say why in the registration."
    )


# ─── UCI engine discovery & bench ────────────────────────────────────────────

def get_engine_uci_text(path: pathlib.Path, *, timeout_seconds: float = 15.0) -> str:
    if not path.is_file():
        raise HarnessError(f"Engine not found: {path}")
    full = path.resolve()
    proc = subprocess.run(
        [str(full)],
        input="uci\nquit\n",
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        cwd=str(full.parent),
        timeout=timeout_seconds,
        check=False,
    )
    if proc.returncode != 0:
        raise HarnessError(f"Engine '{path}' exited {proc.returncode} during UCI discovery: {proc.stderr.strip()}")
    if not re.search(r"(?m)^\s*uciok\s*$", proc.stdout):
        raise HarnessError(f"Engine '{path}' did not emit 'uciok'; it is not a working UCI engine.")
    return proc.stdout


def get_engine_id_name(path: pathlib.Path, *, timeout_seconds: float = 15.0) -> str:
    text = get_engine_uci_text(path, timeout_seconds=timeout_seconds)
    match = UCI_ID_NAME_RE.search(text)
    if not match:
        raise HarnessError(f"Engine '{path}' gave no 'id name' in its answer to 'uci'.")
    return match.group("name").strip()


def parse_uci_options(text: str) -> list[UciOption]:
    options: list[UciOption] = []
    for line in text.splitlines():
        match = UCI_OPTION_RE.match(line)
        if not match:
            continue
        tail = match.group("tail")
        default_m = UCI_DEFAULT_RE.search(tail)
        min_m = UCI_MIN_RE.search(tail)
        max_m = UCI_MAX_RE.search(tail)
        options.append(
            UciOption(
                name=match.group("name").strip(),
                type=match.group("type"),
                default=default_m.group("value") if default_m else None,
                min=int(min_m.group("value")) if min_m else None,
                max=int(max_m.group("value")) if max_m else None,
                raw=line.strip(),
            )
        )
    return options


def get_engine_uci_options(path: pathlib.Path, *, timeout_seconds: float = 15.0) -> list[UciOption]:
    return parse_uci_options(get_engine_uci_text(path, timeout_seconds=timeout_seconds))


def assert_advertised_options(advertised: list[UciOption], wanted: list[str], label: str) -> None:
    if not wanted:
        return
    have = {normalize_option_name(opt.name) for opt in advertised}
    missing = [
        item.split("=", 1)[0].strip()
        for item in wanted
        if item.strip() and normalize_option_name(item.split("=", 1)[0]) not in have
    ]
    if missing:
        raise HarnessError(
            f"{label} does not advertise: {', '.join(missing)}. Rebuild it before measuring; "
            "the runner would otherwise play the match at default values."
        )


def parse_manta_bench_lines(lines: list[str], *, context: str = "bench") -> dict[str, Any]:
    """Parse stdout lines emitted by Manta's `bench <depth> <repeats>` command."""
    summary: dict[str, str] = {}
    runs: list[dict[str, int]] = []
    run_re = re.compile(r"^run\s+(\d+)/(\d+)\s+nodes\s+(\d+)\s+time\s+(\d+)ms\s+nps\s+(\d+)")
    for raw in lines:
        stripped = raw.rstrip("\r\n")
        m_run = run_re.match(stripped)
        if m_run:
            runs.append(
                {
                    "run": int(m_run.group(1)),
                    "nodes": int(m_run.group(3)),
                    "ms": int(m_run.group(4)),
                    "nps": int(m_run.group(5)),
                }
            )
        elif stripped.startswith("Nodes searched"):
            summary["nodes"] = stripped
        elif stripped.startswith("Geomean EBF"):
            summary["ebf"] = stripped
        elif stripped.startswith("Total time (ms)"):
            summary["time"] = stripped
        elif stripped.startswith("Nodes/second"):
            summary["nps"] = stripped
    if "nodes" not in summary or "nps" not in summary:
        raise HarnessError(f"Incomplete bench summary from {context}.")

    def _first_token(line: str) -> str:
        rhs = line.split(":", 1)[-1].strip()
        parts = rhs.split()
        if not parts:
            raise HarnessError(f"Malformed bench summary line from {context}: {line!r}")
        return parts[0]

    nodes = int(_first_token(summary["nodes"]))
    time_ms = int(_first_token(summary["time"])) if "time" in summary else 0
    nps_val = int(_first_token(summary["nps"]))
    ebf_val = float(_first_token(summary["ebf"])) if "ebf" in summary else None
    if not runs:
        runs = [{"run": 1, "nodes": nodes, "ms": time_ms, "nps": nps_val}]
    return {
        "nodes": nodes,
        "time_ms": time_ms,
        "nps": nps_val,
        "ebf": ebf_val,
        "runs": runs,
        "summary_line": "; ".join(summary[k] for k in ("nodes", "ebf", "time", "nps") if k in summary),
        "raw_lines": [raw.rstrip("\r\n") for raw in lines],
    }


def run_manta_bench(
    binary_path: pathlib.Path,
    depth: int = 13,
    repeats: int = 1,
    *,
    options: list[tuple[str, str]] = (),
    timeout_seconds: float = 600.0,
) -> dict[str, Any]:
    """Run `bench <depth> <repeats>` keeping stdin open until `Nodes/second` arrives."""
    full = binary_path.resolve()
    proc = subprocess.Popen(
        [str(full)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
        cwd=str(full.parent),
        bufsize=1,
    )
    assert proc.stdin is not None and proc.stdout is not None
    lines: list[str] = []
    deadline = time.monotonic() + timeout_seconds
    try:
        if options:
            proc.stdin.write("uci\n")
            proc.stdin.flush()
            while True:
                if time.monotonic() > deadline:
                    raise HarnessError(f"Timed out waiting for uciok from {binary_path}")
                line = proc.stdout.readline()
                if not line:
                    raise HarnessError(f"{binary_path} exited before uciok")
                if line.strip() == "uciok":
                    break
            for name, val in options:
                proc.stdin.write(f"setoption name {name} value {val}\n")
        proc.stdin.write(f"bench {depth} {repeats}\n")
        proc.stdin.flush()
        while time.monotonic() < deadline:
            line = proc.stdout.readline()
            if not line:
                break
            stripped = line.rstrip("\r\n")
            lines.append(stripped)
            if stripped.startswith("Nodes/second"):
                proc.stdin.write("quit\n")
                proc.stdin.flush()
                proc.stdin.close()
                proc.wait(timeout=15)
                break
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()

    return parse_manta_bench_lines(lines, context=f"{binary_path} at depth {depth}")


# ─── Sidecar provenance & arm equality ───────────────────────────────────────

def assert_engine_provenance(
    path: pathlib.Path,
    label: str,
    *,
    kind: str = "gate",
    require_manifest: bool = False,
    require_binary_hash: bool = False,
    allow_dirty_tree: bool = False,
    expect_revision: str = "",
) -> dict[str, Any] | None:
    if kind not in ("gate", "tune"):
        raise HarnessError(f"Unknown engine kind '{kind}'; expected 'gate' or 'tune'.")
    manifest_path = path.with_suffix(".json")
    if not manifest_path.is_file():
        if require_manifest:
            raise HarnessError(f"Missing engine manifest: {manifest_path}. Rebuild with tools/build_test.ps1.")
        print(f"NOTE: no manifest next to {path.name} — result will lack provenance for {label}.", file=sys.stderr)
        return None

    manifest = json.loads(manifest_path.read_text(encoding="utf-8-sig"))
    if manifest.get("engine") and manifest["engine"] != path.name:
        raise HarnessError(f"Manifest for {label} names '{manifest['engine']}', not the selected binary '{path.name}'.")
    if manifest.get("binary_sha256"):
        actual = file_sha256(path)
        expected = str(manifest["binary_sha256"]).upper()
        if actual != expected:
            raise HarnessError(
                f"PROVENANCE MISMATCH - sidecar does not describe the selected binary.\n"
                f"  Engine:  {label}\n  Actual:  {actual}\n  Sidecar: {expected}\n"
                "Rebuild with tools/build_test.ps1."
            )
    elif require_binary_hash:
        raise HarnessError(f"Manifest for {label} is not bound to a binary SHA-256; rebuild with tools/build_test.ps1.")

    if manifest.get("verification") and manifest["verification"] != "bench":
        raise HarnessError(f"Manifest for {label} records '{manifest['verification']}', not bench verification.")
    flavor = str(manifest.get("flavor") or "")
    is_tune = bool(manifest.get("tune")) or flavor.endswith("-tune") or "-tune-" in flavor
    if kind == "gate" and is_tune:
        raise HarnessError(f"Manifest for {label} is a tune build ('{flavor}'); rebuild a gate binary.")
    if kind == "tune" and not is_tune:
        raise HarnessError(f"A tune requires a tune build manifest; {label}'s flavor is '{flavor}'.")

    if manifest.get("git_dirty") and not allow_dirty_tree:
        raise HarnessError(
            f"DIRTY TREE - {label} was built from uncommitted changes at {manifest.get('git_sha')}, "
            "so this result cannot be reproduced from git alone.\n"
            "Commit the change and rebuild, or pass --allow-dirty-tree and say why in the registration."
        )
    if manifest.get("git_dirty"):
        print(f"WARNING: {label} was built from a DIRTY tree and --allow-dirty-tree was passed.", file=sys.stderr)

    git_sha = str(manifest.get("git_sha") or "")
    if git_sha and expect_revision and not git_sha.startswith(expect_revision):
        raise HarnessError(
            f"WRONG REVISION - {label} was built at {git_sha}, not the expected {expect_revision}.\n"
            "A gate that measures a different revision than the one it registers is not evidence for that revision."
        )
    return manifest


def manifest_compiler(manifest: dict[str, Any]) -> str:
    return str(manifest.get("zig") or manifest.get("rustc") or "")


def assert_engine_arm_equality(
    manifests: dict[str, dict[str, Any] | None],
    label_a: str,
    label_b: str,
    *,
    quiet: bool = False,
) -> None:
    for label in (label_a, label_b):
        if manifests.get(label) is None:
            print(
                f"WARNING: No manifest for {label} - compiler equality NOT checkable.",
                file=sys.stderr,
            )
            return
    m_a = manifests[label_a]
    m_b = manifests[label_b]
    assert m_a is not None and m_b is not None

    flavor_a = str(m_a.get("flavor") or "")
    flavor_b = str(m_b.get("flavor") or "")
    if flavor_a and flavor_b:
        contract_a = build_contract(flavor_a)
        contract_b = build_contract(flavor_b)
        if contract_a != contract_b:
            raise HarnessError(
                f"BUILD FLAVOR MISMATCH - both sides must use the same target/PGO contract.\n"
                f"  {label_a} : {flavor_a} ({contract_a})\n"
                f"  {label_b} : {flavor_b} ({contract_b})"
            )
        if not quiet:
            print(f"  Build flavor equality OK: {contract_a}")

    comp_a = manifest_compiler(m_a)
    comp_b = manifest_compiler(m_b)
    if comp_a != comp_b:
        raise HarnessError(
            f"COMPILER MISMATCH - this match would measure the compiler, not the change.\n"
            f"  {label_a} : {comp_a}\n  {label_b} : {comp_b}\n"
            "Rebuild BOTH engines with the pinned Zig toolchain, then re-run."
        )
    if not quiet:
        print(f"  Compiler equality OK: {comp_a}")


# ─── SPSA surface guard ──────────────────────────────────────────────────────

def assert_tune_surface(
    advertised: list[UciOption],
    surface: dict[str, Any],
    iterations: int,
    label: str,
    *,
    fixed: dict[str, Any] | None = None,
    gamma: float = 0.102,
    rule7c: bool = False,
) -> list[str]:
    by_norm = {normalize_option_name(opt.name): opt for opt in advertised}
    tuned = list(surface.keys())
    if not tuned:
        raise HarnessError(f"{label}'s surface declares no parameters.")

    missing = [name for name in tuned if normalize_option_name(name) not in by_norm]
    if missing:
        raise HarnessError(
            f"{label} does not advertise: {', '.join(missing)}. "
            "SPSA cannot tune an option the selected binary does not expose."
        )

    for name, spec in surface.items():
        decl = by_norm[normalize_option_name(name)]
        if decl.type != "spin":
            raise HarnessError(f"{name} is advertised as '{decl.type}', not a spin option.")
        value = int(spec["value"])
        minimum = int(spec["min_value"])
        maximum = int(spec["max_value"])
        step = float(spec["step"])
        decl_default = int(decl.default) if decl.default is not None else None
        if (
            value != decl_default
            or decl.min is None
            or decl.max is None
            or minimum < decl.min
            or maximum > decl.max
            or minimum >= maximum
            or value < minimum
            or value > maximum
            or step <= 0
        ):
            raise HarnessError(
                f"Invalid SPSA declaration for {name}: config value={value} range=[{minimum},{maximum}] "
                f"step={step}; engine default={decl.default} range=[{decl.min},{decl.max}]."
            )
        steps = 1.0
        if rule7c:
            room = min(value - minimum, maximum - value) / step
            steps = min(2.0, max(1.0, room))
        end_perturbation = steps * step / (iterations**gamma)
        if end_perturbation < 0.5:
            raise HarnessError(
                f"{name} perturbation rounds to zero before iteration {iterations} (end={end_perturbation:.4f})."
            )

    if fixed:
        for opt_name in fixed:
            if normalize_option_name(opt_name) not in by_norm:
                raise HarnessError(f"{label} does not advertise fixed option '{opt_name}'.")
    return tuned


# ─── Colosseum CLI pin, status, exit codes, faults, formatting ───────────────

def load_colosseum_pin(pin_path: pathlib.Path = DEFAULT_COLOSSEUM_PIN) -> dict[str, Any]:
    if not pin_path.is_file():
        raise HarnessError(f"Colosseum pin not found: {pin_path}")
    pin = json.loads(pin_path.read_text(encoding="utf-8"))
    for field in ("revision", "sha256"):
        if not pin.get(field):
            raise HarnessError(f"{pin_path} declares no '{field}'.")
    if not SHA256_RE.fullmatch(str(pin["sha256"])):
        raise HarnessError(f"{pin_path} declares a malformed SHA-256: '{pin['sha256']}'.")
    return pin


def assert_colosseum_cli(
    path: pathlib.Path = DEFAULT_COLOSSEUM_CLI,
    pin_path: pathlib.Path = DEFAULT_COLOSSEUM_PIN,
    *,
    quiet: bool = False,
) -> ColosseumCliInfo:
    pin = load_colosseum_pin(pin_path)
    if not path.is_file():
        raise HarnessError(
            f"Colosseum CLI not found at '{path}'. Run `python tools/setup_tools.py` to stage "
            f"the build pinned at {pin['revision']}."
        )
    full = path.resolve()
    sha = file_sha256(full)
    expected_sha = str(pin["sha256"]).upper()
    if sha != expected_sha:
        raise HarnessError(
            f"COLOSSEUM PIN MISMATCH - the staged runner is not the pinned build.\n"
            f"  Staged: {sha}\n  Pinned: {expected_sha}  (revision {pin['revision']})\n"
            f"Re-stage with `python tools/setup_tools.py`, or update {pin_path} deliberately."
        )
    proc = subprocess.run([str(full), "--version"], capture_output=True, text=True, check=False, timeout=15)
    version = (proc.stdout or proc.stderr).splitlines()[0].strip() if (proc.stdout or proc.stderr) else ""
    if pin.get("version") and version != pin["version"]:
        raise HarnessError(f"Colosseum CLI reports '{version}' but {pin_path} pins '{pin['version']}'.")
    if not quiet:
        print(f"  Runner pinned OK: {version}, {sha[:8]}... at {pin['revision'][:7]}")
    return ColosseumCliInfo(path=full, sha256=sha, version=version, pin=pin)


def get_colosseum_run_status(cli_path: pathlib.Path, run_dir: pathlib.Path) -> dict[str, Any]:
    proc = subprocess.run(
        [str(cli_path), "status", str(run_dir), "--json"],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
        timeout=30,
    )
    if proc.returncode != 0:
        raise HarnessError(
            f"colosseum-cli status exited {proc.returncode} on {run_dir}; a run that cannot be read is not accepted."
        )
    try:
        return json.loads(proc.stdout)
    except ValueError as exc:
        raise HarnessError(f"colosseum-cli status on {run_dir} did not return JSON: {proc.stdout[:200]}") from exc


def resolve_colosseum_exit(mode: str, exit_code: int) -> ColosseumExit:
    if mode == "sprt":
        outcomes = {0: "H1 accepted", 1: "H0 accepted", 4: "cap reached, inconclusive"}
    elif mode == "calibrate":
        outcomes = {0: "pass", 1: "fail", 4: "inconclusive"}
    else:
        outcomes = {0: "completed"}
    if exit_code in outcomes:
        return ColosseumExit(kind="outcome", verdict=outcomes[exit_code])
    invalid = 5 if mode in ("sprt", "calibrate", "spsa") else 1
    if exit_code == invalid:
        return ColosseumExit(kind="invalid", verdict=None)
    if exit_code == 6:
        return ColosseumExit(kind="cancelled", verdict=None)
    if exit_code == 2:
        return ColosseumExit(kind="refused", verdict=None)
    return ColosseumExit(kind="error", verdict=None)


def get_colosseum_run_faults(status: dict[str, Any]) -> ColosseumFaults:
    checkpoint = status.get("durable", {}).get("checkpoint")
    if checkpoint is None:
        raise HarnessError(
            "FAULT COUNTERS UNREADABLE - the run's status carries no checkpoint, so its faults are unknown."
        )
    faults = checkpoint.get("faults")
    if faults is not None:
        for name in ("engine_a", "engine_b", "time_losses_a", "time_losses_b", "infrastructure"):
            if faults.get(name) is None:
                raise HarnessError(f"FAULT COUNTERS UNREADABLE - the checkpoint's faults lack '{name}'.")
        time_losses = int(faults["time_losses_a"]) + int(faults["time_losses_b"])
        other = (
            (int(faults["engine_a"]) - int(faults["time_losses_a"]))
            + (int(faults["engine_b"]) - int(faults["time_losses_b"]))
            + int(faults["infrastructure"])
        )
        return ColosseumFaults(split=True, time_losses=time_losses, other=other)
    engine_faults = checkpoint.get("engine_faults")
    if engine_faults is not None:
        return ColosseumFaults(split=False, time_losses=None, other=int(engine_faults))
    raise HarnessError("FAULT COUNTERS UNREADABLE - checkpoint carries neither per-side faults nor engine_faults.")


def assert_colosseum_run_faults(
    status: dict[str, Any],
    scored_games: int,
    time_loss_rate_ceiling: float = 0.5,
    run_dir: pathlib.Path | str = "",
) -> ColosseumFaults:
    faults = get_colosseum_run_faults(status)
    if not faults.split:
        if faults.other > 0:
            raise HarnessError(
                f"The run recorded {faults.other} engine fault(s) and this runner mode does not "
                f"separate time losses from crashes, illegal moves or dropped engines. See {run_dir}."
            )
        return faults
    if faults.other > 0:
        raise HarnessError(
            f"The run recorded {faults.other} non-time engine fault(s) - a crash, an illegal move or a "
            f"dropped engine is never normal on this harness. The result is invalid. See {run_dir}."
        )
    assert faults.time_losses is not None
    if faults.time_losses > 0:
        if scored_games <= 0:
            raise HarnessError(f"The run recorded {faults.time_losses} time loss(es) and no scored game. See {run_dir}.")
        rate = 100.0 * faults.time_losses / scored_games
        if rate > time_loss_rate_ceiling:
            raise HarnessError(
                f"Time-loss rate {rate:.3f}% ({faults.time_losses}/{scored_games}) exceeds the "
                f"{time_loss_rate_ceiling}% ceiling; the run is invalid. See {run_dir}."
            )
        print(
            f"  Time losses: {faults.time_losses}/{scored_games} = {rate:.3f}% "
            f"(under the {time_loss_rate_ceiling}% ceiling; recorded, not fatal)",
            file=sys.stderr,
        )
    return faults


def format_colosseum_results(record: dict[str, Any]) -> list[str]:
    results = record.get("results")
    if not results:
        return [f"results:          not in this run record (schema {record.get('schema_version')})"]
    lines: list[str] = []

    def side(s: dict[str, Any]) -> str:
        return f"{s['wins']} W / {s['draws']} D / {s['losses']} L of {s['games']} ({100.0 * float(s['score']):.1f}%)"

    for eng in results.get("by_colour") or []:
        if eng:
            lines.append(
                f"by_colour:        {eng['engine']}: White {side(eng['as_white'])}; Black {side(eng['as_black'])}"
            )
    terms = results.get("terminations", {}).get("overall") if results.get("terminations") else None
    if terms is not None:
        text = ", ".join(f"{k} {v}" for k, v in terms.items()) if terms else "none"
        lines.append(f"terminations:     {text}")
    faults = results.get("faults")
    if faults:
        losses = [f"{item['engine']} {item['games']}" for item in faults.get("time_losses") or []]
        lines.append(f"time_losses:      {', '.join(losses) if losses else 'none'}")
        groups = [
            f"{g['engine']} {g['kind']} in {g['phase']}, {g['termination']}, scored {g['scored_as']}: {g['games']}"
            for g in faults.get("faults") or []
        ]
        lines.append(f"engine_faults:    {'; '.join(groups) if groups else 'none'}")
        lines.append(f"infra_faults:     {faults.get('infrastructure_faults', 0)}")
    telemetry = results.get("telemetry") or {}
    for eng in telemetry.get("engines") or []:
        if not eng:
            continue
        parts: list[str] = []
        if eng.get("depth", {}).get("status") == "available":
            parts.append(f"depth {eng['depth']['mean']:.2f} mean")
        if eng.get("non_mate_depth", {}).get("status") == "available":
            parts.append(
                f"non-mate depth {eng['non_mate_depth']['mean']:.2f} over {eng['non_mate_depth']['samples']} moves"
            )
        if eng.get("nodes", {}).get("status") == "available":
            parts.append(f"{eng['nodes']['mean']:.0f} nodes a move")
        if eng.get("elapsed_seconds", {}).get("status") == "available":
            parts.append(f"{1000.0 * float(eng['elapsed_seconds']['mean']):.1f} ms a move")
        if eng.get("nodes_per_second") is not None:
            parts.append(f"{eng['nodes_per_second']:.0f} nps")
        lines.append(f"search:           {eng['engine']}: {eng.get('annotated_moves', 0)} moves; {'; '.join(parts)}")
        hold = eng.get("harness_overhead_ms")
        if hold and hold.get("status") == "available":
            lines.append(
                f"harness_hold_ms:  {eng['engine']}: p50 {hold['p50']}, p99 {hold['p99']}, "
                f"p999 {hold['p999']}, max {hold['max']}; {hold['over_margin']} of "
                f"{hold['moves_with_margin']} moves over the margin"
            )
    tournament = results.get("tournament")
    if tournament:
        for pair in tournament.get("pairs") or []:
            ptnml = f"; ptnml [{', '.join(str(x) for x in pair['pentanomial'])}]" if pair.get("pentanomial") else ""
            lines.append(
                f"pair:             {pair['engine']} vs {pair['opponent']}: "
                f"{pair['wins']} W / {pair['draws']} D / {pair['losses']} L of {pair['games']}, "
                f"Elo {pair['elo']:.1f} [{pair['elo_lower']:.1f}, {pair['elo_upper']:.1f}]{ptnml}"
            )
        for row in tournament.get("standings") or []:
            rating = f"{row['rating']:.1f} fixed" if row.get("fixed") else f"{row['rating']:.1f} +/- {row['error_95']:.1f}"
            lines.append(f"standing:         {row['rank']}. {row['name']} {rating}, {row['games']} games")
    if results.get("analysis_unavailable"):
        lines.append(f"results_note:     {results['analysis_unavailable']}")
    return lines


def format_colosseum_rail_warnings(warnings: list[dict[str, Any]] | None) -> str:
    items = [w for w in (warnings or []) if w]
    if not items:
        return "rail_warnings:    none"
    described = []
    for w in items:
        ends = []
        if w.get("clamped_at_min"):
            ends.append(f"min {w['min']}")
        if w.get("clamped_at_max"):
            ends.append(f"max {w['max']}")
        described.append(f"{w['name']} seed {w['seed']} c_0 {float(w['c0']):.3f} -> {' and '.join(ends)}")
    return "rail_warnings:    " + "; ".join(described)


def format_colosseum_clamp_warnings(result: dict[str, Any] | None) -> str:
    if not result or not result.get("tune_audit") or int(result.get("schema_version", 0)) < 4:
        schema = result.get("schema_version") if result else "none"
        return f"arm_clamps:       not recorded (result schema {schema})"
    clamped = [
        f"{w['name']} at min on {w['clamped_at_min']}, at max on {w['clamped_at_max']} "
        f"of {w['completed_iterations']} iterations"
        for w in result["tune_audit"].get("warnings") or []
        if w.get("kind") == "arms-clamped-at-range-end"
    ]
    return "arm_clamps:       " + ("; ".join(clamped) if clamped else "none")


# ─── Backup fastchess guards ─────────────────────────────────────────────────

def get_fastchess_version(path: pathlib.Path) -> tuple[str, tuple[int, int, int]]:
    if not path.is_file():
        raise HarnessError(f"fastchess not found: {path}")
    proc = subprocess.run([str(path), "--version"], capture_output=True, text=True, check=False, timeout=15)
    line = (proc.stdout or proc.stderr).splitlines()[0].strip() if (proc.stdout or proc.stderr) else ""
    if not line:
        raise HarnessError(f"Could not query fastchess version at '{path}'.")
    match = FASTCHESS_VERSION_RE.search(line)
    if not match:
        raise HarnessError(f"Unrecognized fastchess version string: '{line}'.")
    ver = (int(match.group("major")), int(match.group("minor")), int(match.group("patch")))
    return line, ver


def assert_affinity_fastchess(path: pathlib.Path) -> tuple[str, tuple[int, int, int]]:
    text, version = get_fastchess_version(path)
    if sys.platform == "win32" and version < MINIMUM_AFFINITY_FASTCHESS_VERSION:
        raise HarnessError(
            f"fastchess {'.'.join(map(str, version))} is too old for reliable Windows affinity "
            f"(need >= 1.7.0). Found: {text}"
        )
    return text, version


def assert_no_fastchess_anomaly(log_path: pathlib.Path, *, timeout_rate_ceiling: float = 0.5) -> None:
    if not log_path.is_file():
        raise HarnessError(f"Match log not found: {log_path}")
    text = log_path.read_text(encoding="utf-8", errors="replace")
    if re.search(r"(?i)(crashed:\s*[1-9]|disconnect|illegal move|protocol error)", text):
        raise HarnessError(f"Match contained a crash/illegal-move/disconnect/protocol anomaly. See '{log_path}'.")
    if re.search(r"(?i)(failed to set cpu affinity|no cores available)", text):
        raise HarnessError(f"fastchess reported an affinity failure. See '{log_path}'.")
    forfeits = len(re.findall(r"(?i)loses on time", text))
    games = len(re.findall(r"(?m)^Finished game \d", text))
    if games <= 0:
        if forfeits > 0:
            raise HarnessError(f"Match log records {forfeits} time forfeit(s) but no finished games. See '{log_path}'.")
        return
    rate = 100.0 * forfeits / games
    if rate > timeout_rate_ceiling:
        raise HarnessError(
            f"Time-forfeit rate {rate:.3f}% ({forfeits}/{games}) exceeds the {timeout_rate_ceiling}% ceiling. See '{log_path}'."
        )
