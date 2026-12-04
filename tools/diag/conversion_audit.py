#!/usr/bin/env python3
"""Count games thrown away after a persistent material advantage (PGN-portable).

Adapted from Rarog's `tools/diag/conversion_audit.py`. Counts draws and losses
after holding at least a minor piece (+3 pawns) for 12 consecutive plies, with
endgame split (non-pawn material <= 26) and lone-minor exclusion (KB/KN vs K).

Pure Python stdlib (no `python-chess` dependency required) with full SAN/FEN
board replay (captures, castling, en passant, promotions, pin/path disambiguation).

Usage:
    python tools/diag/conversion_audit.py --pgn games.pgn \\
        --engine "Manta 1.3.0-dev" \\
        [--opponents "Critter 1.6a" "Houdini 3"] \\
        [--json local/tools/results/conversion.json]
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path
from typing import Iterator

PIECE_VALUE = {"P": 1, "N": 3, "B": 3, "R": 5, "Q": 9}
PERSIST_PLIES = 12
MIN_ADVANTAGE = 3
ENDGAME_NPM = 26

START_FEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
TAG_RE = re.compile(r'^\[(\w+)\s+"(.*)"\]\s*$')
SAN_RE = re.compile(
    r"^(?:(?P<castle>O-O-O|O-O|0-0-0|0-0)|"
    r"(?P<piece>[NBRQK])?(?P<from_file>[a-h])?(?P<from_rank>[1-8])?"
    r"(?P<capture>x)?(?P<to>[a-h][1-8])(?:=(?P<promo>[NBRQ]))?)"
    r"[+#!?]*$"
)


class MiniBoard:
    """Minimal legal-enough SAN chess board for exact PGN material tracking."""

    def __init__(self, fen: str = START_FEN):
        self.squares: list[str] = [""] * 64
        parts = fen.split()
        ranks = parts[0].split("/")
        for r_idx, rank_str in enumerate(ranks):
            rank = 7 - r_idx
            file_idx = 0
            for ch in rank_str:
                if ch.isdigit():
                    file_idx += int(ch)
                else:
                    self.squares[rank * 8 + file_idx] = ch
                    file_idx += 1
        self.white_to_move = (parts[1] == "w") if len(parts) > 1 else True
        self.ep_sq: int | None = None
        if len(parts) > 3 and parts[3] != "-":
            self.ep_sq = self._sq(parts[3])

    @staticmethod
    def _sq(name: str) -> int:
        return (int(name[1]) - 1) * 8 + (ord(name[0]) - ord("a"))

    def _is_own(self, piece: str, white: bool) -> bool:
        return bool(piece) and (piece.isupper() if white else piece.islower())

    def _ray_clear(self, src: int, dst: int) -> bool:
        sf, sr = src & 7, src >> 3
        df, dr = dst & 7, dst >> 3
        step_f = (df > sf) - (df < sf)
        step_r = (dr > sr) - (dr < sr)
        f, r = sf + step_f, sr + step_r
        while (f, r) != (df, dr):
            if self.squares[r * 8 + f]:
                return False
            f += step_f
            r += step_r
        return True

    def _can_reach(self, piece_upper: str, src: int, dst: int, white: bool, is_capture: bool) -> bool:
        sf, sr = src & 7, src >> 3
        df, dr = dst & 7, dst >> 3
        af, ar = abs(df - sf), abs(dr - sr)
        if piece_upper == "N":
            return (af, ar) in ((1, 2), (2, 1))
        if piece_upper == "B":
            return af == ar and af > 0 and self._ray_clear(src, dst)
        if piece_upper == "R":
            return (af == 0 or ar == 0) and (af + ar > 0) and self._ray_clear(src, dst)
        if piece_upper == "Q":
            return ((af == ar) or (af == 0 or ar == 0)) and (af + ar > 0) and self._ray_clear(src, dst)
        if piece_upper == "K":
            return max(af, ar) == 1
        if piece_upper == "P":
            direction = 1 if white else -1
            if is_capture:
                return (dr - sr) == direction and af == 1
            if sf != df:
                return False
            if (dr - sr) == direction and not self.squares[dst]:
                return True
            start_rank = 1 if white else 6
            mid = (sr + direction) * 8 + sf
            if sr == start_rank and (dr - sr) == 2 * direction and not self.squares[mid] and not self.squares[dst]:
                return True
            return False
        return False

    def _king_attacked(self, white: bool) -> bool:
        king_ch = "K" if white else "k"
        try:
            ksq = self.squares.index(king_ch)
        except ValueError:
            return False
        enemy_white = not white
        for sq, p in enumerate(self.squares):
            if not self._is_own(p, enemy_white):
                continue
            pu = p.upper()
            if pu == "P":
                sf, sr = sq & 7, sq >> 3
                kf, kr = ksq & 7, ksq >> 3
                direction = 1 if enemy_white else -1
                if kr - sr == direction and abs(kf - sf) == 1:
                    return True
            elif self._can_reach(pu, sq, ksq, enemy_white, True):
                return True
        return False

    def push_san(self, san: str) -> None:
        m = SAN_RE.match(san.strip())
        if not m:
            raise ValueError(f"Unrecognized SAN move: {san!r}")
        white = self.white_to_move
        castle = m.group("castle")
        if castle:
            rank = 0 if white else 7
            king = "K" if white else "k"
            rook = "R" if white else "r"
            if castle in ("O-O", "0-0"):
                self.squares[rank * 8 + 4] = ""
                self.squares[rank * 8 + 7] = ""
                self.squares[rank * 8 + 6] = king
                self.squares[rank * 8 + 5] = rook
            else:
                self.squares[rank * 8 + 4] = ""
                self.squares[rank * 8 + 0] = ""
                self.squares[rank * 8 + 2] = king
                self.squares[rank * 8 + 3] = rook
            self.ep_sq = None
            self.white_to_move = not white
            return

        piece_upper = m.group("piece") or "P"
        want_piece = piece_upper if white else piece_upper.lower()
        dst = self._sq(m.group("to"))
        from_file = ord(m.group("from_file")) - ord("a") if m.group("from_file") else None
        from_rank = int(m.group("from_rank")) - 1 if m.group("from_rank") else None
        is_capture = bool(m.group("capture")) or bool(self.squares[dst])
        promo = m.group("promo")

        candidates: list[int] = []
        for sq, p in enumerate(self.squares):
            if p != want_piece:
                continue
            if from_file is not None and (sq & 7) != from_file:
                continue
            if from_rank is not None and (sq >> 3) != from_rank:
                continue
            if self._can_reach(piece_upper, sq, dst, white, is_capture):
                candidates.append(sq)

        if not candidates:
            raise ValueError(f"No legal source square for SAN {san!r}")

        chosen = candidates[0]
        if len(candidates) > 1:
            # Disambiguate pinned pieces by checking king safety.
            for cand in candidates:
                saved = list(self.squares)
                self._apply(cand, dst, want_piece, piece_upper, is_capture, promo, white)
                in_check = self._king_attacked(white)
                self.squares = saved
                if not in_check:
                    chosen = cand
                    break

        ep_target = None
        if piece_upper == "P" and abs((dst >> 3) - (chosen >> 3)) == 2:
            ep_target = ((dst >> 3) + (chosen >> 3)) // 2 * 8 + (chosen & 7)
        self._apply(chosen, dst, want_piece, piece_upper, is_capture, promo, white)
        self.ep_sq = ep_target
        self.white_to_move = not white

    def _apply(
        self, src: int, dst: int, want_piece: str, piece_upper: str, is_capture: bool, promo: str | None, white: bool
    ) -> None:
        if piece_upper == "P" and is_capture and not self.squares[dst]:
            # En passant capture removes pawn on source rank, destination file.
            self.squares[(src >> 3) * 8 + (dst & 7)] = ""
        self.squares[src] = ""
        if promo:
            self.squares[dst] = promo if white else promo.lower()
        else:
            self.squares[dst] = want_piece

    def material(self, white: bool) -> int:
        total = 0
        for p in self.squares:
            if p and (p.isupper() == white):
                total += PIECE_VALUE.get(p.upper(), 0)
        return total

    def non_pawn_material(self) -> int:
        total = 0
        for p in self.squares:
            if p:
                pu = p.upper()
                if pu in ("N", "B", "R", "Q"):
                    total += PIECE_VALUE[pu]
        return total

    def is_lone_minor(self, white: bool) -> bool:
        own_minors = 0
        for p in self.squares:
            if not p:
                continue
            pu = p.upper()
            if pu == "K":
                continue
            if p.isupper() != white:
                return False
            if pu in ("P", "R", "Q"):
                return False
            if pu in ("N", "B"):
                own_minors += 1
        return own_minors == 1


def parse_pgn_games(text: str) -> Iterator[tuple[dict[str, str], list[str]]]:
    """Yield `(headers, san_moves)` pairs from a PGN string."""
    headers: dict[str, str] = {}
    movetext_lines: list[str] = []
    in_moves = False

    def flush() -> tuple[dict[str, str], list[str]] | None:
        if not headers:
            return None
        raw = " ".join(movetext_lines)
        # Strip brace comments, semicolon comments, and nested RAV variations.
        cleaned = _strip_pgn_annotations(raw)
        moves: list[str] = []
        for tok in cleaned.split():
            if tok in ("1-0", "0-1", "1/2-1/2", "*"):
                continue
            if tok.startswith("$"):
                continue
            if re.match(r"^\d+\.+$", tok):
                continue
            tok = re.sub(r"^\d+\.+", "", tok)
            if tok:
                moves.append(tok)
        return dict(headers), moves

    for line in text.splitlines():
        m = TAG_RE.match(line)
        if m:
            if in_moves and headers:
                item = flush()
                if item is not None:
                    yield item
                headers = {}
                movetext_lines = []
                in_moves = False
            headers[m.group(1)] = m.group(2)
        elif line.strip() == "":
            if headers:
                in_moves = True
        else:
            in_moves = True
            movetext_lines.append(line.strip())

    if headers:
        item = flush()
        if item is not None:
            yield item


def _strip_pgn_annotations(text: str) -> str:
    out: list[str] = []
    brace = 0
    paren = 0
    for ch in text:
        if ch == "{":
            brace += 1
        elif ch == "}":
            brace = max(0, brace - 1)
        elif brace == 0 and ch == "(":
            paren += 1
        elif brace == 0 and ch == ")":
            paren = max(0, paren - 1)
        elif brace == 0 and paren == 0:
            out.append(ch)
    return "".join(out)


def outcome_for(result: str, played_white: bool) -> str:
    if result in ("1/2-1/2", "Draw"):
        return "D"
    if result not in ("1-0", "0-1", "WhiteWin", "BlackWin"):
        return "?"
    white_won = result in ("1-0", "WhiteWin")
    return "W" if white_won == played_white else "L"


def classify_game(headers: dict[str, str], moves: list[str], engine: str, exclude_lone_minor: bool = True) -> dict | None:
    white = headers.get("White", "")
    black = headers.get("Black", "")
    if engine == white:
        color_white = True
    elif engine == black:
        color_white = False
    else:
        return None

    board = MiniBoard(headers.get("FEN", START_FEN))
    run_up = run_down = 0
    had_up = had_up_endgame = had_down = False
    suppressed_lone_minor = False

    for san in moves:
        board.push_san(san)
        advantage = board.material(color_white) - board.material(not color_white)
        run_up = run_up + 1 if advantage >= MIN_ADVANTAGE else 0
        run_down = run_down + 1 if advantage <= -MIN_ADVANTAGE else 0
        if run_up >= PERSIST_PLIES:
            if exclude_lone_minor and board.is_lone_minor(color_white):
                suppressed_lone_minor = True
            else:
                had_up = True
                if board.non_pawn_material() <= ENDGAME_NPM:
                    had_up_endgame = True
        if run_down >= PERSIST_PLIES:
            had_down = True

    return {
        "opponent": black if color_white else white,
        "outcome": outcome_for(headers.get("Result", "*"), color_white),
        "termination": headers.get("Termination", "unknown"),
        "persistent_advantage": had_up,
        "persistent_advantage_endgame": had_up_endgame,
        "persistent_deficit": had_down,
        "lone_minor_window_suppressed": suppressed_lone_minor,
        "final_advantage": board.material(color_white) - board.material(not color_white),
    }


def audit(games: Iterator[tuple[dict[str, str], list[str]]], engine: str, opponents: set[str] | None, exclude_lone_minor: bool) -> dict:
    counts: Counter[str] = Counter()
    by_termination: Counter[str] = Counter()
    for headers, moves in games:
        verdict = classify_game(headers, moves, engine, exclude_lone_minor)
        if verdict is None:
            continue
        if opponents is not None and verdict["opponent"] not in opponents:
            continue

        counts["games"] += 1
        outcome = verdict["outcome"]
        counts[{"W": "wins", "D": "draws", "L": "losses", "?": "unfinished"}[outcome]] += 1

        if outcome == "D" and verdict["persistent_advantage"]:
            counts["draw_after_persistent_advantage"] += 1
            by_termination[verdict["termination"]] += 1
            if verdict["persistent_advantage_endgame"]:
                counts["draw_after_persistent_advantage_endgame"] += 1
        if outcome == "L" and verdict["persistent_advantage"]:
            counts["loss_after_persistent_advantage"] += 1
        if outcome == "D" and verdict["persistent_deficit"]:
            counts["draw_saved_from_persistent_deficit"] += 1
        if outcome == "W" and verdict["persistent_deficit"]:
            counts["win_from_persistent_deficit"] += 1
        if verdict["lone_minor_window_suppressed"]:
            counts["lone_minor_windows_suppressed"] += 1
            if not verdict["persistent_advantage"]:
                counts["excused_by_lone_minor_only"] += 1

    thrown = counts["draw_after_persistent_advantage"] + counts["loss_after_persistent_advantage"]
    return {
        "engine": engine,
        "opponents": sorted(opponents) if opponents else "all",
        "parameters": {
            "persist_plies": PERSIST_PLIES,
            "min_advantage": MIN_ADVANTAGE,
            "endgame_non_pawn_material": ENDGAME_NPM,
            "exclude_lone_minor": exclude_lone_minor,
        },
        "counts": dict(sorted(counts.items())),
        "draw_terminations": dict(sorted(by_termination.items())),
        "thrown_away": thrown,
    }


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def read_pgn_files(paths: list[Path]) -> Iterator[tuple[dict[str, str], list[str]]]:
    for path in paths:
        yield from parse_pgn_games(path.read_text(encoding="utf-8", errors="replace"))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--pgn", required=True, nargs="+", type=Path)
    parser.add_argument("--engine", required=True)
    parser.add_argument("--opponents", nargs="*", default=None)
    parser.add_argument("--no-exclude-lone-minor", dest="exclude_lone_minor", action="store_false")
    parser.add_argument("--json", type=Path)
    args = parser.parse_args(argv)

    for path in args.pgn:
        if not path.exists():
            raise SystemExit(f"PGN not found: {path}")

    summary = audit(
        read_pgn_files(args.pgn),
        args.engine,
        set(args.opponents) if args.opponents else None,
        args.exclude_lone_minor,
    )
    summary["pgn"] = [{"path": str(path).replace("\\", "/"), "sha256": sha256_of(path)} for path in args.pgn]
    summary["generated_utc"] = datetime.now(timezone.utc).isoformat(timespec="seconds")

    counts = summary["counts"]
    print(f"{summary['engine']}: {counts.get('games', 0)} games")
    for key in sorted(counts):
        if key != "games":
            print(f"  {key:<46} {counts[key]}")
    print(f"  {'THROWN AWAY (draws + losses a piece up)':<46} {summary['thrown_away']}")
    if args.json:
        args.json.parent.mkdir(parents=True, exist_ok=True)
        args.json.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
        print(f"\nfrozen summary: {args.json}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
