#!/usr/bin/env python3
"""Unit tests for tools/diag/check_rules.py."""

from __future__ import annotations

import contextlib
import io
import pathlib
import subprocess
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


def _git(root: pathlib.Path, *args: str) -> None:
    proc = subprocess.run(
        ["git", "-C", str(root), *args],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        raise AssertionError(f"git {' '.join(args)} failed: {proc.stderr}")


def _run_cli(*argv: str) -> tuple[int, str, str]:
    stdout = io.StringIO()
    stderr = io.StringIO()
    with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
        rc = check_rules.main(list(argv))
    return rc, stdout.getvalue(), stderr.getvalue()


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

        hits_search = dict(
            check_rules.triggered_modules(modules, ["src/search/search.zig"])
        )
        self.assertEqual(
            set(hits_search),
            {
                "docs/rules/research.md",
                "docs/rules/engine.md",
                "docs/rules/gating.md",
            },
        )

        hits_docs = dict(
            check_rules.triggered_modules(
                modules, ["docs/DESIGN.md", "docs/PLAN.md"]
            )
        )
        self.assertEqual(set(hits_docs), {"docs/rules/documents.md"})
        self.assertEqual(
            hits_docs["docs/rules/documents.md"],
            ["docs/DESIGN.md", "docs/PLAN.md"],
        )

        hits_spsa_cfg = dict(
            check_rules.triggered_modules(modules, ["tools/spsa_configs/README.md"])
        )
        self.assertEqual(
            set(hits_spsa_cfg),
            {"docs/rules/measurement.md", "docs/rules/gating.md"},
        )

        hits_exp = dict(
            check_rules.triggered_modules(
                modules,
                ["docs/EXPERIMENTS.md", "docs/experiments/MAN-S99.md", "tools/colosseum.py"],
            )
        )
        self.assertEqual(
            set(hits_exp),
            {
                "docs/rules/measurement.md",
                "docs/rules/gating.md",
                "docs/rules/documents.md",
                "docs/rules/evidence.md",
            },
        )

    def test_triggered_git_default_base_untracked_and_bad_base(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _make_sample_repo(root)
            _git(root, "init", "-b", "master")
            _git(root, "config", "user.name", "Test User")
            _git(root, "config", "user.email", "test@example.com")
            _git(root, "add", ".")
            _git(root, "commit", "-m", "Initial")

            _git(root, "checkout", "-b", "feature")
            _write_lf(root / "src" / "main.zig", "pub fn main() void {}\n")
            _git(root, "add", "src/main.zig")
            _git(root, "commit", "-m", "Add main.zig")

            # Committed branch change is detected with default --base (master).
            rc, out, err = _run_cli("--root", str(root), "--triggered")
            self.assertEqual(rc, 0, err)
            self.assertIn("docs/rules/alpha.md: src/main.zig", out)
            self.assertIn("Reminder: Paths triggers only", out)

            # Untracked file in working tree is also reported.
            _write_lf(root / "tools" / "spsa_tune.py", "# tune\n")
            rc, out, err = _run_cli("--root", str(root), "--triggered")
            self.assertEqual(rc, 0, err)
            self.assertIn("docs/rules/alpha.md: src/main.zig", out)
            self.assertIn("docs/rules/beta.md: tools/spsa_tune.py", out)

            # Moving a file out of a triggered path still triggers on the old path.
            _git(root, "mv", "src/main.zig", "moved_main.zig")
            rc, out, err = _run_cli("--root", str(root), "--triggered")
            self.assertEqual(rc, 0, err)
            self.assertIn("docs/rules/alpha.md: src/main.zig", out)

            # Bad --base exits non-zero with a clear FAIL message.
            rc, out, err = _run_cli(
                "--root", str(root), "--triggered", "--base", "no-such-ref"
            )
            self.assertNotEqual(rc, 0)
            self.assertIn("FAIL:", err)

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

    def test_forbidden_stubs_dirs_and_nested_rule_files(self) -> None:
        file_cases = (
            "CLAUDE.md",
            "CLAUDE.local.md",
            "GEMINI.md",
            "AGENTS.override.md",
            ".agents/AGENTS.md",
            ".agents/GEMINI.md",
            ".agents/extra.md",
            ".agent/rules/extra.md",
            "src/GEMINI.md",
            "docs/AGENTS.md",
        )
        for rel in file_cases:
            with tempfile.TemporaryDirectory() as tmp:
                root = pathlib.Path(tmp)
                _make_sample_repo(root)
                _write_lf(root / rel, "# extra\n")
                errors, _ = check_rules.check_rules(root)
                self.assertTrue(
                    any(
                        rel in e or any(e.find(p) != -1 for p in (".agent/rules", ".agents", ".claude") if rel.startswith(p + "/"))
                        for e in errors
                    ),
                    f"missed {rel}: {errors}",
                )

        for rel_dir in (".claude", ".agents", ".agents/rules", ".agent/rules"):
            with tempfile.TemporaryDirectory() as tmp:
                root = pathlib.Path(tmp)
                _make_sample_repo(root)
                (root / rel_dir).mkdir(parents=True)
                errors, _ = check_rules.check_rules(root)
                self.assertTrue(
                    any(rel_dir in e or (rel_dir == ".agents/rules" and ".agents" in e) for e in errors),
                    f"missed dir {rel_dir}: {errors}",
                )

    def test_forbidden_module_imports_in_agents(self) -> None:
        for snippet in ("@docs/rules/alpha.md", "@[Alpha](docs/rules/alpha.md)"):
            with tempfile.TemporaryDirectory() as tmp:
                root = pathlib.Path(tmp)
                _make_sample_repo(root)
                agents = (root / "AGENTS.md").read_text(encoding="utf-8")
                _write_lf(root / "AGENTS.md", agents + f"\nSee {snippet}\n")
                errors, _ = check_rules.check_rules(root)
                self.assertTrue(
                    any("imports rule module docs/rules/alpha.md" in e for e in errors),
                    f"missed import {snippet!r}: {errors}",
                )

        # Backticked documentation examples must not trigger false positives.
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _make_sample_repo(root)
            agents = (root / "AGENTS.md").read_text(encoding="utf-8")
            _write_lf(root / "AGENTS.md", agents + "\nNever write `@docs/rules/alpha.md`.\n")
            errors, _ = check_rules.check_rules(root)
            self.assertEqual(errors, [])

    def test_plan_orientation_register_budget(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _make_sample_repo(root)
            big_rows = "\n".join(f"| A.{i} | RESEARCH | I1 | {'x' * 150} |" for i in range(120))
            plan = "\n".join(
                [
                    "# Plan",
                    "",
                    "### Active workflow register",
                    "",
                    "| Leaf | Workflow state | Class | Current decision |",
                    "|---|---|---|---|",
                    big_rows,
                    "",
                    "## Phase A",
                    "",
                ]
            )
            _write_lf(root / "docs" / "PLAN.md", plan)
            errors, _ = check_rules.check_rules(root)
            self.assertTrue(any("### Active workflow register" in e for e in errors), errors)

        # Duplicate root PLAN.md alongside docs/PLAN.md must be rejected.
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            _make_sample_repo(root)
            small_plan = "### Active workflow register\n\n| Leaf | Workflow state | Class | Current decision |\n|---|---|---|---|\n"
            _write_lf(root / "docs" / "PLAN.md", small_plan)
            _write_lf(root / "PLAN.md", small_plan)
            errors, _ = check_rules.check_rules(root)
            self.assertTrue(any("both docs/PLAN.md and root PLAN.md exist" in e for e in errors), errors)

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
            "`src/[z-a].zig`",
        ]
        for raw in bad_raws:
            _, errs = check_rules.parse_path_patterns(raw, "test")
            self.assertTrue(errs, f"expected error for {raw!r}")


if __name__ == "__main__":
    unittest.main()
