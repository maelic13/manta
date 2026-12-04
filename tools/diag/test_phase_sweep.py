#!/usr/bin/env python3
"""Unit tests for tools/diag/phase_sweep.py."""
from __future__ import annotations

import pathlib
import subprocess
import sys
import tempfile
import unittest

DIAG_DIR = pathlib.Path(__file__).resolve().parent
if str(DIAG_DIR) not in sys.path:
    sys.path.insert(0, str(DIAG_DIR))

import phase_sweep


def _git(root: pathlib.Path, *args: str) -> None:
    proc = subprocess.run(
        ["git", "-C", str(root), *args], capture_output=True, text=True, check=False
    )
    if proc.returncode != 0:
        raise AssertionError(f"git {' '.join(args)} failed: {proc.stderr}")


class PhaseSweepTests(unittest.TestCase):
    def test_keep_set_keeps_referenced_and_sweeps_unreferenced(self) -> None:
        files = {
            "docs/PLAN.md": "Open phase cites `MAN-S50` and `tools/diag/live_tool.py`.\n",
            "docs/EXPERIMENTS.md": (
                "## 2. Index\n| [MAN-S40](experiments/MAN-S40.md) | A | old | accepted |\n"
                "## 5. Rejected or parked hypotheses and open retry map\n"
                "| `MAN-S41` | parked | retry later |\n"
            ),
            "docs/experiments/MAN-S40.md": "# MAN-S40\n",
            "docs/experiments/MAN-S41.md": "# MAN-S41\n",
            "docs/experiments/MAN-S50.md": "# MAN-S50\n",
            "analysis/old_study.md": "# Old\n",
            "tools/diag/live_tool.py": "# live\n",
            "tools/diag/test_live_tool.py": "# test\n",
            "tools/diag/dead_study.py": "# dead\n",
        }
        kept, _ = phase_sweep.keep_set(set(files), files.__getitem__)
        self.assertIn("docs/experiments/MAN-S50.md", kept)
        self.assertIn("docs/experiments/MAN-S41.md", kept)
        self.assertIn("tools/diag/live_tool.py", kept)
        self.assertIn("tools/diag/test_live_tool.py", kept)
        self.assertNotIn("docs/experiments/MAN-S40.md", kept)
        self.assertNotIn("analysis/old_study.md", kept)
        self.assertNotIn("tools/diag/dead_study.py", kept)

    def test_unlink_and_dangling_links(self) -> None:
        text = "See [old](experiments/MAN-S40.md) and [live](PLAN.md) and [ext](https://example.com).\n"
        new_text, count = phase_sweep.unlink(text, "docs", {"docs/experiments/MAN-S40.md"})
        self.assertEqual(count, 1)
        self.assertEqual(new_text, "See old and [live](PLAN.md) and [ext](https://example.com).\n")

        tracked = {"docs/PLAN.md", "docs/PROCESS.md"}
        contents = {
            "docs/PLAN.md": "[ok](PROCESS.md) [gone](missing.md) `[code](nope.md)`\n",
            "docs/PROCESS.md": "# Process\n",
        }
        errs = phase_sweep.dangling_links(tracked, contents.__getitem__)
        self.assertEqual(len(errs), 1)
        self.assertIn("missing.md", errs[0])

    def test_apply_moves_to_local_and_rewrites_links(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _git(root, "init", "-b", "master")
            _git(root, "config", "user.name", "Test")
            _git(root, "config", "user.email", "test@example.com")
            (root / ".gitignore").write_text("/local/\n", encoding="utf-8")
            (root / "docs" / "experiments").mkdir(parents=True)
            (root / "docs" / "PLAN.md").write_text("# Plan\n", encoding="utf-8")
            (root / "docs" / "HISTORY.md").write_text(
                "Closed [MAN-S01](experiments/MAN-S01.md).\n", encoding="utf-8"
            )
            (root / "docs" / "experiments" / "MAN-S01.md").write_text(
                "# MAN-S01 — Old\n", encoding="utf-8"
            )
            _git(root, "add", ".")
            _git(root, "commit", "-m", "init")

            rc = phase_sweep.main(["--root", str(root), "--apply"])
            self.assertEqual(rc, 0)
            self.assertFalse((root / "docs" / "experiments" / "MAN-S01.md").exists())
            self.assertTrue((root / "local" / "docs" / "experiments" / "MAN-S01.md").is_file())
            self.assertEqual(
                (root / "docs" / "HISTORY.md").read_text(encoding="utf-8"),
                "Closed MAN-S01.\n",
            )


if __name__ == "__main__":
    unittest.main()
