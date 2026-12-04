#!/usr/bin/env python3
"""Fixed-node WAC/STS/tactical canary suite runner (prefers `colosseum-cli suite`).

Diagnostic tactical screen only — never promotes a candidate (only an
authoritative SPRT promotes). Runs an EPD suite at a fixed node budget per
position via `colosseum-cli suite` (when staged and requested) or direct UCI
fallback, scores `bm` (best move) and `am` (avoid move) targets in SAN or UCI
notation, and optionally diffs against a baseline JSON report.

Usage:
    python tools/diag/suite_runner.py --engine zig-out/bin/manta.exe \\
        --epd tools/diag/canary_v1.epd --nodes 50000 \\
        [--dir local/tools/results/suite-canary] [--json local/tools/results/canary.json]
"""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import subprocess
import sys
import tempfile
from typing import Any

DIAG_DIR = pathlib.Path(__file__).resolve().parent
TOOLS_DIR = DIAG_DIR.parent
sys.path.insert(0, str(TOOLS_DIR))
sys.path.insert(0, str(DIAG_DIR))

import conversion_audit as ca  # noqa: E402
import harness_common as hc  # noqa: E402

UCI_MOVE_RE = re.compile(r"^[a-h][1-8][a-h][1-8][nbrq]?$")


def parse_epd_line(line: str, index: int) -> dict[str, Any] | None:
    stripped = line.strip()
    if not stripped or stripped.startswith("#"):
        return None
    parts = stripped.split()
    if len(parts) < 4:
        raise ValueError(f"Line {index}: invalid EPD (fewer than 4 FEN fields)")
    fen4 = " ".join(parts[:4])
    rest = stripped[len(fen4) :].strip()
    bm: list[str] = []
    am: list[str] = []
    pos_id = f"pos-{index}"
    for op in rest.split(";"):
        op = op.strip()
        if not op:
            continue
        if op.startswith("bm "):
            bm.extend(op[3:].strip().split())
        elif op.startswith("am "):
            am.extend(op[3:].strip().split())
        elif op.startswith("id "):
            pos_id = op[3:].strip().strip('"')
    return {"index": index, "id": pos_id, "fen": f"{fen4} 0 1", "bm": bm, "am": am}


def san_to_uci(fen: str, san: str) -> str:
    """Resolve one SAN move from `fen` to UCI coordinate notation using MiniBoard."""
    clean = san.strip()
    if UCI_MOVE_RE.fullmatch(clean.lower()):
        return clean.lower()
    board = ca.MiniBoard(fen)
    before = list(board.squares)
    white = board.white_to_move
    board.push_san(clean)
    after = board.squares

    # Castling
    m = ca.SAN_RE.match(clean)
    assert m is not None
    castle = m.group("castle")
    if castle:
        rank = "1" if white else "8"
        return f"e{rank}g{rank}" if castle in ("O-O", "0-0") else f"e{rank}c{rank}"

    dst_str = m.group("to")
    dst = ca.MiniBoard._sq(dst_str)
    piece_upper = m.group("piece") or "P"
    want_piece = piece_upper if white else piece_upper.lower()
    src_candidates = [sq for sq in range(64) if before[sq] == want_piece and after[sq] == ""]
    if not src_candidates:
        raise ValueError(f"Could not map SAN {san!r} to UCI on {fen}")
    src = src_candidates[0]
    src_str = f"{chr(ord('a') + (src & 7))}{(src >> 3) + 1}"
    promo = (m.group("promo") or "").lower()
    return f"{src_str}{dst_str}{promo}"


def score_position(pos: dict[str, Any], bestmove_uci: str) -> dict[str, Any]:
    got = bestmove_uci.strip().lower()
    bm_uci = [san_to_uci(pos["fen"], m) for m in pos["bm"]]
    am_uci = [san_to_uci(pos["fen"], m) for m in pos["am"]]
    if bm_uci:
        passed = got in bm_uci
    elif am_uci:
        passed = got not in am_uci
    else:
        passed = True
    return {
        "id": pos["id"],
        "fen": pos["fen"],
        "bestmove": got,
        "bm_uci": bm_uci,
        "am_uci": am_uci,
        "passed": passed,
    }


