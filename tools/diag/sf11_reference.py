#!/usr/bin/env python3
"""Generate and verify the pinned Stockfish 11 (9587eeeb) integer parity fixture.

This tool produces and validates:
  - tests/data/sf11_parity_v1.tsv  (>= 12,000 non-check, rule50=0 positions + 42 exact ints)
  - tests/data/sf11_parity_v1.json (SHA-256 manifest, provenance, band/source counts)

All Stockfish source code, patches, and binaries stay strictly under `local/`
and are never committed to Git.

Usage:
  python tools/diag/sf11_reference.py --verify
  python tools/diag/sf11_reference.py --generate
"""
from __future__ import annotations

import argparse
import hashlib
import json
import pathlib
import random
import re
import subprocess
import sys
from collections import Counter

ROOT = pathlib.Path(__file__).resolve().parents[2]
DEFAULT_TSV = ROOT / "tests" / "data" / "sf11_parity_v1.tsv"
DEFAULT_MANIFEST = ROOT / "tests" / "data" / "sf11_parity_v1.json"
DEFAULT_REF_BIN = ROOT / "local" / "donors" / "stockfish" / "sf-9587eeeb-ref.exe"
DEFAULT_ORIG_BIN = ROOT / "local" / "donors" / "stockfish" / "sf-9587eeeb.exe"
DEFAULT_PATCH = ROOT / "local" / "donors" / "stockfish" / "sf9587_reference.patch"
NPS_POSITIONS = ROOT / "tools" / "nps_positions_v1.jsonl"
COHORTS_ZIG = ROOT / "src" / "eval" / "cohorts.zig"
DEFAULT_PGNS = [
    ROOT / "local" / "tools" / "results" / "man-b01-sprt" / "games.pgn",
    ROOT / "local" / "tools" / "results" / "man-a01-1t-gauntlet" / "games.pgn",
]

SCHEMA_VERSION = "manta-sf11-parity-v1"
DONOR_COMMIT = "9587eeeb5ed29f834d4f956b92e0e732877c47a7"

INT_COLUMNS = [
    "specialised",
    "registered",
    "lazy",
    "psq_mg",
    "psq_eg",
    "imbalance_mg",
    "imbalance_eg",
    "pawns_mg",
    "pawns_eg",
    "shelter_mg",
    "shelter_eg",
    "knights_mg",
    "knights_eg",
    "bishops_mg",
    "bishops_eg",
    "rooks_mg",
    "rooks_eg",
    "queens_mg",
    "queens_eg",
    "mobility_mg",
    "mobility_eg",
    "king_mg",
    "king_eg",
    "threats_mg",
    "threats_eg",
    "passed_mg",
    "passed_eg",
    "space_mg",
    "space_eg",
    "complexity_mg",
    "complexity_eg",
    "adjusted_mg",
    "adjusted_eg",
    "ph",
    "strong",
    "entrysf_w",
    "entrysf_b",
    "scalefn",
    "generalsf",
    "sf_applied",
    "v_pre_grain",
    "final_evalraw",
]

HEADER_COLUMNS = ["source", "band", "fen"] + INT_COLUMNS


def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(1 << 16)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def normalize_fen_rule50_zero(fen: str) -> str:
    parts = fen.strip().split()
    if len(parts) < 4:
        raise ValueError(f"Malformed FEN: {fen!r}")
    return f"{parts[0]} {parts[1]} {parts[2]} {parts[3]} 0 1"


def board_key(fen: str) -> str:
    parts = fen.strip().split()
    return " ".join(parts[:3])


def mirror_fen_color_rank(fen: str) -> str:
    """Exact color+rank vertical mirror matching Manta's mirror test."""
    parts = fen.strip().split()
    ranks = parts[0].split("/")
    mirrored_ranks = [r.swapcase() for r in reversed(ranks)]
    stm = "b" if parts[1] == "w" else "w"
    castling_in = parts[2]
    if castling_in == "-":
        castling = "-"
    else:
        c = ""
        if "k" in castling_in:
            c += "K"
        if "q" in castling_in:
            c += "Q"
        if "K" in castling_in:
            c += "k"
        if "Q" in castling_in:
            c += "q"
        castling = c or "-"
    ep = parts[3]
    if ep != "-" and len(ep) == 2:
        ep = ep[0] + str(9 - int(ep[1]))
    return f"{'/'.join(mirrored_ranks)} {stm} {castling} {ep} 0 1"


