"""Tests for A.4.4 conversion audit, tactical suite runner, and cross-engine bench/rate meters."""

from __future__ import annotations

import pathlib
import sys
import unittest

DIAG_DIR = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(DIAG_DIR))

import bench_meters  # noqa: E402
import conversion_audit as ca  # noqa: E402
import suite_runner  # noqa: E402


class ConversionAuditTests(unittest.TestCase):
    def test_persistent_advantage_draw_and_lone_minor_exclusion(self):
        # White starts a rook up and shuffles 14 plies -> thrown away draw.
        pgn_rook_up = """
[White "Manta"]
[Black "Opp"]
[Result "1/2-1/2"]
[Termination "threefold"]
[SetUp "1"]
[FEN "4k3/8/8/8/8/8/4R3/4K3 w - - 0 1"]

1. Kd1 Kd8 2. Kc1 Kc8 3. Kb1 Kb8 4. Ka1 Ka8 5. Kb1 Kb8 6. Kc1 Kc8 7. Kd1 Kd8 1/2-1/2
"""
        games = list(ca.parse_pgn_games(pgn_rook_up))
        summary = ca.audit(iter(games), "Manta", None, exclude_lone_minor=True)
        self.assertEqual(summary["thrown_away"], 1)
        self.assertEqual(summary["counts"]["draw_after_persistent_advantage_endgame"], 1)

        # White has lone bishop vs bare king (KB vs K) -> excluded by default, counted when --no-exclude-lone-minor.
        pgn_lone_minor = """
[White "Manta"]
[Black "Opp"]
[Result "1/2-1/2"]
[Termination "insufficient"]
[SetUp "1"]
[FEN "4k3/8/8/8/8/8/4B3/4K3 w - - 0 1"]

1. Kd1 Kd8 2. Kc1 Kc8 3. Kb1 Kb8 4. Ka1 Ka8 5. Kb1 Kb8 6. Kc1 Kc8 7. Kd1 Kd8 1/2-1/2
"""
        games_kb = list(ca.parse_pgn_games(pgn_lone_minor))
        s_excl = ca.audit(iter(games_kb), "Manta", None, exclude_lone_minor=True)
        self.assertEqual(s_excl["thrown_away"], 0)
        self.assertEqual(s_excl["counts"]["excused_by_lone_minor_only"], 1)
        s_incl = ca.audit(iter(games_kb), "Manta", None, exclude_lone_minor=False)
        self.assertEqual(s_incl["thrown_away"], 1)

    def test_san_replay_handles_castling_en_passant_and_promotion(self):
        board = ca.MiniBoard("r3k2r/pPppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1")
        board.push_san("O-O")
        self.assertEqual(board.squares[6], "K")
        self.assertEqual(board.squares[5], "R")
        board2 = ca.MiniBoard("4k3/4P3/8/3pP3/8/8/8/4K3 w - d6 0 1")
        board2.push_san("exd6")
        self.assertEqual(board2.squares[35], "")  # captured d5 pawn
        self.assertEqual(board2.squares[43], "P")  # landing d6
        board3 = ca.MiniBoard("4k3/P7/8/8/8/8/8/4K3 w - - 0 1")
        board3.push_san("a8=Q+")
        self.assertEqual(board3.squares[56], "Q")


class SuiteRunnerTests(unittest.TestCase):
    def test_canary_epd_parses_and_resolves_all_bm_to_uci(self):
        epd = DIAG_DIR / "canary_v1.epd"
        lines = [ln for ln in epd.read_text(encoding="utf-8").splitlines() if ln.strip() and not ln.startswith("#")]
        self.assertEqual(len(lines), 16)
        for idx, ln in enumerate(lines, start=1):
            pos = suite_runner.parse_epd_line(ln, idx)
            self.assertIsNotNone(pos)
            assert pos is not None
            self.assertTrue(pos["bm"])
            for san in pos["bm"]:
                uci = suite_runner.san_to_uci(pos["fen"], san)
                self.assertRegex(uci, suite_runner.UCI_MOVE_RE)

    def test_score_position_bm_and_am(self):
        pos_bm = suite_runner.parse_epd_line(
            '2rr3k/pp3pp1/1nnqbN1p/3pN3/2pP4/2P3Q1/PPB4P/R4RK1 w - - bm Qg6; id "WAC.001";', 1
        )
        assert pos_bm is not None
        self.assertTrue(suite_runner.score_position(pos_bm, "g3g6")["passed"])
        self.assertFalse(suite_runner.score_position(pos_bm, "g3g4")["passed"])

        pos_am = suite_runner.parse_epd_line('4k3/8/8/8/8/8/4P3/4K3 w - - am e4; id "AM.1";', 2)
        assert pos_am is not None
        self.assertFalse(suite_runner.score_position(pos_am, "e2e4")["passed"])
        self.assertTrue(suite_runner.score_position(pos_am, "e2e3")["passed"])


class BenchMetersTests(unittest.TestCase):
    def test_parse_search_observe_rates_accumulates_denominators(self):
        sample = (
            "case=c1 nodes=1000 main=700 qsearch=300 tt_hit=120/200 lmr_research=15/100\n"
            "case=c2 nodes=2000 main=1500 qsearch=500 tt_hit=280/400 lmr_research=25/100\n"
        )
        res = bench_meters.parse_search_observe_rates(sample)
        self.assertEqual(res["cases"], 2)
        self.assertAlmostEqual(res["rates"]["qsearch_share"]["value"], 800 / 3000, places=4)
        self.assertAlmostEqual(res["rates"]["tt_hit"]["value"], 400 / 600, places=4)
        self.assertAlmostEqual(res["rates"]["lmr_research"]["value"], 40 / 200, places=4)


if __name__ == "__main__":
    unittest.main()
