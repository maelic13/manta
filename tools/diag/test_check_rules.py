#!/usr/bin/env python3
"""Unit tests for tools/diag/check_rules.py."""

from __future__ import annotations

import pathlib
import sys
import tempfile
import unittest

DIAG_DIR = pathlib.Path(__file__).resolve().parent
if str(DIAG_DIR) not in sys.path:
    sys.path.insert(0, str(DIAG_DIR))

import check_rules

REPO_ROOT = DIAG_DIR.parents[1]


def _write_lf(path: pathlib.Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(text.replace("\r\n", "\n").encode("utf-8"))


def _make_sample_repo(root: pathlib.Path) -> None:
    agents = "\n".join(
        [
            "# Agent Rules",
            "",
            "| Module | Trigger | Paths |",
            "|---|---|---|",
            "| [alpha.md](docs/rules/alpha.md) | Editing engine files. | `src/**`, `build.zig` |",
            "| [beta.md](docs/rules/beta.md) | Updating docs or tools. | `docs/**`, `tools/diag/`, `tools/spsa*` |",
            "",
        ]
    )
    alpha = "\n".join(
        [
            "# Rules: Alpha",
            "",
            "**Trigger:** Editing engine files.",
            "**Paths:** `src/**`, `build.zig`",
            "",
            "## Section",
            "Body.",
            "",
        ]
    )
    beta = "\n".join(
        [
            "# Rules: Beta",
            "",
            "**Trigger:** Updating docs or tools.",
            "**Paths:** `docs/**`, `tools/diag/`, `tools/spsa*`",
            "",
            "## Section",
            "Body.",
            "",
        ]
    )
    _write_lf(root / "AGENTS.md", agents)
    _write_lf(root / "docs" / "rules" / "alpha.md", alpha)
    _write_lf(root / "docs" / "rules" / "beta.md", beta)


class CheckRulesTests(unittest.TestCase):
    def test_live_repository_passes(self) -> None:
        errors, modules = check_rules.check_rules(REPO_ROOT)
        self.assertEqual(errors, [])
        self.assertEqual(len(modules), 6)

    def test_sample_repo_passes_and_triggers(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _make_sample_repo(root)
            errors, modules = check_rules.check_rules(root)
            self.assertEqual(errors, [])

            hits_engine = check_rules.triggered_modules(
                modules, ["src/chess/board.zig", "LICENSE"]
            )
            self.assertEqual(
                hits_engine, [("docs/rules/alpha.md", ["src/chess/board.zig"])]
            )

            hits_tools = check_rules.triggered_modules(
                modules, ["tools/diag/check_rules.py", "tools/spsa_read.py"]
            )
            self.assertEqual(
                hits_tools,
                [
                    (
                        "docs/rules/beta.md",
                        ["tools/diag/check_rules.py", "tools/spsa_read.py"],
                    )
                ],
            )

            self.assertEqual(check_rules.triggered_modules(modules, ["LICENSE"]), [])

    def test_live_repo_overlapping_triggers(self) -> None:
        errors, modules = check_rules.check_rules(REPO_ROOT)
        self.assertEqual(errors, [])
        hits = check_rules.triggered_modules(
            modules, ["EXPERIMENTS.md", "tools/colosseum.py", "src/chess/board.zig"]
        )
        by_mod = dict(hits)
        self.assertEqual(
            set(by_mod),
            {
                "docs/rules/engine.md",
                "docs/rules/measurement.md",
                "docs/rules/gating.md",
                "docs/rules/evidence.md",
            },
        )
        self.assertEqual(by_mod["docs/rules/engine.md"], ["src/chess/board.zig"])
        self.assertEqual(by_mod["docs/rules/measurement.md"], ["tools/colosseum.py"])
        self.assertEqual(
            by_mod["docs/rules/gating.md"], ["EXPERIMENTS.md", "tools/colosseum.py"]
        )
        self.assertEqual(by_mod["docs/rules/evidence.md"], ["EXPERIMENTS.md"])

    def test_crlf_byte_budget_on_agents_and_modules(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _make_sample_repo(root)
            base_agents = (root / "AGENTS.md").read_text(encoding="utf-8")
            # 180 lines of 97 chars + newline: under 18,000 raw LF bytes, over 18,000 CRLF bytes, <= 200 lines.
            filler = "\n".join(["x" * 97 for _ in range(180)])
            over_crlf = base_agents + filler + "\n"
            self.assertLess(len(over_crlf.encode("utf-8")), check_rules.MAX_BYTES)
            self.assertGreater(check_rules.crlf_byte_len(over_crlf), check_rules.MAX_BYTES)
            _write_lf(root / "AGENTS.md", over_crlf)
            errors, _ = check_rules.check_rules(root)
            self.assertTrue(any("AGENTS.md is " in e and "CRLF" in e for e in errors))

        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _make_sample_repo(root)
            mod_text = (root / "docs" / "rules" / "alpha.md").read_text(encoding="utf-8")
            _write_lf(root / "docs" / "rules" / "alpha.md", mod_text + ("a" * 18_000) + "\n")
            errors, _ = check_rules.check_rules(root)
            self.assertTrue(any("docs/rules/alpha.md is " in e for e in errors))

    def test_agents_line_budget(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _make_sample_repo(root)
            base_agents = (root / "AGENTS.md").read_text(encoding="utf-8")
            _write_lf(root / "AGENTS.md", base_agents + ("\n" * 205))
            errors, _ = check_rules.check_rules(root)
            self.assertTrue(any("lines (limit 200)" in e for e in errors))

    def test_forbidden_claude_files(self) -> None:
        for name, is_dir in (("CLAUDE.md", False), (".claude", True)):
            with tempfile.TemporaryDirectory() as tmp:
                root = pathlib.Path(tmp)
                _make_sample_repo(root)
                target = root / name
                if is_dir:
                    target.mkdir()
                else:
                    target.write_text("x", encoding="utf-8")
                errors, _ = check_rules.check_rules(root)
                self.assertTrue(any(name in e for e in errors), name)

    def test_trigger_and_paths_parity_mismatches(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _make_sample_repo(root)
            alpha = (root / "docs" / "rules" / "alpha.md").read_text(encoding="utf-8")
            _write_lf(
                root / "docs" / "rules" / "alpha.md",
                alpha.replace("Editing engine files.", "Editing engine code."),
            )
            errors, _ = check_rules.check_rules(root)
            self.assertTrue(any("**Trigger:** mismatch" in e for e in errors))

        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _make_sample_repo(root)
            beta = (root / "docs" / "rules" / "beta.md").read_text(encoding="utf-8")
            _write_lf(
                root / "docs" / "rules" / "beta.md",
                beta.replace("`tools/spsa*`", "`tools/sprt*`"),
            )
            errors, _ = check_rules.check_rules(root)
            self.assertTrue(any("**Paths:** mismatch" in e for e in errors))

    def test_missing_and_orphan_modules(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _make_sample_repo(root)
            (root / "docs" / "rules" / "beta.md").unlink()
            errors, _ = check_rules.check_rules(root)
            self.assertTrue(any("missing rule module" in e for e in errors))

        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _make_sample_repo(root)
            _write_lf(root / "docs" / "rules" / "orphan.md", "# Orphan\n")
            errors, _ = check_rules.check_rules(root)
            self.assertTrue(any("unlisted file" in e for e in errors))

    def test_invalid_path_patterns(self) -> None:
        bad_raws = [
            r"`src\**`",
            "`../secret`",
            "`/src/**`",
            "src/**",
            "`src/**`, `src/**`",
        ]
        for raw in bad_raws:
            _, errs = check_rules.parse_path_patterns(raw, "test")
            self.assertTrue(errs, f"expected error for {raw!r}")


if __name__ == "__main__":
    unittest.main()