def npm_manta_band(fen: str) -> str:
    """Classify non-pawn material into Manta's 4 standard bands (N/B=3, R=5, Q=9)."""
    board = fen.split()[0]
    npm = 0
    for ch in board:
        u = ch.upper()
        if u in ("N", "B"):
            npm += 3
        elif u == "R":
            npm += 5
        elif u == "Q":
            npm += 9
    if npm >= 45:
        return "45+"
    if npm >= 25:
        return "25-44"
    if npm >= 10:
        return "10-24"
    return "0-9"


def run_sf_bench_nodes(exe: pathlib.Path) -> int:
    proc = subprocess.run(
        [str(exe)],
        input="bench\nquit\n",
        text=True,
        capture_output=True,
        check=True,
    )
    combined = proc.stdout + "\n" + proc.stderr
    m = re.search(r"Nodes searched\s*:\s*(\d+)", combined)
    if not m:
        raise RuntimeError(f"Could not parse bench nodes from {exe}:\n{combined[-500:]}")
    return int(m.group(1))


def evaluate_batch_sf(
    exe: pathlib.Path, fens: list[str], chunk_size: int = 2000
) -> list[tuple[list[int] | None, int | None]]:
    """Query `reference` and `evalraw` for every FEN in persistent UCI chunks."""
    out: list[tuple[list[int] | None, int | None]] = []
    for start in range(0, len(fens), chunk_size):
        chunk = fens[start : start + chunk_size]
        lines = ["setoption name Contempt value 0", "isready"]
        for fen in chunk:
            lines.append(f"position fen {fen}")
            lines.append("reference")
            lines.append("evalraw")
        lines.append("quit")
        proc = subprocess.run(
            [str(exe)],
            input="\n".join(lines) + "\n",
            text=True,
            capture_output=True,
            check=True,
        )
        raw_lines = [ln.strip() for ln in proc.stdout.splitlines() if ln.strip()]
        try:
            ready_idx = raw_lines.index("readyok")
        except ValueError as exc:
            raise RuntimeError(f"Missing readyok from {exe}") from exc
        payload = raw_lines[ready_idx + 1 :]
        if len(payload) != 2 * len(chunk):
            raise RuntimeError(
                f"Expected {2 * len(chunk)} output lines from {exe}, got {len(payload)}"
            )
        for i in range(len(chunk)):
            ref_line = payload[2 * i]
            raw_line = payload[2 * i + 1]
            if ref_line == "IN_CHECK":
                out.append((None, None))
                continue
            vals = [int(x) for x in ref_line.split("\t")]
            if len(vals) != len(INT_COLUMNS):
                raise RuntimeError(
                    f"Expected {len(INT_COLUMNS)} ints, got {len(vals)} for {chunk[i]}"
                )
            evalraw = int(raw_line)
            out.append((vals, evalraw))
    return out


def load_cohorts_fens() -> list[str]:
    text = COHORTS_ZIG.read_text(encoding="utf-8")
    fens = []
    for m in re.finditer(r'\.fen\s*=\s*"([^"]+)"', text):
        fens.append(normalize_fen_rule50_zero(m.group(1)))
    if "chess.fen.start_position" in text:
        fens.append("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1")
    return fens


def load_nps_fens() -> list[str]:
    fens = []
    for line in NPS_POSITIONS.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        obj = json.loads(line)
        fens.append(normalize_fen_rule50_zero(obj["fen"]))
    return fens


