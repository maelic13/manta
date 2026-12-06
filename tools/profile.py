#!/usr/bin/env python3
"""User-mode inline-attributing hotspot profiler for Manta (no admin/ETW needed).

Portable Python port of Basilisk's `tools/profile.ps1`: on Windows x64, samples
engine thread instruction pointers (RIP) via `SuspendThread`/`GetThreadContext`
at 1 ms cadence, writes `samples.json` (`manta-profile-samples-v1`), and
attributes every address through full inline chains using `llvm-symbolizer`
(`tools/diag/profile_regions.py`).

Build with `-Dprofile-symbols=true` so line/inline debug symbols are kept
(`zig-out/bin/manta.pdb` on Windows, or DWARF on Linux; never copied to `dist/`):

    zig build -Dtier=native -Dprofile-symbols=true
    python tools/profile.py --engine zig-out/bin/manta.exe --out local/tools/results/profile-head
    python tools/profile.py --engine zig-out/bin/manta.exe --depth 13 --repeats 2 --out local/tools/results/p1
"""

from __future__ import annotations

import argparse
import collections
import ctypes
import datetime
import json
import pathlib
import struct
import subprocess
import sys
import threading
import time

TOOLS_DIR = pathlib.Path(__file__).resolve().parent
REPO_ROOT = TOOLS_DIR.parent
sys.path.insert(0, str(TOOLS_DIR))
import harness_common as hc  # noqa: E402


def preferred_image_base_pe(path: pathlib.Path) -> int:
    data = path.read_bytes()
    if len(data) < 0x40 or data[:2] != b"MZ":
        raise hc.HarnessError(f"{path} is not a PE image.")
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    magic = struct.unpack_from("<H", data, pe + 24)[0]
    if magic != 0x20B:
        raise hc.HarnessError(f"{path} is not a PE32+ (x64) image (magic {magic:#x}).")
    return struct.unpack_from("<Q", data, pe + 24 + 24)[0]


