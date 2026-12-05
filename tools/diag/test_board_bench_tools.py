#!/usr/bin/env python3
"""Focused unit tests for A.5.1 board microbenchmark and replay runners."""

from __future__ import annotations

import pathlib
import sys
import unittest

DIAG_DIR = pathlib.Path(__file__).resolve().parent
if str(DIAG_DIR) not in sys.path:
    sys.path.insert(0, str(DIAG_DIR))

import board_micro_run  # noqa: E402
import board_replay_run  # noqa: E402


class TestBoardMicroRun(unittest.TestCase):
    def test_parse_output_extracts_work_semantic_noncomparable_and_medians(self) -> None:
        sample = "\n".join(
            [
                "profile: cross-engine-board-v3",
                "work legal_gen               512 positions checksum ce6164cd4375df24",
                "work see_captures            927 moves     checksum 211ade39aa5bfe5c",
                "semantic positions 512",
                "semantic legal 14085",
                "semantic tactical 927",
                "semantic checking 657",
                "semantic see_ge0 326",
                "semantic perft 969767",
                "semantic quiet_positions 477",
                "semantic quiet 13029",
                "noncomparable gives_check Manta has only givesDirectCheck",
                "preflight: PASS",
                "column           median ns/op     MAD ns    MAD % passes/sample",
                "legal_gen              49.278      0.269    0.55%         5972",
                "see_captures           32.691      0.119    0.36%         5049",
            ]
        )
        medians, work, semantic = board_micro_run.parse_output(sample)
        self.assertEqual(medians, {"legal_gen": 49.278, "see_captures": 32.691})
        self.assertEqual(work["legal_gen"], {"ops": 512, "checksum": "ce6164cd4375df24"})
        self.assertEqual(work["see_captures"], {"ops": 927, "checksum": "211ade39aa5bfe5c"})
        self.assertEqual(semantic["positions"], 512)
        self.assertEqual(semantic["legal"], 14085)
        self.assertEqual(semantic["perft"], 969767)
        self.assertEqual(semantic["noncomparable gives_check"], "Manta has only givesDirectCheck")


class TestBoardReplayRun(unittest.TestCase):
    def test_parse_passes_validates_count_and_single_checksum(self) -> None:
        output = "\n".join(
            [
                "trace: bench13.trace  records: 223258346 of 223258346  roots: 40  classes: all",
                "warm-up checksum: b3b6a22fa92bb854",
                "pass 1: total 4302779700 ns  19.273 ns/record  106.039 ns/node  checksum b3b6a22fa92bb854",
                "pass 2: total 4302927200 ns  19.273 ns/record  106.043 ns/node  checksum b3b6a22fa92bb854",
                "pass 3: total 4305831700 ns  19.286 ns/record  106.114 ns/node  checksum b3b6a22fa92bb854",
            ]
        )
        samples, checksum = board_replay_run.parse_passes(output, 3)
        self.assertEqual(samples, [106.039, 106.043, 106.114])
        self.assertEqual(checksum, "b3b6a22fa92bb854")

    def test_parse_passes_rejects_mismatched_checksum_or_pass_count(self) -> None:
        bad_checksum = "\n".join(
            [
                "pass 1: total 100 ns  1.000 ns/record  10.000 ns/node  checksum aaaaaaaaaaaaaaaa",
                "pass 2: total 100 ns  1.000 ns/record  10.100 ns/node  checksum bbbbbbbbbbbbbbbb",
            ]
        )
        with self.assertRaises(ValueError):
            board_replay_run.parse_passes(bad_checksum, 2)
        with self.assertRaises(ValueError):
            board_replay_run.parse_passes(bad_checksum, 3)

    def test_spread_computes_percent_range_over_median(self) -> None:
        self.assertAlmostEqual(board_replay_run.spread([98.0, 100.0, 102.0]), 4.0)
        self.assertEqual(board_replay_run.spread([0.0, 0.0]), 0.0)


if __name__ == "__main__":
    unittest.main()