def crafted_coverage_fens() -> list[tuple[str, str]]:
    """Curated legal non-check FENs exercising rare slots, branches, extremes, and t==0."""
    raw: list[tuple[str, str]] = [
        # Extreme material clamp stress (9Q vs K and multi-queen boards)
        ("extreme", "7k/8/8/8/QQ6/QQ1Q4/Q1QQQ3/4K3 w - - 0 1"),
        ("extreme", "7k/5pp1/6p1/Q1Q1Q3/1Q1Q1Q2/Q1Q1Q3/R5R1/4K3 w - - 0 1"),
        ("extreme", "6k1/5ppp/8/8/Q1Q1Q3/1Q1Q1Q2/Q1Q1Q3/R3K2R w KQ - 0 1"),
        ("extreme", "7k/5ppp/8/8/Q1Q1Q3/1Q1Q1Q2/Q1Q1Q3/2B1K1B1 b - - 0 1"),
        # Exact t==0 / zero-taper & symmetry stress
        ("zero_sym", "4k3/8/8/8/8/8/8/4K3 w - - 0 1"),
        ("zero_sym", "4k3/3b4/8/8/8/8/3B4/4K3 w - - 0 1"),
        ("zero_sym", "4k3/3n4/8/8/8/8/3N4/4K3 w - - 0 1"),
        ("zero_sym", "4k3/3r4/8/8/8/8/3R4/4K3 w - - 0 1"),
        ("zero_sym", "4k3/3n4/8/8/8/8/3R4/4K3 w - - 0 1"),
        ("zero_sym", "4k3/2b5/8/8/8/8/5B2/4K3 w - - 0 1"),
        ("zero_sym", "4k3/pp6/8/8/8/8/PP6/4K3 w - - 0 1"),
        ("zero_sym", "4k3/p6p/8/8/8/8/P6P/4K3 b - - 0 1"),
        # Registered / specialized endgames & MaterialEntry pawnless 0/4/14 scaling
        ("endgame", "4k3/8/8/8/8/8/4P3/4K3 w - - 0 1"),
        ("endgame", "k7/8/8/8/8/2B1N3/8/4K3 w - - 0 1"),
        ("endgame", "4k3/8/8/8/8/8/2NN4/4K3 w - - 0 1"),
        ("endgame", "4k3/p7/8/8/8/8/2NN4/4K3 w - - 0 1"),
        ("endgame", "4k3/8/8/8/8/8/1p6/K1Q5 w - - 0 1"),
        ("endgame", "4k3/3r4/8/8/8/8/3Q4/4K3 w - - 0 1"),
        ("endgame", "4k3/3b4/8/8/8/8/3R4/4K3 w - - 0 1"),
        ("endgame", "4k3/3n4/8/8/8/8/3R4/4K3 w - - 0 1"),
        ("endgame", "4k3/3p4/8/8/8/8/3R4/4K3 w - - 0 1"),
        ("endgame", "4k3/3r4/8/3P4/8/8/3R4/4K3 w - - 0 1"),
        ("endgame", "4k3/3b4/8/3P4/8/8/3R4/4K3 w - - 0 1"),
        ("endgame", "4k3/3b4/8/3P4/8/8/2B5/4K3 w - - 0 1"),
        ("endgame", "4k3/3n4/8/3P4/8/8/2B5/4K3 w - - 0 1"),
        ("endgame", "4k3/3b4/8/2PP4/8/8/2B5/4K3 w - - 0 1"),
        ("endgame", "4k3/3r1p2/8/2PP4/8/8/3R4/4K3 w - - 0 1"),
        ("endgame", "4k3/3p4/8/3P4/8/8/8/4K3 w - - 0 1"),
        ("endgame", "4k3/8/8/2PP4/8/8/2B5/4K3 w - - 0 1"),
        ("endgame", "4k3/3r1p2/8/8/8/8/3Q4/4K3 w - - 0 1"),
        ("endgame", "4k3/2b2p2/8/8/8/8/3R4/4K3 w - - 0 1"),
        ("endgame", "4k3/2nb4/8/8/8/8/2BB4/4K3 w - - 0 1"),
        ("endgame", "4k3/2b5/8/8/8/8/2RN4/4K3 w - - 0 1"),
        ("endgame", "4k3/2r5/8/8/8/8/2RB4/4K3 w - - 0 1"),
        # Opposite-colored bishops (pure and with pieces), rook 36, queen 37+3m
        ("scale_gen", "6k1/5p2/4b1p1/3P2P1/2P5/4B3/6K1/8 w - - 0 1"),
        ("scale_gen", "6k1/8/4b3/2PPP3/8/4B3/6K1/8 w - - 0 1"),
        ("scale_gen", "3r2k1/5p2/4b1p1/3P2P1/2P5/4B3/3R2K1/8 w - - 0 1"),
        ("scale_gen", "8/5pk1/5p2/5P2/7r/7R/5PK1/8 w - - 0 1"),
        ("scale_gen", "8/5pk1/8/5P1P/7r/7R/6K1/8 w - - 0 1"),
        ("scale_gen", "6k1/5ppp/4b3/8/8/3Q4/5PPP/6K1 w - - 0 1"),
        ("scale_gen", "6k1/5ppp/3nbn2/8/8/3Q4/5PPP/6K1 w - - 0 1"),
        # Trapped rook (castling & non-castling), bishop long diagonal, bishop x-ray pawns, bad bishop
        ("pieces", "rnbq1rk1/pppp1ppp/5n2/4p3/4P3/5N2/PPPP1PPP/RNBQ1K1R w - - 0 1"),
        ("pieces", "rnbq1rk1/pppp1ppp/5n2/4p3/4P3/5N2/PPPP1PPP/RNBQK2R w KQ - 0 1"),
        ("pieces", "r3k2r/ppp2ppp/2n2n2/3pp3/3PP3/2N2N2/PPP2PPP/R1K4R w - - 0 1"),
        ("pieces", "1r2k2r/ppp2ppp/2n2n2/3pp3/3PP3/2N2N2/PPP2PPP/1K5R w - - 0 1"),
        ("pieces", "6k1/5p1p/4p1p1/3p4/8/2P5/1B3PPP/6K1 w - - 0 1"),
        ("pieces", "6k1/pp3ppp/2p5/3p4/4P3/5P2/PP3BPP/6K1 w - - 0 1"),
        ("pieces", "r1b2rk1/pp2qppp/2n1p3/3pP3/3P4/2PB1N2/PP3PPP/R2Q1RK1 w - - 0 1"),
        ("pieces", "2r1r1k1/pp1q1ppp/2n1pn2/3p4/3P4/2NBPN2/PP3PPP/2RQR1K1 w - - 0 1"),
        # Outposts, reachable outposts, minor behind pawn, king protector
        ("pieces", "r2q1rk1/pp3ppp/2p1bn2/3pN3/3P4/2N1P3/PP3PPP/R2Q1RK1 w - - 0 1"),
        ("pieces", "r2q1rk1/1p3ppp/p1p1bn2/3p4/3P4/2N1P3/PP1B1PPP/R2Q1RK1 w - - 0 1"),
        ("pieces", "r2q1rk1/pp3ppp/2n1b3/3pB3/3P4/2P1P3/PP3PPP/R2Q1RK1 w - - 0 1"),
        # Pawn structure: isolated, doubled, backward, phalanx, supported, blocked r5/r6, weak lever, weak unopposed, candidate passed
        ("pawns", "4k3/p1p2p1p/8/1p1pP1p1/1P1P2P1/8/P4P1P/4K3 w - - 0 1"),
        ("pawns", "4k3/2p2p2/2p5/3pP3/2P5/2P5/5P2/4K3 w - - 0 1"),
        ("pawns", "4k3/p4p2/1p2pP2/1P2P3/8/8/5P2/4K3 w - - 0 1"),
        ("pawns", "4k3/4p3/3pPp2/3P1P2/8/8/8/4K3 w - - 0 1"),
        ("pawns", "4k3/1p1p1p2/2P1P3/1P3P2/8/8/8/4K3 w - - 0 1"),
        ("pawns", "4k3/p3p2p/1p1p1p2/1P1P1P2/2P3P1/8/8/4K3 w - - 0 1"),
        ("pawns", "4k3/1p6/p1p5/1P6/P1P5/8/8/4K3 w - - 0 1"),
        ("pawns", "4k3/1pp5/8/pP6/P7/8/8/4K3 w - - 0 1"),
        # King safety: shelter/storm on all files, blocked storm, castling rights, pawnless flank, multiple safe/unsafe checks, discovered-check blockers
        ("king", "r3k2r/ppp2ppp/2n1bn2/3qp3/3P4/2N1BN2/PPP1QPPP/R3K2R w KQkq - 0 1"),
        ("king", "r3k2r/ppp2ppp/2n1bn2/3qp3/3P4/2N1BN2/PPP1QPPP/R3K2R w Kq - 0 1"),
        ("king", "r3k2r/ppp2ppp/2n1bn2/3qp3/3P4/2N1BN2/PPP1QPPP/R3K2R w Qk - 0 1"),
        ("king", "r4rk1/pp2bppp/2n1p3/3pP1N1/3P2Q1/2N5/PPP2PPP/R4RK1 w - - 0 1"),
        ("king", "2r2rk1/pp3p1p/3p2pQ/4p1N1/2B1P3/2P5/PP3PPP/R4RK1 w - - 0 1"),
        ("king", "5rk1/pp3p1p/3pb1pQ/4p1N1/2B1P1n1/2P2R2/PP3PPP/5RK1 w - - 0 1"),
        ("king", "4r1k1/5ppp/8/4n3/4B3/8/5PPP/4R1K1 w - - 0 1"),
        ("king", "2r3k1/pp3ppp/8/3b4/4n3/2Q2N2/PP3PPP/2R3K1 w - - 0 1"),
        ("king", "6k1/5p2/5Pp1/6P1/7P/8/8/6K1 w - - 0 1"),
        ("king", "k7/pp6/1P6/P7/8/8/6PP/6K1 w - - 0 1"),
        # Threats: hanging, weak queen, knight on queen, slider on queen, threat by pawn push, restricted, threat by king, rank-3 pawn threats
        ("threats", "r1bq1rk1/ppp2ppp/2n2n2/3pp3/1b1PP3/2N2N2/PPP1BPPP/R1BQ1RK1 w - - 0 1"),
        ("threats", "2r2rk1/pp2qppp/2n1pn2/3p4/1b1P1B2/2N1PN2/PPQ1BPPP/2R2RK1 w - - 0 1"),
        ("threats", "3r2k1/pp3ppp/2n1q3/3pP3/3P1n2/2P2N2/PP1Q1PPP/3R2K1 w - - 0 1"),
        ("threats", "r3k2r/pp1n1ppp/2p1q3/3pP3/3P4/2NB4/PPQ2PPP/R3K2R w KQkq - 0 1"),
        ("threats", "4k3/8/3p4/4n3/3P4/4K3/8/8 w - - 0 1"),
        ("threats", "4k3/8/8/3b4/4N3/3K4/8/8 w - - 0 1"),
        # Passed pawns: ranks 2..7, files a..h, rook/queen behind, defended, blocked
        ("passed", "6k1/1P6/8/8/8/8/1r6/1R4K1 w - - 0 1"),
        ("passed", "6k1/8/1P6/8/8/8/1R6/1r4K1 w - - 0 1"),
        ("passed", "6k1/8/8/1P6/2P5/8/8/6K1 w - - 0 1"),
        ("passed", "6k1/2n5/2P5/3P4/8/8/8/6K1 w - - 0 1"),
        ("passed", "4r1k1/4P3/4K3/8/8/8/4R3/8 w - - 0 1"),
        ("passed", "5k2/p6P/8/8/8/8/P6p/5K2 w - - 0 1"),
        # Space: high npm (>=12222) with blocked pawns and deep behind-pawn squares
        ("space", "r1bq1rk1/pp1n1pbp/2pp1np1/4p3/2PPP3/2N1BP2/PP1QN1PP/R3KB1R w KQ - 0 1"),
        ("space", "r1bq1rk1/pp2bppp/2nppn2/2p5/2PPP3/2N2N2/PP2BPPP/R1BQ1RK1 w - - 0 1"),
        ("space", "r2q1rk1/pp2bppp/2n1pn2/2ppP3/3P4/2P2N2/PP1NBPPP/R1BQ1RK1 w - - 0 1"),
        # Lazy exit 1 and Lazy exit 2 triggers
        ("lazy", "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"),
        ("lazy", "4k3/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQ - 0 1"),
        ("lazy", "rnb1kbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"),
        ("lazy", "rnbqk1nr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"),
        ("lazy", "r1bqkbnr/pppp1ppp/2n5/4p3/2B1P3/5Q2/PPPP1PPP/RNB1K1NR w KQkq - 0 1"),
        ("lazy", "4k3/pp3ppp/8/8/8/2B2N2/PP3PPP/R2Q1RK1 w - - 0 1"),
    ]
    return [(src, normalize_fen_rule50_zero(fen)) for src, fen in raw]


