#!/usr/bin/env python3
"""Unit tests for tools/diag/check_dispositions.py."""
from __future__ import annotations

import pathlib
import sys
import unittest

DIAG_DIR = pathlib.Path(__file__).resolve().parent
if str(DIAG_DIR) not in sys.path:
    sys.path.insert(0, str(DIAG_DIR))

import check_dispositions


class CheckDispositionsTests(unittest.TestCase):
    def test_matching_four_column_index_passes(self) -> None:
        index = (
            "| ID | Leaf | Summary | Disposition |\n"
            "|---|---|---|---|\n"
            "| [MAN-S40](experiments/MAN-S40.md) | C.2 | Cluster 1 | open |\n"
            "| [MAN-S41](experiments/MAN-S41.md) | C.3 | Cluster 2 | accepted — H1 |\n"
        )
        entries = {
            "MAN-S40": "# MAN-S40 — Cluster 1\n\n- Disposition: open\n",
            "MAN-S41": "# MAN-S41 — Cluster 2\n\n- Disposition: accepted, H1\n",
        }
        self.assertEqual(check_dispositions.problems(entries, index, set()), [])

    def test_mismatch_missing_row_and_stale_exempt_fail(self) -> None:
        index = (
            "| ID | Leaf | Summary | Disposition |\n"
            "|---|---|---|---|\n"
            "| [MAN-S40](experiments/MAN-S40.md) | C.2 | Cluster 1 | rejected |\n"
        )
        entries = {
            "MAN-S40": "# MAN-S40 — Cluster 1\n\n- Disposition: accepted\n",
            "MAN-S41": "# MAN-S41 — Missing row\n\n- Disposition: open\n",
        }
        found = check_dispositions.problems(entries, index, {"MAN-S99"})
        self.assertTrue(any("MAN-S40: the entry says accepted, the index row rejected" in p for p in found))
        self.assertTrue(any("MAN-S41: no index row" in p for p in found))
        self.assertTrue(any("MAN-S99: exempt but has no entry file" in p for p in found))

    def test_load_exempt_validates_format(self) -> None:
        self.assertEqual(check_dispositions.load_exempt("# comment\nMAN-S01\n"), {"MAN-S01"})
        with self.assertRaises(ValueError):
            check_dispositions.load_exempt("RAR-S01\n")


if __name__ == "__main__":
    unittest.main()
