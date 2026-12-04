#!/usr/bin/env python3
"""Unit tests for tools/diag/check_freeze.py."""
from __future__ import annotations

import pathlib
import sys
import unittest

DIAG_DIR = pathlib.Path(__file__).resolve().parent
if str(DIAG_DIR) not in sys.path:
    sys.path.insert(0, str(DIAG_DIR))

import check_freeze


class CheckFreezeTests(unittest.TestCase):
    def test_entry_open_passes_and_resolved_at_birth_fails(self) -> None:
        open_entry = (
            "# MAN-S99 — Test\n\n"
            "- **PRE-REGISTERED PREDICTION (freeze before exposure):**\n"
            "  - Expected Elo: +5\n"
            "- Disposition: open\n"
        )
        self.assertIsNone(check_freeze.problem("docs/experiments/MAN-S99.md", None, open_entry))

        born_resolved = open_entry.replace("- Disposition: open", "- Disposition: accepted")
        err = check_freeze.problem("docs/experiments/MAN-S99.md", None, born_resolved)
        self.assertIsNotNone(err)
        self.assertIn("accepted", err)

        # Updating an existing entry from open -> accepted in a later commit passes.
        self.assertIsNone(
            check_freeze.problem("docs/experiments/MAN-S99.md", open_entry, born_resolved)
        )

    def test_observation_without_prediction_passes(self) -> None:
        obs = "# MAN-O01 — Observation\n\n- Disposition: observation\n"
        self.assertIsNone(check_freeze.problem("docs/experiments/MAN-O01.md", None, obs))

    def test_analysis_mixed_registration_and_result_fails(self) -> None:
        mixed = (
            "# Study\n\n"
            "Frozen prediction (registered 2026-12-04): +10 Elo.\n\n"
            "**PREDICTION CALIBRATION:** observed +12 Elo.\n"
        )
        err = check_freeze.problem("analysis/study.md", None, mixed)
        self.assertIsNotNone(err)

        # Result above the next registration is normal and passes.
        ordered = (
            "# Study\n\n"
            "**Calibration:** previous run observed +4 Elo.\n\n"
            "Next run registered 2026-12-05: frozen prediction +6 Elo.\n"
        )
        self.assertIsNone(check_freeze.problem("analysis/study.md", None, ordered))

    def test_readme_is_ignored(self) -> None:
        text = "**PRE-REGISTERED PREDICTION**\n- Disposition: accepted\n"
        self.assertIsNone(check_freeze.problem("docs/experiments/README.md", None, text))
        self.assertIsNone(check_freeze.problem("analysis/README.md", None, text))


if __name__ == "__main__":
    unittest.main()
