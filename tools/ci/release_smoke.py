#!/usr/bin/env python3
"""Smoke-test a release binary without closing stdin during bench."""

from __future__ import annotations

import pathlib
import queue
import re
import subprocess
import sys
import threading
import time

RELEASE_VERSION_RE = re.compile(r"^\d+\.\d+\.\d+$")
DEV_IDENTITY_RE = re.compile(r"^dev-\d{8}-[0-9a-f]{8}$")


def validate_identity(seen: list[str], version: str) -> str:
    """Validate UCI `id name` and startup banner; return the reported identity suffix."""
    id_lines = [line for line in seen if line.startswith("id name ")]
    if not id_lines:
        raise RuntimeError("UCI handshake did not emit an `id name` line")
    prefix = "id name Manta "
    id_line = id_lines[0]
    if not id_line.startswith(prefix):
        raise RuntimeError(f"unexpected UCI identity: {id_line!r}")
    reported = id_line[len(prefix) :]

    if RELEASE_VERSION_RE.fullmatch(version):
        if reported != version:
            raise RuntimeError(
                f"release UCI identity must be exact `Manta {version}`; got {id_line!r}"
            )
    elif version.endswith("-dev"):
        if not DEV_IDENTITY_RE.fullmatch(reported):
            raise RuntimeError(
                f"dev UCI identity must match `Manta dev-<yyyymmdd>-<8hex>` (clean, no tier/kinds); got {id_line!r}"
            )
    else:
        raise RuntimeError(f"unsupported version syntax for smoke test: {version!r}")

    if not seen:
        raise RuntimeError("engine emitted no startup banner")
    banner = seen[0]
    expected_prefix = f"Manta {reported} by Miloslav Macurek ("
    if not (banner.startswith(expected_prefix) and banner.endswith(")")):
        raise RuntimeError(
            f"startup banner must be `{expected_prefix}<tier>, <kinds>)`; got {banner!r}"
        )
    if not banner[len(expected_prefix) : -1].strip():
        raise RuntimeError(f"startup banner has empty tier/kinds: {banner!r}")
    return reported


def main() -> int:
    if len(sys.argv) != 4:
        raise SystemExit("usage: release_smoke.py ENGINE VERSION FINGERPRINT_OUT")

    engine = pathlib.Path(sys.argv[1]).resolve()
    version = sys.argv[2]
    fingerprint = pathlib.Path(sys.argv[3])
    if not engine.is_file():
        raise SystemExit(f"release binary not found: {engine}")

    process = subprocess.Popen(
        [str(engine)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
        bufsize=1,
    )
    assert process.stdin is not None
    assert process.stdout is not None

    output: queue.Queue[str | None] = queue.Queue()

    def read_output() -> None:
        for line in process.stdout:
            output.put(line.rstrip("\r\n"))
        output.put(None)

    threading.Thread(target=read_output, daemon=True).start()

    seen: list[str] = []

    def wait_for(pattern: re.Pattern[str], timeout: float) -> re.Match[str]:
        deadline = time.monotonic() + timeout
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise RuntimeError(f"timed out waiting for {pattern.pattern}")
            try:
                line = output.get(timeout=remaining)
            except queue.Empty as error:
                raise RuntimeError(f"timed out waiting for {pattern.pattern}") from error
            if line is None:
                raise RuntimeError(f"engine exited while waiting for {pattern.pattern}")
            seen.append(line)
            print(line, flush=True)
            match = pattern.search(line)
            if match:
                return match

    try:
        process.stdin.write("uci\n")
        process.stdin.flush()
        wait_for(re.compile(r"^uciok$"), 15)
        reported = validate_identity(seen, version)

        process.stdin.write("bench 13\n")
        process.stdin.flush()
        match = wait_for(re.compile(r"^Nodes searched\s*:\s*(?P<nodes>[0-9]+)$"), 600)
        nodes = int(match.group("nodes"))
        if nodes <= 0:
            raise RuntimeError("bench reported no work")
        wait_for(re.compile(r"^Nodes/second\s*:\s*[0-9]+$"), 15)

        # Release verification compares files produced by Windows and Unix.
        # Bytes avoid Python's platform-specific text newline translation.
        fingerprint.write_bytes(f"{nodes}\n".encode("ascii"))
        process.stdin.write("quit\n")
        process.stdin.flush()
        process.wait(timeout=15)
        if process.returncode != 0:
            raise RuntimeError(f"engine exited with {process.returncode}")
        print(f"release smoke passed: Manta {reported} ({version}), bench-13 {nodes} nodes")
        return 0
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()


if __name__ == "__main__":
    raise SystemExit(main())
