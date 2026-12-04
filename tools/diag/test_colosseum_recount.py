"""Tests for tools/diag/colosseum_recount.py."""

import json
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import colosseum_recount

NAME = "manta-null"

GAMES = [
    (1, 1, "a", "1-0"),
    (1, 2, "b", "0-1"),
    (2, 1, "a", "1/2-1/2"),
    (2, 2, "b", "1-0"),
]
EXPECTED = [0, 1, 0, 0, 1]


def write_run(
    root,
    *,
    record_pentanomial,
    checkpoint_pentanomial=None,
    journal=True,
    names=(NAME, NAME),
    drop_from_journal=(),
):
    root = pathlib.Path(root)
    pgn, lines = [], []
    for number, (pair, pair_game, white_side, result) in enumerate(GAMES, start=1):
        white, black = (names[0], names[1]) if white_side == "a" else (names[1], names[0])
        pgn.append(
            "\n".join(
                [
                    f'[White "{white}"]',
                    f'[Black "{black}"]',
                    f'[Result "{result}"]',
                    '[Termination "normal"]',
                    f'[GameNumber "{number}"]',
                    f'[PairNumber "{pair}"]',
                    f'[PairGame "{pair_game}"]',
                    "",
                    f"1. e4 e5 {result}",
                    "",
                ]
            )
        )
        if number not in drop_from_journal:
            lines.append(
                json.dumps(
                    {
                        "game": {
                            "number": number,
                            "white": white_side,
                            "black": "b" if white_side == "a" else "a",
                            "pair_number": pair,
                            "pair_game": pair_game,
                        }
                    }
                )
            )
    (root / "games.pgn").write_text("\n".join(pgn), encoding="utf-8")
    if journal:
        (root / "games.jsonl").write_text("\n".join(lines) + "\n", encoding="utf-8")
    (root / "run-record.json").write_text(
        json.dumps(
            {
                "command": "match",
                "status": "completed",
                "official_sample": {"scored_games": len(GAMES), "pentanomial": record_pentanomial},
                "progress": {"fields": [{"label": "players", "value": f"{names[0]} vs. {names[1]}"}]},
            }
        ),
        encoding="utf-8",
    )
    if checkpoint_pentanomial is not None:
        (root / "checkpoint.json").write_text(
            json.dumps({"payload": {"pentanomial": checkpoint_pentanomial}}), encoding="utf-8"
        )
    return root


class RecountTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.dir = pathlib.Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def test_null_pair_scored_by_journal_sides_not_name(self):
        result = colosseum_recount.recount(write_run(self.dir, record_pentanomial=EXPECTED))
        self.assertEqual(result["pentanomial"], EXPECTED)
        self.assertEqual(result["oriented_by"], "journal")
        self.assertTrue(result["comparable"])
        self.assertTrue(result["agrees"])

    def test_null_pair_without_journal_refused(self):
        with self.assertRaisesRegex(ValueError, "same name"):
            colosseum_recount.recount(write_run(self.dir, record_pentanomial=EXPECTED, journal=False))

    def test_pgn_game_missing_from_journal_refused(self):
        with self.assertRaisesRegex(ValueError, "not in the journal"):
            colosseum_recount.recount(write_run(self.dir, record_pentanomial=EXPECTED, drop_from_journal=(3,)))

    def test_distinct_names_without_journal_orient_by_name(self):
        result = colosseum_recount.recount(
            write_run(self.dir, record_pentanomial=EXPECTED, journal=False, names=("new", "base"))
        )
        self.assertEqual(result["pentanomial"], EXPECTED)
        self.assertEqual(result["oriented_by"], "engine names")

    def test_match_record_at_zero_checked_against_checkpoint(self):
        result = colosseum_recount.recount(
            write_run(self.dir, record_pentanomial=[0] * 5, checkpoint_pentanomial=EXPECTED)
        )
        self.assertEqual(result["recorded_source"], "checkpoint.json")
        self.assertTrue(result["comparable"])
        self.assertTrue(result["agrees"])

    def test_checkpoint_disagreement_reported(self):
        result = colosseum_recount.recount(
            write_run(self.dir, record_pentanomial=[0] * 5, checkpoint_pentanomial=[0, 0, 2, 0, 0])
        )
        self.assertTrue(result["comparable"])
        self.assertFalse(result["agrees"])

    def test_zero_variance_sample_reports_without_nelo(self):
        est = colosseum_recount.estimates([0, 0, 750, 0, 0])
        self.assertNotIn("nelo", est)
        line = colosseum_recount.estimate_line(est)
        self.assertIn("Elo +0.00 +/- 0.00", line)
        self.assertIn("nElo undefined", line)
        line2 = colosseum_recount.estimate_line(colosseum_recount.estimates([34, 253, 452, 227, 34]))
        self.assertIn("Elo -4.52 +/- 9.33", line2)
        self.assertIn("nElo -7.37 +/- 15.23", line2)

    def test_no_count_anywhere_not_comparable(self):
        result = colosseum_recount.recount(write_run(self.dir, record_pentanomial=[0] * 5))
        self.assertFalse(result["comparable"])


if __name__ == "__main__":
    unittest.main()
