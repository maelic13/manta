#!/usr/bin/env python3
"""Unit tests for tools/diag/plan_leaf.py."""
from __future__ import annotations

import pathlib
import sys
import unittest

DIAG_DIR = pathlib.Path(__file__).resolve().parent
if str(DIAG_DIR) not in sys.path:
    sys.path.insert(0, str(DIAG_DIR))

import plan_leaf

SAMPLE_PLAN = "\n".join(
    [
        "# Plan",
        "",
        "## 2. Operating rules",
        "",
        "1. Rule one.",
        "",
        "### Workflow states and capability classes",
        "",
        "States table.",
        "",
        "### Active workflow register",
        "",
        "| Leaf | Workflow state | Class | Current decision |",
        "|---|---|---|---|",
        "| B.1.2 | RESEARCH | R2 | active decision |",
        "",
        "### Current checkpoint",
        "",
        "| Item | Value |",
        "|---|---|",
        "| Active phase | `Phase B` |",
        "",
        "## Phase A — Setup — CLOSED 2026-10-01",
        "",
        "Closed summary.",
        "",
        "## Phase B — Active",
        "",
        "- **B.1 Parent step — `R3`.** Parent prose.",
        "    - **B.1.1 Done child — `I1`, CLOSED 2026-10-02.** Done prose.",
        "    - **B.1.2 Open child — `R2`.** Open prose.",
        "",
        "### Unrelated table",
        "",
        "| B.9.9 | RESEARCH | V | should be ignored |",
        "",
    ]
)


class PlanLeafTests(unittest.TestCase):
    def test_overview_lists_current_leaf_and_register_only(self) -> None:
        lines = plan_leaf.overview(SAMPLE_PLAN)
        text = "\n".join(lines)
        self.assertIn("Current leaf: B.1.2 (RESEARCH / R2), Open child", text)
        self.assertIn("under B.1: docs/PLAN.md:", text)
        self.assertIn("Current checkpoint: docs/PLAN.md:", text)
        self.assertNotIn("B.9.9", text)

    def test_one_step_with_and_without_text(self) -> None:
        brief = "\n".join(plan_leaf.one_step(SAMPLE_PLAN, "B.1", False) or [])
        self.assertIn("B.1 (R3), Parent step", brief)
        self.assertIn("sub-steps: B.1.1 (done), B.1.2", brief)

        full = "\n".join(plan_leaf.one_step(SAMPLE_PLAN, "B.1.2", True) or [])
        self.assertIn("register row, docs/PLAN.md:", full)
        self.assertIn("Open prose.", full)

    def test_closed_or_missing_step_returns_none(self) -> None:
        self.assertIsNone(plan_leaf.one_step(SAMPLE_PLAN, "A.1", False))
        self.assertIsNone(plan_leaf.one_step(SAMPLE_PLAN, "Z.9", False))


if __name__ == "__main__":
    unittest.main()