def harvest_pgn_fens(
    pgn_paths: list[pathlib.Path],
    per_band: int,
    seed: int,
    seen_keys: set[str],
) -> list[tuple[str, str, str]]:
    """Harvest stratified quiet non-check game positions from Phase A PGNs."""
    try:
        import chess
        import chess.pgn
    except ImportError as exc:
        raise RuntimeError(
            "Harvesting PGNs requires python-chess (e.g. d:/code/basilisk/.venv/Scripts/python.exe)"
        ) from exc

    rng = random.Random(seed)
    buckets: dict[str, list[tuple[str, str]]] = {
        "45+": [],
        "25-44": [],
        "10-24": [],
        "0-9": [],
    }
    # Oversample slightly before filtering so every band comfortably exceeds target
    pool_limit = int(per_band * 1.45)

    for pgn_path in pgn_paths:
        if not pgn_path.is_file():
            continue
        source_tag = pgn_path.parent.name
        with pgn_path.open("r", encoding="utf-8", errors="replace") as fh:
            game_idx = 0
            while True:
                if all(len(v) >= pool_limit for v in buckets.values()):
                    break
                game = chess.pgn.read_game(fh)
                if game is None:
                    break
                game_idx += 1
                board = game.board()
                ply = 0
                for move in game.mainline_moves():
                    board.push(move)
                    ply += 1
                    if ply < 8:
                        continue
                    if board.is_check() or board.is_game_over():
                        continue
                    fen = normalize_fen_rule50_zero(board.fen())
                    band = npm_manta_band(fen)
                    # Sample more densely in rarer low-material bands so 0-9 fills quickly
                    keep_prob = 0.35 if band == "0-9" else (0.18 if band == "10-24" else 0.08)
                    if rng.random() > keep_prob:
                        continue
                    key = board_key(fen)
                    if key in seen_keys:
                        continue
                    if len(buckets[band]) < pool_limit:
                        seen_keys.add(key)
                        buckets[band].append((source_tag, fen))

    selected: list[tuple[str, str, str]] = []
    for band in ("45+", "25-44", "10-24", "0-9"):
        items = buckets[band]
        rng.shuffle(items)
        for src, fen in items[:per_band]:
            selected.append((src, band, fen))
    return selected


