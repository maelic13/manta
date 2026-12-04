#!/usr/bin/env python3
"""Unit tests for tools/diag/check_guide.py."""
from __future__ import annotations

import pathlib
import sys
import tempfile
import unittest

DIAG_DIR = pathlib.Path(__file__).resolve().parent
if str(DIAG_DIR) not in sys.path:
    sys.path.insert(0, str(DIAG_DIR))

import check_guide


class CheckGuideTests(unittest.TestCase):
    def test_self_test_passes(self) -> None:
        self.assertEqual(check_guide.self_test(), 0)

    def test_active_phase_and_model_tag_case_sensitivity(self) -> None:
        self.assertEqual(
            check_guide.active_phase_prefixes("| Active phase | `Phase C` |\n"),
            ("C.",),
        )
        # Lowercase ARM64 `neon` SIMD is allowed; capitalized vendor names are rejected.
        self.assertIsNone(check_guide.MODEL_TAG.search("Zig SIMD backends (`avx2`/`neon`)"))
        self.assertIsNotNone(check_guide.MODEL_TAG.search("Use Gemini 4 Neon here"))

    def test_markdown_link_and_anchor_checks(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            (root / "docs").mkdir()
            (root / "docs" / "a.md").write_text(
                "# Doc A\n\n## 2. Good heading\n\n"
                "[ok](b.md#target-section)\n"
                "[bad file](missing.md)\n"
                "[bad anchor](b.md#no-such-anchor)\n"
                "`[ignored](not-real.md)`\n",
                encoding="utf-8",
            )
            (root / "docs" / "b.md").write_text("# Doc B\n\n## Target section\n", encoding="utf-8")
            errs = check_guide.markdown_link_problems(root, ["docs/a.md", "docs/b.md"])
            self.assertEqual(len(errs), 2)
            self.assertTrue(any("missing.md" in e for e in errs))
            self.assertTrue(any("no-such-anchor" in e for e in errs))

    def test_dead_path_planned_hint_is_per_match(self) -> None:
        errs = check_guide.dead_path_problems(
            {
                "docs/PLAN.md": (
                    "real `src/main.zig`, dead `src/gone.zig`, planned `tools/new.py` (planned)\n"
                )
            },
            lambda p: p == "src/main.zig",
        )
        self.assertEqual(len(errs), 1)
        self.assertIn("src/gone.zig", errs[0])


if __name__ == "__main__":
    unittest.main()