def run_via_colosseum(
    cli_path: pathlib.Path,
    engine: pathlib.Path,
    epd_path: pathlib.Path,
    nodes: int,
    run_dir: pathlib.Path,
    hash_mb: int,
    threads: int,
) -> dict[int, str]:
    cmd = [
        str(cli_path),
        "suite",
        str(engine),
        str(epd_path),
        "--nodes",
        str(nodes),
        "--option",
        f"Hash={hash_mb}",
        "--option",
        f"Threads={threads}",
        "--dir",
        str(run_dir),
        "--restart",
        "--json",
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    result_path = run_dir / "result.json"
    if proc.returncode not in (0, 1) or not result_path.is_file():
        raise hc.HarnessError(f"colosseum-cli suite failed (exit {proc.returncode}): {proc.stderr.strip()}")
    data = json.loads(result_path.read_text(encoding="utf-8"))
    moves: dict[int, str] = {}
    rows = data.get("results") or data.get("positions") or []
    for idx, row in enumerate(rows, start=1):
        bm = row.get("best_move") or row.get("bestmove") or ""
        row_idx = int(row["index"]) if "index" in row else idx
        moves[row_idx] = str(bm)
    return moves


def run_via_uci(
    engine: pathlib.Path,
    positions: list[dict[str, Any]],
    nodes: int,
    hash_mb: int,
    threads: int,
) -> dict[int, str]:
    proc = subprocess.Popen(
        [str(engine)],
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

    def wait_prefix(prefix: str) -> str:
        while True:
            line = proc.stdout.readline()
            if not line:
                raise hc.HarnessError(f"{engine} exited before {prefix!r}")
            if line.startswith(prefix):
                return line.strip()

    moves: dict[int, str] = {}
    try:
        send("uci")
        wait_prefix("uciok")
        send(f"setoption name Hash value {hash_mb}")
        send(f"setoption name Threads value {threads}")
        for pos in positions:
            send("ucinewgame")
            send("isready")
            wait_prefix("readyok")
            send(f"position fen {pos['fen']}")
            send(f"go nodes {nodes}")
            best_line = wait_prefix("bestmove")
            moves[pos["index"]] = best_line.split()[1]
        send("quit")
        proc.wait(timeout=30)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
    return moves


def run_suite(
    engine: pathlib.Path,
    epd_path: pathlib.Path,
    *,
    nodes: int = 50000,
    hash_mb: int = 64,
    threads: int = 1,
    limit: int = 0,
    run_dir: pathlib.Path | None = None,
    cli_path: pathlib.Path = hc.DEFAULT_COLOSSEUM_CLI,
    force_uci: bool = False,
) -> dict[str, Any]:
    positions = []
    for idx, line in enumerate(epd_path.read_text(encoding="utf-8").splitlines(), start=1):
        parsed = parse_epd_line(line, idx)
        if parsed is not None:
            positions.append(parsed)
    if limit > 0:
        positions = positions[:limit]
    if not positions:
        raise hc.HarnessError(f"No EPD positions found in {epd_path}")

    used_runner = "uci"
    moves_by_idx: dict[int, str] = {}
    if not force_uci and cli_path.is_file() and limit == 0:
        used_runner = "colosseum-cli suite"
        with tempfile.TemporaryDirectory(prefix="manta_suite_") as tmp:
            target_dir = run_dir if run_dir is not None else pathlib.Path(tmp)
            try:
                moves_by_idx = run_via_colosseum(cli_path, engine.resolve(), epd_path.resolve(), nodes, target_dir, hash_mb, threads)
            except Exception:
                used_runner = "uci"
                moves_by_idx = {}

    if len(moves_by_idx) != len(positions):
        used_runner = "uci"
        moves_by_idx = run_via_uci(engine.resolve(), positions, nodes, hash_mb, threads)

    scored = [score_position(pos, moves_by_idx[pos["index"]]) for pos in positions]
    passed = sum(1 for row in scored if row["passed"])
    return {
        "engine": str(engine.resolve()),
        "engine_sha256": hc.file_sha256(engine.resolve()),
        "epd": str(epd_path.resolve()),
        "runner": used_runner,
        "nodes": nodes,
        "hash_mb": hash_mb,
        "threads": threads,
        "total": len(scored),
        "passed": passed,
        "pass_rate": round(passed / len(scored), 4),
        "results": scored,
    }


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--engine", required=True, type=pathlib.Path)
    ap.add_argument("--epd", required=True, type=pathlib.Path)
    ap.add_argument("--nodes", type=int, default=50000)
    ap.add_argument("--hash", type=int, default=64, dest="hash_mb")
    ap.add_argument("--threads", type=int, default=1)
    ap.add_argument("--limit", type=int, default=0, help="optional first N positions for smoke check")
    ap.add_argument("--dir", type=pathlib.Path, default=None, dest="run_dir")
    ap.add_argument("--cli", type=pathlib.Path, default=hc.DEFAULT_COLOSSEUM_CLI)
    ap.add_argument("--uci", action="store_true", help="use direct UCI runner instead of colosseum-cli suite")
    ap.add_argument("--baseline", type=pathlib.Path, default=None)
    ap.add_argument("--json", type=pathlib.Path, default=None)
    args = ap.parse_args(argv)

    report = run_suite(
        args.engine,
        args.epd,
        nodes=args.nodes,
        hash_mb=args.hash_mb,
        threads=args.threads,
        limit=args.limit,
        run_dir=args.run_dir,
        cli_path=args.cli,
        force_uci=args.uci,
    )
    print(
        f"Suite {args.epd.name} ({report['runner']}, {args.nodes:,} nodes): "
        f"{report['passed']}/{report['total']} ({report['pass_rate']:.1%})"
    )
    if args.baseline and args.baseline.is_file():
        base = json.loads(args.baseline.read_text(encoding="utf-8"))
        base_map = {r["id"]: r["passed"] for r in base.get("results", [])}
        gained = [r["id"] for r in report["results"] if r["passed"] and not base_map.get(r["id"], False)]
        lost = [r["id"] for r in report["results"] if not r["passed"] and base_map.get(r["id"], False)]
        print(f"  vs baseline {base['passed']}/{base['total']}: +{len(gained)} gained, -{len(lost)} lost")
        if gained:
            print(f"    gained: {', '.join(gained[:15])}")
        if lost:
            print(f"    lost:   {', '.join(lost[:15])}")
    if args.json:
        args.json.parent.mkdir(parents=True, exist_ok=True)
        args.json.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        print(f"Wrote {args.json}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