def generate_fixture(args: argparse.Namespace) -> int:
    ref_bin = pathlib.Path(args.ref_bin).resolve()
    orig_bin = pathlib.Path(args.orig_bin).resolve()
    patch_path = pathlib.Path(args.patch).resolve()
    tsv_path = pathlib.Path(args.tsv).resolve()
    manifest_path = pathlib.Path(args.manifest).resolve()

    for p in (ref_bin, orig_bin, patch_path):
        if not p.is_file():
            print(f"sf11_reference: ERROR: missing required local file {p}", file=sys.stderr)
            return 2

    # 1. Verify producer bench identity against unmodified sf-9587eeeb
    orig_nodes = run_sf_bench_nodes(orig_bin)
    ref_nodes = run_sf_bench_nodes(ref_bin)
    if orig_nodes != ref_nodes:
        print(
            f"sf11_reference: ERROR: bench mismatch: orig={orig_nodes} vs ref={ref_nodes}",
            file=sys.stderr,
        )
        return 1
    print(f"sf11_reference: producer bench verified identical ({ref_nodes} nodes)")

    # 2. Collect candidate FENs (append-only preservation if existing TSV exists)
    try:
        import chess as pychess
    except ImportError:
        pychess = None

    rows_meta: list[tuple[str, str, str]] = []
    seen_keys: set[str] = set()

    def add_fen(src: str, fen: str, also_mirror: bool = False) -> None:
        norm = normalize_fen_rule50_zero(fen)
        if pychess is not None:
            b = pychess.Board(norm)
            if not b.is_valid():
                raise ValueError(f"Invalid FEN in {src}: {norm}")
        k = board_key(norm)
        if k not in seen_keys:
            seen_keys.add(k)
            rows_meta.append((src, npm_manta_band(norm), norm))
        if also_mirror:
            mf = mirror_fen_color_rank(norm)
            mk = board_key(mf)
            if mk not in seen_keys:
                seen_keys.add(mk)
                rows_meta.append((f"{src}_mirror", npm_manta_band(mf), mf))

    # Frozen cohorts & nps_positions_v1
    for fen in load_cohorts_fens():
        add_fen("cohorts", fen, also_mirror=False)
    for fen in load_nps_fens():
        add_fen("nps_v1", fen, also_mirror=False)

    # Curated coverage + exact color+rank mirrors
    for src, fen in crafted_coverage_fens():
        add_fen(src, fen, also_mirror=True)

    # Harvest stratified game positions from Phase A PGNs
    pgn_paths = [pathlib.Path(p) for p in args.pgns]
    game_rows = harvest_pgn_fens(
        pgn_paths=pgn_paths,
        per_band=args.per_band,
        seed=args.seed,
        seen_keys=seen_keys,
    )
    rows_meta.extend(game_rows)

    # Add mirrors of a stratified 200-row sample of game rows so symmetry has rich real-game pairs too
    rng = random.Random(args.seed + 1)
    sample_mirrors = rng.sample(game_rows, min(400, len(game_rows)))
    for src, _band, fen in sample_mirrors:
        mf = mirror_fen_color_rank(fen)
        mk = board_key(mf)
        if mk not in seen_keys:
            seen_keys.add(mk)
            rows_meta.append((f"{src}_mirror", npm_manta_band(mf), mf))

    print(f"sf11_reference: evaluating {len(rows_meta)} candidate FENs via {ref_bin.name}...")
    fens_only = [r[2] for r in rows_meta]
    results = evaluate_batch_sf(ref_bin, fens_only)

    # Filter out any in-check positions (e.g., 1 in-check cohort case, 9 in-check nps_v1 cases)
    final_rows: list[tuple[str, str, str, list[int]]] = []
    skipped_check = 0
    for (src, band, fen), (vals, evalraw) in zip(rows_meta, results):
        if vals is None:
            skipped_check += 1
            continue
        assert evalraw is not None
        if vals[-1] != evalraw:
            print(
                f"sf11_reference: ERROR: final_evalraw mismatch on {fen}: "
                f"ref={vals[-1]} vs evalraw={evalraw}",
                file=sys.stderr,
            )
            return 1
        final_rows.append((src, band, fen, vals))

    # Append-only guard if TSV already exists and --allow-overwrite is not set
    if tsv_path.is_file() and not args.allow_overwrite:
        old_lines = tsv_path.read_text(encoding="utf-8").splitlines()
        if len(old_lines) > 1:
            old_fens = [ln.split("\t")[2] for ln in old_lines[1:]]
            new_fens = [r[2] for r in final_rows]
            if new_fens[: len(old_fens)] != old_fens:
                print(
                    "sf11_reference: ERROR: existing TSV is append-only; refusing non-append overwrite "
                    "(pass --allow-overwrite only when recreating before first freeze)",
                    file=sys.stderr,
                )
                return 1

    tsv_path.parent.mkdir(parents=True, exist_ok=True)
    with tsv_path.open("w", encoding="utf-8", newline="\n") as fh:
        fh.write("\t".join(HEADER_COLUMNS) + "\n")
        for src, band, fen, vals in final_rows:
            fh.write(f"{src}\t{band}\t{fen}\t" + "\t".join(str(v) for v in vals) + "\n")

    band_counts = Counter(r[1] for r in final_rows)
    source_counts = Counter(r[0] for r in final_rows)
    specialised_count = sum(1 for r in final_rows if r[3][0] == 1)
    registered_count = sum(1 for r in final_rows if r[3][1] == 1)
    lazy1_count = sum(1 for r in final_rows if r[3][2] == 1)
    lazy2_count = sum(1 for r in final_rows if r[3][2] == 2)
    scalefn_count = sum(1 for r in final_rows if r[3][37] == 1)
    layer_silent_sf = sum(
        1 for r in final_rows if r[3][0] == 0 and r[3][1] == 0 and r[3][37] == 0
    )

    manifest = {
        "schema": SCHEMA_VERSION,
        "donor_commit": DONOR_COMMIT,
        "producer_bench_nodes": ref_nodes,
        "local_patch_sha256": sha256_file(patch_path),
        "tsv_file": tsv_path.relative_to(ROOT).as_posix(),
        "tsv_sha256": sha256_file(tsv_path),
        "row_count": len(final_rows),
        "skipped_in_check": skipped_check,
        "int_column_count": len(INT_COLUMNS),
        "columns": HEADER_COLUMNS,
        "band_counts": dict(sorted(band_counts.items())),
        "source_counts": dict(sorted(source_counts.items())),
        "summary_flags": {
            "specialised": specialised_count,
            "registered": registered_count,
            "lazy1": lazy1_count,
            "lazy2": lazy2_count,
            "scalefn": scalefn_count,
            "sf_layer_silent": layer_silent_sf,
            "sf_layer_silent_pct": round(100.0 * layer_silent_sf / max(1, len(final_rows)), 2),
        },
        "seed": args.seed,
    }
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

    print(
        f"sf11_reference: WROTE {len(final_rows)} rows (skipped {skipped_check} in-check) -> "
        f"{tsv_path.relative_to(ROOT).as_posix()} (sha256={manifest['tsv_sha256'][:16]}...)"
    )
    print(f"  bands: {dict(sorted(band_counts.items()))}")
    print(f"  flags: {manifest['summary_flags']}")
    return 0