class WindowsRipSampler:
    """User-mode Windows x64 RIP sampler using Win32 Thread Context APIs."""

    THREAD_SUSPEND_RESUME = 0x0002
    THREAD_GET_CONTEXT = 0x0008
    THREAD_QUERY_INFORMATION = 0x0040
    THREAD_ACCESS = THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION
    PROCESS_QUERY_INFORMATION = 0x0400
    PROCESS_VM_READ = 0x0010
    PROCESS_SET_INFORMATION = 0x0200
    STILL_ACTIVE = 259
    CONTEXT_AMD64_CONTROL = 0x00100001
    CONTEXT_SIZE = 1232
    CONTEXT_FLAGS_OFFSET = 0x30
    RIP_OFFSET = 0xF8

    def __init__(self, pid: int, interval_ms: int = 1):
        self.pid = pid
        self.interval_s = interval_ms / 1000.0
        self.kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        self.psapi = ctypes.WinDLL("psapi", use_last_error=True)
        self.kernel32.OpenProcess.restype = ctypes.c_void_p
        self.kernel32.OpenThread.restype = ctypes.c_void_p
        self.kernel32.CreateToolhelp32Snapshot.restype = ctypes.c_void_p

        self.low, self.high = self._read_main_module()
        self.in_module: collections.Counter[int] = collections.Counter()
        self.per_thread: collections.Counter[int] = collections.Counter()
        self.outside = 0
        self.ticks = 0
        self.failed = 0
        self.idle = 0
        self.paused_ticks = 0
        self.threads_seen = 0
        self.paused = False
        self._stop = False
        self._thread: threading.Thread | None = None

    def _read_main_module(self) -> tuple[int, int]:
        class MODULEINFO(ctypes.Structure):
            _fields_ = [
                ("lpBaseOfDll", ctypes.c_void_p),
                ("SizeOfImage", ctypes.c_uint32),
                ("EntryPoint", ctypes.c_void_p),
            ]

        hproc = self.kernel32.OpenProcess(self.PROCESS_QUERY_INFORMATION | self.PROCESS_VM_READ, False, self.pid)
        if not hproc:
            raise hc.HarnessError(f"OpenProcess failed for pid {self.pid}")
        try:
            for _ in range(50):
                hmod = ctypes.c_void_p()
                needed = ctypes.c_uint32(0)
                if self.psapi.EnumProcessModules(
                    ctypes.c_void_p(hproc), ctypes.byref(hmod), ctypes.sizeof(hmod), ctypes.byref(needed)
                ):
                    info = MODULEINFO()
                    if self.psapi.GetModuleInformation(
                        ctypes.c_void_p(hproc), hmod, ctypes.byref(info), ctypes.sizeof(info)
                    ):
                        base = int(info.lpBaseOfDll)
                        return base, base + int(info.SizeOfImage)
                time.sleep(0.02)
            raise hc.HarnessError(f"Could not read main module bounds for pid {self.pid}")
        finally:
            self.kernel32.CloseHandle(ctypes.c_void_p(hproc))

    def _enum_threads(self) -> list[int]:
        class THREADENTRY32(ctypes.Structure):
            _fields_ = [
                ("dwSize", ctypes.c_uint32),
                ("cntUsage", ctypes.c_uint32),
                ("th32ThreadID", ctypes.c_uint32),
                ("th32OwnerProcessID", ctypes.c_uint32),
                ("tpBasePri", ctypes.c_int32),
                ("tpDeltaPri", ctypes.c_int32),
                ("dwFlags", ctypes.c_uint32),
            ]

        snap = self.kernel32.CreateToolhelp32Snapshot(0x4, 0)
        invalid = ctypes.c_void_p(-1).value
        if not snap or snap == invalid:
            return []
        tids: list[int] = []
        try:
            te = THREADENTRY32()
            te.dwSize = ctypes.sizeof(THREADENTRY32)
            if self.kernel32.Thread32First(ctypes.c_void_p(snap), ctypes.byref(te)):
                while True:
                    if int(te.th32OwnerProcessID) == self.pid:
                        tids.append(int(te.th32ThreadID))
                    if not self.kernel32.Thread32Next(ctypes.c_void_p(snap), ctypes.byref(te)):
                        break
        finally:
            self.kernel32.CloseHandle(ctypes.c_void_p(snap))
        return tids

    def pin_cpu(self, cpu: int) -> None:
        hproc = self.kernel32.OpenProcess(self.PROCESS_SET_INFORMATION, False, self.pid)
        if hproc:
            try:
                self.kernel32.SetProcessAffinityMask(ctypes.c_void_p(hproc), ctypes.c_size_t(1 << cpu))
            finally:
                self.kernel32.CloseHandle(ctypes.c_void_p(hproc))

    def start(self) -> None:
        self._thread = threading.Thread(target=self._loop, daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._stop = True
        if self._thread is not None:
            self._thread.join(timeout=10.0)

    def _loop(self) -> None:
        raw_buf = (ctypes.c_ubyte * (self.CONTEXT_SIZE + 16))()
        base_addr = ctypes.addressof(raw_buf)
        aligned_addr = (base_addr + 15) & ~15
        aligned_ptr = ctypes.c_void_p(aligned_addr)
        flags_ptr = ctypes.c_uint32.from_address(aligned_addr + self.CONTEXT_FLAGS_OFFSET)
        rip_ptr = ctypes.c_uint64.from_address(aligned_addr + self.RIP_OFFSET)

        handles: dict[int, int] = {}
        last_cycles: dict[int, int] = {}
        next_refresh = 0.0
        next_tick = time.perf_counter()
        try:
            while not self._stop:
                now = time.perf_counter()
                while now < next_tick and not self._stop:
                    now = time.perf_counter()
                next_tick = now + self.interval_s
                if now >= next_refresh:
                    for tid in self._enum_threads():
                        if tid in handles:
                            continue
                        h = self.kernel32.OpenThread(self.THREAD_ACCESS, False, tid)
                        if h:
                            handles[tid] = h
                            self.threads_seen += 1
                    next_refresh = now + 0.25

                self.ticks += 1
                deltas: dict[int, int] = {}
                busiest = 0
                for tid, h in list(handles.items()):
                    code = ctypes.c_uint32(0)
                    if not self.kernel32.GetExitCodeThread(ctypes.c_void_p(h), ctypes.byref(code)):
                        continue
                    if code.value != self.STILL_ACTIVE:
                        continue
                    cycles = ctypes.c_uint64(0)
                    if not self.kernel32.QueryThreadCycleTime(ctypes.c_void_p(h), ctypes.byref(cycles)):
                        continue
                    prev = last_cycles.get(tid)
                    last_cycles[tid] = cycles.value
                    if prev is None:
                        continue
                    delta = cycles.value - prev
                    deltas[tid] = delta
                    if delta > busiest:
                        busiest = delta

                if self.paused:
                    self.paused_ticks += 1
                    continue
                if busiest == 0:
                    self.idle += 1
                    continue
                for tid, delta in deltas.items():
                    if delta * 2 < busiest:
                        continue
                    h = handles[tid]
                    if self.kernel32.SuspendThread(ctypes.c_void_p(h)) == 0xFFFFFFFF:
                        self.failed += 1
                        continue
                    flags_ptr.value = self.CONTEXT_AMD64_CONTROL
                    ok = bool(self.kernel32.GetThreadContext(ctypes.c_void_p(h), aligned_ptr))
                    rip = int(rip_ptr.value) if ok else 0
                    self.kernel32.ResumeThread(ctypes.c_void_p(h))
                    if not ok:
                        self.failed += 1
                        continue
                    self.per_thread[tid] += 1
                    if self.low <= rip < self.high:
                        self.in_module[rip - self.low] += 1
                    else:
                        self.outside += 1
        finally:
            for h in handles.values():
                self.kernel32.CloseHandle(ctypes.c_void_p(h))


def profile_engine(args: argparse.Namespace) -> int:
    if sys.platform != "win32":
        raise hc.HarnessError("User-mode RIP sampling in tools/profile.py is implemented for Windows x64 first.")
    engine = args.engine.resolve()
    if not engine.is_file():
        raise hc.HarnessError(f"Engine not found: {engine}")
    out_dir = args.out.resolve()
    if out_dir.exists() and any(out_dir.iterdir()):
        raise hc.HarnessError(f"{out_dir} exists and is not empty.")
    out_dir.mkdir(parents=True, exist_ok=True)

    hc.assert_host_idle(allow_busy=args.allow_busy_host, quiet=True)
    cores = hc.get_physical_cpus()
    cpu = args.cpu if args.cpu >= 0 else cores[-1].cpu
    if cpu not in [c.cpu for c in cores]:
        raise hc.HarnessError(f"--cpu {cpu} is not a physical CPU ({[c.cpu for c in cores]})")

    cohort = f"epd:{args.epd.name} nodes {args.nodes}" if args.epd else f"bench {args.depth} x{args.repeats}"
    print(f"Profile: {engine.name}, cohort {cohort}, CPU {cpu}, every {args.interval_ms} ms")

    proc = subprocess.Popen(
        [str(engine)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        bufsize=1,
    )
    assert proc.stdin is not None and proc.stdout is not None
    sampler = WindowsRipSampler(proc.pid, interval_ms=args.interval_ms)
    sampler.pin_cpu(cpu)
    started = time.perf_counter()
    searched = 0
    try:
        sampler.start()
        if args.epd:
            fens = [
                " ".join(ln.split()[:4])
                for ln in args.epd.read_text(encoding="utf-8").splitlines()
                if ln.strip() and not ln.strip().startswith("#")
            ]
            for fen in fens:
                proc.stdin.write("ucinewgame\nisready\n")
                proc.stdin.flush()
                while True:
                    line = proc.stdout.readline()
                    if not line:
                        raise hc.HarnessError("Engine exited before readyok.")
                    if line.startswith("readyok"):
                        break
                proc.stdin.write(f"position fen {fen} 0 1\ngo nodes {args.nodes}\n")
                proc.stdin.flush()
                last_nodes = 0
                while True:
                    line = proc.stdout.readline()
                    if not line:
                        raise hc.HarnessError("Engine exited during EPD cohort.")
                    parts = line.split()
                    if parts[:1] == ["info"] and "nodes" in parts:
                        last_nodes = int(parts[parts.index("nodes") + 1])
                    if line.startswith("bestmove"):
                        searched += last_nodes
                        break
            proc.stdin.write("quit\n")
            proc.stdin.flush()
        else:
            proc.stdin.write(f"bench {args.depth} {args.repeats}\n")
            proc.stdin.flush()
            while True:
                line = proc.stdout.readline()
                if not line:
                    raise hc.HarnessError("Engine exited before bench summary.")
                if line.startswith("Nodes searched"):
                    searched = int(line.split(":")[-1].strip()) * args.repeats
                elif line.startswith("Nodes/second"):
                    proc.stdin.write("quit\n")
                    proc.stdin.flush()
                    break
        proc.wait(timeout=30)
    finally:
        sampler.stop()
        if proc.poll() is None:
            proc.kill()
            proc.wait()
    elapsed = time.perf_counter() - started

    samples_path = out_dir / "samples.json"
    samples = {
        "schema": "manta-profile-samples-v1",
        "label": args.label,
        "cohort": cohort,
        "exe": str(engine),
        "sha256": hc.file_sha256(engine),
        "image_base": hex(preferred_image_base_pe(engine)),
        "interval_ms": args.interval_ms,
        "cpu": cpu,
        "duration_seconds": round(elapsed, 2),
        "nodes": searched,
        "ticks": sampler.ticks,
        "threads_seen": sampler.threads_seen,
        "failed": sampler.failed,
        "idle_ticks": sampler.idle,
        "per_thread": {str(k): v for k, v in sampler.per_thread.most_common()},
        "outside_module": sampler.outside,
        "in_module": {hex(k): v for k, v in sorted(sampler.in_module.items())},
        "created_utc": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    samples_path.write_text(json.dumps(samples, indent=2) + "\n", encoding="utf-8")
    total_samples = sum(sampler.in_module.values()) + sampler.outside
    print(f"  {total_samples:,} samples in {elapsed:.1f} s ({sampler.ticks:,} ticks, {sampler.failed} failed)")
    if args.samples_only:
        print(f"Samples: {samples_path}")
        return 0

    cmd = [
        sys.executable,
        str(TOOLS_DIR / "diag" / "profile_regions.py"),
        "--samples",
        str(samples_path),
        "--json",
        str(out_dir / "report.json"),
    ]
    if args.symbolizer:
        cmd += ["--symbolizer", args.symbolizer]
    if args.no_inlines:
        cmd.append("--no-inlines")
    res = subprocess.run(cmd, check=False)
    return int(res.returncode)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--engine", required=True, type=pathlib.Path)
    ap.add_argument("--out", required=True, type=pathlib.Path)
    ap.add_argument("--epd", type=pathlib.Path, default=None)
    ap.add_argument("--nodes", type=int, default=200000)
    ap.add_argument("--depth", type=int, default=13)
    ap.add_argument("--repeats", type=int, default=2)
    ap.add_argument("--interval-ms", type=int, default=1)
    ap.add_argument("--cpu", type=int, default=-1)
    ap.add_argument("--label", default="")
    ap.add_argument("--symbolizer", default=None)
    ap.add_argument("--no-inlines", action="store_true")
    ap.add_argument("--samples-only", action="store_true")
    ap.add_argument("--allow-busy-host", action="store_true")
    args = ap.parse_args(argv)
    try:
        return profile_engine(args)
    except hc.HarnessError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
