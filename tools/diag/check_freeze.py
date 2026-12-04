#!/usr/bin/env python3
"""Fail when a registration and its result arrive in one commit.

A prediction is frozen by being committed before the build or run it predicts
(`docs/rules/evidence.md`). Git shows that only when the registration is in an
earlier commit than the result. This check reads every non-merge commit the
branch adds to `master` plus the working tree against `HEAD`, and fails on:

1. **A ledger entry born resolved.** A commit adds `docs/experiments/MAN-*.md`
   carrying a prediction heading/lead (`PRE-REGISTERED PREDICTION`,
   `Frozen prediction`, or `## Prediction`) and a `- Disposition:` other than
   `open`.
2. **A registration and a result added together in an analysis.** In one
   `analysis/*.md`, a commit adds a registration line (`registered YYYY-MM-DD`,
   `Frozen prediction`, `PRE-REGISTERED PREDICTION`) and, below it, a result
   line (`**PREDICTION CALIBRATION`, `**Calibration`, `: the result`).

Usage:
  python tools/diag/check_freeze.py
"""
from __future__ import annotations

import argparse
import collections
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
ENTRY_DIR = "docs/experiments"
ANALYSIS_DIR = "analysis"

REGISTRATION = re.compile(
    r"\bregistered \d{4}-\d{2}-\d{2}\b|\bfrozen predictions?\b|\bpre-registered predictions?\b",
    re.IGNORECASE,
)
RESULT = re.compile(
    r"\*\*(?:PREDICTION )?CALIBRATION\b|: the result\b",
    re.IGNORECASE,
)
PREDICTION = re.compile(
    r"^#{2,3} (?:Frozen |Pre-registered )?Predictions?\b"
    r"|\*\*(?:Frozen |Pre-registered )?Predictions?\b",
    re.IGNORECASE | re.MULTILINE,
)
DISPOSITION = re.compile(r"^- Disposition:\s*([a-z-]+)", re.MULTILINE)

# Commits pushed before a check existed that cannot be rewritten.
KNOWN: dict[str, str] = {}


def added(marker: re.Pattern[str], old: str, new: str) -> list[int]:
    """1-based line numbers in `new` where `marker` is genuinely newly added."""
    def texts(text: str) -> collections.Counter[str]:
        return collections.Counter(m.group(0).lower() for m in marker.finditer(text))

    surplus = texts(new) - texts(old)
    left = collections.Counter(old.splitlines())
    found: list[int] = []
    for number, line in enumerate(new.splitlines(), 1):
        if left[line] > 0:
            left[line] -= 1
        elif any(surplus[m.group(0).lower()] > 0 for m in marker.finditer(line)):
            found.append(number)
    return found


def entry_problem(old: str | None, new: str) -> str | None:
    """Return the freeze problem for a ledger entry change, or None."""
    if old is not None or not PREDICTION.search(new):
        return None
    disposition = DISPOSITION.search(new)
    if disposition is None or disposition.group(1) == "open":
        return None
    return (
        f"the entry is added with a prediction and already `{disposition.group(1)}`: "
        "register it `open` in a commit before the read"
    )


def analysis_problem(old: str | None, new: str) -> str | None:
    """Return the freeze problem for an analysis change, or None."""
    registered = added(REGISTRATION, old or "", new)
    results = added(RESULT, old or "", new)
    if registered and results and min(registered) < max(results):
        return (
            f"line {min(registered)} registers and line {max(results)} records a result "
            "in the same change: commit the registration before the read"
        )
    return None


def problem(path: str, old: str | None, new: str) -> str | None:
    """Route `path` to the ledger-entry or analysis freeze rule."""
    parent, _, name = path.rpartition("/")
    if not name.endswith(".md") or name == "README.md":
        return None
    if parent == ENTRY_DIR:
        return entry_problem(old, new)
    if parent == ANALYSIS_DIR:
        return analysis_problem(old, new)
    return None


def _git(root: pathlib.Path, *args: str) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(["git", "-C", str(root), *args], capture_output=True)


def _text(root: pathlib.Path, spec: str) -> str | None:
    result = _git(root, "show", spec)
    return result.stdout.decode("utf-8", "replace") if result.returncode == 0 else None


def _paths(root: pathlib.Path, *args: str) -> list[str]:
    result = _git(root, *args, "--", ENTRY_DIR, ANALYSIS_DIR)
    if result.returncode != 0:
        detail = result.stderr.decode("utf-8", "replace").strip()
        raise RuntimeError(f"git {' '.join(args)} failed: {detail}")
    return [p for p in result.stdout.decode("utf-8", "replace").splitlines() if p]


def commit_problems(root: pathlib.Path, rev: str) -> list[str]:
    found: list[str] = []
    for path in _paths(
        root,
        "diff-tree",
        "--no-commit-id",
        "--name-only",
        "-r",
        "--no-renames",
        "--diff-filter=AM",
        rev,
    ):
        new = _text(root, f"{rev}:{path}")
        if new is None:
            continue
        what = problem(path, _text(root, f"{rev}^:{path}"), new)
        if what:
            found.append(f"{path}: {what}")
    return found


def worktree_problems(root: pathlib.Path) -> list[str]:
    found: list[str] = []
    paths = _paths(root, "diff", "--name-only", "--no-renames", "HEAD") + _paths(
        root, "ls-files", "-o", "--exclude-standard"
    )
    for path in sorted(set(paths)):
        try:
            new = (root / path).read_bytes().decode("utf-8", "replace")
        except (FileNotFoundError, IsADirectoryError):
            continue
        what = problem(path, _text(root, f"HEAD:{path}"), new)
        if what:
            found.append(f"{path}: {what}")
    return found


def check_freeze(root: pathlib.Path = ROOT, base: str | None = None) -> tuple[list[str], int, str, int]:
    refs = _git(root, "for-each-ref", "--format=%(refname)").stdout.decode("utf-8").split()
    if base is not None:
        master = base
    else:
        master = next(
            (r for r in ("refs/remotes/origin/master", "refs/heads/master") if r in refs),
            None,
        )
    if master is None:
        return ["no master ref found"], 0, "master", 0
    listed = _git(root, "rev-list", "--no-merges", "--reverse", f"{master}..HEAD")
    if listed.returncode != 0:
        detail = listed.stderr.decode("utf-8", "replace").strip()
        return [f"git rev-list failed: {detail}"], 0, master, 0
    commits = listed.stdout.decode("utf-8").split()
    problems: list[str] = []
    known = 0
    for rev in commits:
        found = commit_problems(root, rev)
        if found and rev in KNOWN:
            known += 1
            continue
        problems.extend(f"{rev[:7]} {p}" for p in found)
    problems.extend(f"working tree {p}" for p in worktree_problems(root))
    return problems, len(commits), master.rpartition("/")[2] or master, known


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Check prediction-freeze commit separation.")
    ap.add_argument("--root", type=pathlib.Path, default=ROOT)
    ap.add_argument("--base", default=None, help="Override base ref (default: origin/master or master)")
    args = ap.parse_args(argv)
    sys.stdout.reconfigure(encoding="utf-8")
    problems, commit_count, base_name, known = check_freeze(args.root.resolve(), args.base)
    for line in problems:
        print(line)
    known_note = f", {known} known" if known else ""
    status = "clean" if not problems else f"{len(problems)} problem(s)"
    print(f"check_freeze: {commit_count} commit(s) since {base_name} and working tree: {status}{known_note}")
    return 1 if problems else 0


if __name__ == "__main__":
    raise SystemExit(main())