def verify_fixture(args: argparse.Namespace) -> int:
    tsv_path = pathlib.Path(args.tsv).resolve()
    manifest_path = pathlib.Path(args.manifest).resolve()
    if not tsv_path.is_file() or not manifest_path.is_file():
        print("sf11_reference: ERROR: fixture TSV or manifest missing", file=sys.stderr)
        return 1

    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    actual_sha = sha256_file(tsv_path)
    if manifest.get("tsv_sha256") != actual_sha:
        print(
            f"sf11_reference: ERROR: TSV sha256 mismatch: manifest={manifest.get('tsv_sha256')} "
            f"actual={actual_sha}",
            file=sys.stderr,
        )
        return 1

    lines = tsv_path.read_text(encoding="utf-8").splitlines()
    if not lines:
        print("sf11_reference: ERROR: empty TSV", file=sys.stderr)
        return 1

    header = lines[0].split("\t")
    if header != HEADER_COLUMNS:
        print("sf11_reference: ERROR: header column mismatch", file=sys.stderr)
        return 1

    row_count = len(lines) - 1
    if row_count != manifest.get("row_count"):
        print(
            f"sf11_reference: ERROR: row_count mismatch: manifest={manifest.get('row_count')} "
            f"actual={row_count}",
            file=sys.stderr,
        )
        return 1
    if row_count < 12000:
        print(f"sf11_reference: ERROR: row_count {row_count} < 12000", file=sys.stderr)
        return 1

    seen_fens: set[str] = set()
    for idx, line in enumerate(lines[1:], start=2):
        cols = line.split("\t")
        if len(cols) != len(HEADER_COLUMNS):
            print(f"sf11_reference: ERROR: line {idx} has {len(cols)} cols", file=sys.stderr)
            return 1
        fen = cols[2]
        fen_parts = fen.split()
        if len(fen_parts) != 6 or fen_parts[4] != "0":
            print(f"sf11_reference: ERROR: line {idx} invalid/non-zero rule50 FEN: {fen}", file=sys.stderr)
            return 1
        if fen in seen_fens:
            print(f"sf11_reference: ERROR: duplicate FEN at line {idx}: {fen}", file=sys.stderr)
            return 1
        seen_fens.add(fen)
        for raw_val in cols[3:]:
            int(raw_val)

    # Optional live producer re-verification if --recheck-producer is passed
    if args.recheck_producer:
        ref_bin = pathlib.Path(args.ref_bin).resolve()
        patch_path = pathlib.Path(args.patch).resolve()
        if not ref_bin.is_file() or not patch_path.is_file():
            print("sf11_reference: ERROR: --recheck-producer requires local ref binary and patch", file=sys.stderr)
            return 1
        patch_sha = sha256_file(patch_path)
        if patch_sha != manifest.get("local_patch_sha256"):
            print("sf11_reference: ERROR: local patch sha256 mismatch", file=sys.stderr)
            return 1
        fens = [ln.split("\t")[2] for ln in lines[1:]]
        results = evaluate_batch_sf(ref_bin, fens)
        for idx, (ln, (vals, evalraw)) in enumerate(zip(lines[1:], results), start=2):
            expected = [int(x) for x in ln.split("\t")[3:]]
            if vals != expected or vals[-1] != evalraw:
                print(f"sf11_reference: ERROR: producer mismatch at line {idx}", file=sys.stderr)
                return 1
        print(f"sf11_reference: live producer recheck matched all {row_count} rows")

    print(
        f"sf11_reference: PASS ({row_count} rows, {len(INT_COLUMNS)} int fields, "
        f"sha256={actual_sha[:16]}...)"
    )
    return 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Generate or verify the sf_11 parity fixture.")
    mode = ap.add_mutually_exclusive_group(required=True)
    mode.add_argument("--generate", action="store_true", help="Generate TSV and manifest.")
    mode.add_argument("--verify", action="store_true", help="Verify TSV and manifest integrity.")
    ap.add_argument("--tsv", default=str(DEFAULT_TSV))
    ap.add_argument("--manifest", default=str(DEFAULT_MANIFEST))
    ap.add_argument("--ref-bin", default=str(DEFAULT_REF_BIN))
    ap.add_argument("--orig-bin", default=str(DEFAULT_ORIG_BIN))
    ap.add_argument("--patch", default=str(DEFAULT_PATCH))
    ap.add_argument("--pgns", nargs="*", default=[str(p) for p in DEFAULT_PGNS])
    ap.add_argument("--per-band", type=int, default=2850)
    ap.add_argument("--seed", type=int, default=20261207)
    ap.add_argument("--allow-overwrite", action="store_true")
    ap.add_argument("--recheck-producer", action="store_true")
    args = ap.parse_args(argv)
    if args.generate:
        return generate_fixture(args)
    return verify_fixture(args)


if __name__ == "__main__":
    raise SystemExit(main())
