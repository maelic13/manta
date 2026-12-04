#!/usr/bin/env python3
"""Freeze the 200-position game cohort for the game-position NPS read.

    python tools/nps_positions.py <games.pgn> <out.jsonl> [--count 200] [--seed 20261123]

Adapted from Rarog's `tools/nps_positions.py`. Draws positions weighted by
thinking time, at most one per game, excluding mate/TB scores (|s| >= 20000),
and writes a SHA-256-bound manifest beside the JSONL file.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import random
import re
import statistics
from pathlib import Path

COMMENT = re.compile(r"s=(-?\d+) d=(\d+) t=(-?\d+)ms\b.*?\bn=(\d+)")
DECISIVE = 20_000


def band(npm: int) -> str:
    return "45+" if npm >= 45 else "25-44" if npm >= 25 else "10-24" if npm >= 10 else "0-9"


def draw(rows: list, count: int, seed: int) -> list:
    """Draw `count` moves weighted by thinking time, at most one per game."""
    rng = random.Random(seed)
    keyed = sorted(((math.log(rng.random()) / row[4], row) for row in rows), reverse=True)
    chosen, games, fens = [], set(), set()
    for _, row in keyed:
        if row[0] in games or row[2] in fens:
            continue
        chosen.append(row)
        games.add(row[0])
        fens.add(row[2])
        if len(chosen) == count:
            break
    if len(chosen) < count:
        raise SystemExit(f"only {len(chosen)} positions from distinct games, {count} asked")
    return sorted(chosen)


def candidates(pgn_path: Path):
    try:
        import chess
        import chess.pgn
    except ImportError as exc:
        raise SystemExit("Regenerating positions from PGN requires `python-chess` (`pip install chess`).") from exc

    values = {chess.KNIGHT: 3, chess.BISHOP: 3, chess.ROOK: 5, chess.QUEEN: 9}

    def non_pawn_material(board) -> int:
        return sum(v * chess.popcount(board.pieces_mask(pt, c)) for pt, v in values.items() for c in chess.COLORS)

    with pgn_path.open(encoding="utf-8") as handle:
        game_number = 0
        while True:
            game = chess.pgn.read_game(handle)
            if game is None:
                return
            game_number += 1
            board = game.board()
            for ply, node in enumerate(game.mainline()):
                m = COMMENT.search(node.comment or "")
                if m:
                    score, _, t, n = (int(x) for x in m.groups())
                    if abs(score) < DECISIVE and t > 0:
                        yield (game_number, ply, board.fen(), non_pawn_material(board), t, n)
                board.push(node.move)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("pgn", type=Path)
    parser.add_argument("out", type=Path)
    parser.add_argument("--count", type=int, default=200)
    parser.add_argument("--seed", type=int, default=20261123)
    args = parser.parse_args(argv)

    rows = list(candidates(args.pgn))
    chosen = draw(rows, args.count, args.seed)
    budget = int(round(statistics.median(r[5] for r in chosen), -3))
    lines = [
        json.dumps({"game": g, "ply": p, "fen": f, "npm": npm, "band": band(npm), "t_ms": t, "n": n})
        for g, p, f, npm, t, n in chosen
    ]
    data = ("\n".join(lines) + "\n").encode("utf-8")
    args.out.write_bytes(data)
    mix = {b: sum(1 for r in chosen if band(r[3]) == b) for b in ("45+", "25-44", "10-24", "0-9")}
    total_time = sum(r[4] for r in rows)
    time_mix = {
        b: round(sum(r[4] for r in rows if band(r[3]) == b) / total_time, 3) for b in ("45+", "25-44", "10-24", "0-9")
    }
    manifest = [
        f"source      : {args.pgn.as_posix()}",
        f"source_sha256: {hashlib.sha256(args.pgn.read_bytes()).hexdigest()}",
        "rule        : moves weighted by thinking time, at most one a game, |score| < 20000, seeded keys",
        f"seed        : {args.seed}",
        f"count       : {len(chosen)} of {len(rows)} candidate moves",
        f"nodes       : {budget}",
        f"bands       : {json.dumps(mix)}",
        f"time_share  : {json.dumps(time_mix)}",
        f"set_sha256  : {hashlib.sha256(data).hexdigest()}",
    ]
    manifest_path = args.out.with_name(args.out.name + ".manifest.txt")
    manifest_path.write_bytes(("\n".join(manifest) + "\n").encode("utf-8"))
    print("\n".join(manifest))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
