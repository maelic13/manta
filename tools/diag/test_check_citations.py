#!/usr/bin/env python3
"""Unit tests for tools/diag/check_citations.py."""
from __future__ import annotations

import pathlib
import sys
import unittest

DIAG_DIR = pathlib.Path(__file__).resolve().parent
if str(DIAG_DIR) not in sys.path:
    sys.path.insert(0, str(DIAG_DIR))

import check_citations


class CheckCitationsTests(unittest.TestCase):
    def test_citations_skips_plain_digits_and_detects_ellipsis(self) -> None:
        text = "Commit `986b658`, digest `aac92114…`, number `12345678`, short `abc12`.\n"
        self.assertEqual(
            check_citations.citations(text),
            [(1, "986b658", False), (1, "aac92114", True)],
        )

    def test_classify_reachable_foreign_dangling_and_unknown(self) -> None:
        commits = {"111111a": "111111a" * 5 + "11111", "222222b": "222222b" * 5 + "22222"}
        reachable = {commits["111111a"]}
        foreign = {"9587eeeb": "Stockfish", "222222b": "pre-squash"}

        self.assertIsNone(check_citations.classify("111111a", commits.get, reachable, foreign))
        self.assertIsNone(check_citations.classify("9587eeeb", commits.get, reachable, foreign))
        # Historical pre-squash hash listed in foreign passes even if still in local object db.
        self.assertIsNone(check_citations.classify("222222b", commits.get, reachable, foreign))
        # Unlisted dangling local commit fails.
        self.assertIsNotNone(check_citations.classify("222222b", commits.get, reachable, {}))
        # Unknown hash fails unless truncated.
        self.assertIsNotNone(check_citations.classify("deadbee", commits.get, reachable, foreign))
        self.assertIsNone(
            check_citations.classify("deadbee", commits.get, reachable, foreign, truncated=True)
        )

    def test_load_and_prune_foreign(self) -> None:
        raw = b"# header\n9587eeeb\tStockfish\nf7ee461\tRarog\n"
        loaded = check_citations.load_foreign(raw.decode("utf-8"))
        self.assertEqual(set(loaded), {"9587eeeb", "f7ee461"})
        pruned = check_citations.prune_foreign(raw, {"f7ee461"})
        self.assertEqual(pruned, b"# header\n9587eeeb\tStockfish\n")


if __name__ == "__main__":
    unittest.main()
