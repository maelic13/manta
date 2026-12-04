#!/usr/bin/env python3
"""Unit tests for tools/diag/guide_board.py."""

from __future__ import annotations

import pathlib
import sys
import tempfile
import unittest

DIAG_DIR = pathlib.Path(__file__).resolve().parent
if str(DIAG_DIR) not in sys.path:
    sys.path.insert(0, str(DIAG_DIR))

import guide_board


SAMPLE_PLAN = "\n".join(
    [
        "# Plan",
        "",
        "## Phase A — Setup — CLOSED 2026-10-01",
        "",
        "Closed summary line one.",
        "Closed summary line two.",
        "",
        "Secondary detail not shown on board.",
        "",
        "- **A.1 Old step — `I1`, DONE 2026-10-01.** Body.",
        "",
        "### Active workflow register",
        "",
        "| Leaf | Workflow state | Class | Current decision |",
        "|---|---|---|---|",
        "| B.1.2 | RESEARCH | R2 | active |",
        "",
        "## Phase B — Active work",
        "",
        "- **B.1 Parent step — `R3`.** Body.",
        "    - **B.1.1 Finished child — `I1`, DONE 2026-10-02.** Body.",
        "    - **B.1.2 Open child — `R2`.** Body.",
        "        - **B.1.2.1 Grandchild — `I2`.** Body.",
        "",
        "## 3. Protocols",
        "",
        "- **B.9 Outside phases — `V`.** Ignored.",
    ]
)


class GuideBoardTests(unittest.TestCase):
    def test_closed_phase_and_nested_open_steps(self) -> None:
        board = guide_board.build_board(SAMPLE_PLAN)
        self.assertIn("**Now: B.1.2** (`R2`): Open child.", board)
        self.assertIn("Closed summary line one.\nClosed summary line two.", board)
        self.assertNotIn("A.1", board)
        self.assertIn("- [ ] **B.1** Parent step — **R3**", board)
        self.assertIn("    - [x] **B.1.1** Finished child — DONE 2026-10-02", board)
        self.assertIn("    - [ ] **B.1.2** Open child — **RESEARCH / R2**", board)
        self.assertIn("        - [ ] **B.1.2.1** Grandchild — **I2**", board)
        self.assertNotIn("B.9", board)

    def test_fallback_without_register_skips_parent_to_first_open_leaf(self) -> None:
        no_reg = "\n".join(
            line for line in SAMPLE_PLAN.splitlines() if not line.startswith("| B.1.2 ")
        )
        board = guide_board.build_board(no_reg)
        self.assertTrue(board.startswith("**Now: B.1.2.1** (`I2`): Grandchild."))

    def test_tables_outside_register_are_ignored(self) -> None:
        with_other_table = SAMPLE_PLAN + "\n\n### Other table\n\n| B.1.2.1 | CLOSED | I2 | decoy |\n"
        board = guide_board.build_board(with_other_table)
        self.assertIn("        - [ ] **B.1.2.1** Grandchild — **I2**", board)

    def test_staleness_detection(self) -> None:
        board = guide_board.build_board(SAMPLE_PLAN)
        guide = f"# Guide\n\n{guide_board.BEGIN}\n{board}{guide_board.END}\n"
        self.assertEqual(guide_board.board_problems(guide, SAMPLE_PLAN), [])
        stale = guide.replace("Open child", "Edited child")
        self.assertEqual(len(guide_board.board_problems(stale, SAMPLE_PLAN)), 1)

    def test_malformed_heads_raise_plan_error(self) -> None:
        cases = [
            SAMPLE_PLAN.replace(" — `R2`.**", ".**"),
            SAMPLE_PLAN.replace("- **B.1 Parent", "- **C.1 Parent"),
            SAMPLE_PLAN.replace("- **B.1.2 Open", "- **B.1.1 Open"),
            SAMPLE_PLAN.replace("— `R2`.**", "— pending.**"),
            SAMPLE_PLAN.replace("- **B.1.2 Open child — `R2`.** Body.", "- **B.1.2 Open child — `R2`.\n"),
        ]
        for bad in cases:
            with self.assertRaises(guide_board.PlanError):
                guide_board.build_board(bad)

    def test_write_board_preserves_lf_line_endings(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            plan_path = root / "PLAN.md"
            guide_path = root / "GUIDE.md"
            plan_path.write_bytes(SAMPLE_PLAN.encode("utf-8"))
            guide_path.write_bytes(
                f"# Guide\n\n{guide_board.BEGIN}\n{guide_board.END}\n".encode("utf-8")
            )
            guide_board.write_board(plan_path, guide_path)
            raw = guide_path.read_bytes()
            self.assertNotIn(b"\r\n", raw)
            self.assertEqual(
                guide_board.board_problems(raw.decode("utf-8"), SAMPLE_PLAN), []
            )

    def test_resolve_plan_prefers_docs_plan(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            root_plan = root / "PLAN.md"
            root_plan.write_text("# root", encoding="utf-8")
            self.assertEqual(guide_board.resolve_plan(root), root_plan)
            docs_plan = root / "docs" / "PLAN.md"
            docs_plan.parent.mkdir()
            docs_plan.write_text("# docs", encoding="utf-8")
            self.assertEqual(guide_board.resolve_plan(root), docs_plan)


if __name__ == "__main__":
    unittest.main()
