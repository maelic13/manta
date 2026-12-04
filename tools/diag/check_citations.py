#!/usr/bin/env python3
"""Fail on a cited commit hash the repository can no longer reach.

Tracked files cite commits as backticked hex (`986b658`). Every cited Manta
commit must stay reachable from `master`, a release tag, a local branch,
`HEAD`, or a fetched GitHub PR ref (`refs/remotes/origin/pr/*`). Any hash
from outside Manta (donor commits, vendored upstream commits, historical
pre-squash hashes) must be documented in `tools/diag/citation_foreign.tsv`.
A hash written with an ellipsis (`aac92114…`) is treated as a truncated digest
unless it resolves to a local commit.

Usage:
  python tools/diag/check_citations.py
  python tools/diag/check_citations.py --prune
  python tools/diag/check_citations.py --require-pr-refs
"""
from __future__ import annotations

import argparse
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
FOREIGN_REL = pathlib.Path("tools") / "diag" / "citation_foreign.tsv"
EXTENSIONS = (".md", ".txt", ".toml", ".ps1", ".py", ".zig", ".json")
SKIP_PREFIXES = ("analysis/arm_patches/",)
CITATION = re.compile(r"`([0-9a-f]{7,40})(…)?`")


def citations(text: str) -> list[tuple[int, str, bool]]:
    """Return (line_no, hash, truncated) for every backticked hex token (excluding pure digits)."""
    found: list[tuple[int, str, bool]] = []
    for number, line in enumerate(text.splitlines(), 1):
        for match in CITATION.finditer(line):
            token = match.group(1)
            if not token.isdigit():
                found.append((number, token, match.group(2) is not None))
    return found


def load_foreign(text: str, label: str = "citation_foreign.tsv") -> dict[str, str]:
    """Parse `hash<TAB>description` lines; `#` starts a comment."""
    entries: dict[str, str] = {}
    for number, line in enumerate(text.splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        token, sep, what = line.partition("\t")
        if not sep or not re.fullmatch(r"[0-9a-f]{7,40}", token) or not what.strip():
            raise ValueError(f"{label}:{number}: expected `hash<TAB>description`")
        if token in entries:
            raise ValueError(f"{label}:{number}: {token} listed twice")
        entries[token] = what.strip()
    return entries


def prune_foreign(raw: bytes, uncited: set[str]) -> bytes:
    """Drop entries in `uncited` while preserving all other lines byte-for-byte."""
    return b"".join(
        line
        for line in raw.splitlines(keepends=True)
        if line.partition(b"\t")[0].decode("ascii", "replace") not in uncited
    )


def classify(
    token: str,
    resolve,
    reachable: set[str],
    foreign: dict[str, str],
    truncated: bool = False,
) -> str | None:
    """Return None when the citation is valid, else an error message."""
    full = resolve(token)
    if full is not None and full in reachable:
        return None
    if token in foreign or (full is None and truncated):
        return None
    if full is not None:
        return "a commit on no kept ref (not on master, a PR, a tag, or a local branch)"
    return "not a commit here, and not a listed foreign identifier"


def _git(root: pathlib.Path, *args: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", "-C", str(root), *args],
        capture_output=True,
        text=True,
        encoding="utf-8",
    )


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Verify commit citation reachability.")
    ap.add_argument("--root", type=pathlib.Path, default=ROOT)
    ap.add_argument(
        "--prune",
        action="store_true",
        help="Remove foreign entries that no tracked file cites any more.",
    )
    ap.add_argument(
        "--require-pr-refs",
        action="store_true",
        help="Fail if refs/remotes/origin/pr/* are not fetched in this clone.",
    )
    args = ap.parse_args(argv)
    sys.stdout.reconfigure(encoding="utf-8")

    root = args.root.resolve()
    foreign_path = root / FOREIGN_REL
    refs = _git(root, "for-each-ref", "--format=%(refname)").stdout.split()
    prs = [r for r in refs if r.startswith("refs/remotes/origin/pr/")]
    if args.require_pr_refs and not prs:
        print(
            'no PR refs here; fetch them first: git fetch origin "+refs/pull/*/head:refs/remotes/origin/pr/*"'
        )
        return 1
    master = next(
        (r for r in ("refs/remotes/origin/master", "refs/heads/master") if r in refs),
        None,
    )
    if master is None:
        print("no master ref")
        return 1
    tips = [
        master,
        "HEAD",
        *prs,
        *[r for r in refs if r.startswith(("refs/heads/", "refs/tags/"))],
    ]
    rev_list = _git(root, "rev-list", *tips)
    if rev_list.returncode != 0:
        print(f"git rev-list failed: {rev_list.stderr.strip()}")
        return 1
    reachable = set(rev_list.stdout.split())

    def resolve(token: str) -> str | None:
        result = _git(root, "rev-parse", "--verify", "--quiet", f"{token}^{{commit}}")
        return result.stdout.strip() if result.returncode == 0 else None

    try:
        foreign = (
            load_foreign(foreign_path.read_text(encoding="utf-8"), foreign_path.name)
            if foreign_path.is_file()
            else {}
        )
    except ValueError as exc:
        print(exc)
        return 1

    files = [
        f
        for f in _git(root, "ls-files").stdout.splitlines()
        if f.endswith(EXTENSIONS) and not f.startswith(SKIP_PREFIXES)
    ]
    problems: list[str] = []
    cited: set[str] = set()
    seen: dict[tuple[str, bool], str | None] = {}
    for name in files:
        try:
            text = (root / name).read_text(encoding="utf-8")
        except (UnicodeDecodeError, FileNotFoundError):
            continue
        for number, token, truncated in citations(text):
            cited.add(token)
            key = (token, truncated)
            if key not in seen:
                seen[key] = classify(token, resolve, reachable, foreign, truncated)
            if seen[key]:
                problems.append(f"{name}:{number}: `{token}`: {seen[key]}")

    uncited = set(foreign) - cited
    if args.prune and uncited and foreign_path.is_file():
        foreign_path.write_bytes(prune_foreign(foreign_path.read_bytes(), uncited))
        print(f"{foreign_path.name}: {len(uncited)} uncited entries removed")
        uncited = set()
    for token in sorted(uncited):
        problems.append(f"{foreign_path.name}: `{token}` is listed but no longer cited")
    for err in problems:
        print(err)
    status = "clean" if not problems else f"{len(problems)} problem(s)"
    print(f"check_citations: {len(seen)} cited hash(es) in {len(files)} file(s): {status}")
    return 1 if problems else 0


if __name__ == "__main__":
    raise SystemExit(main())
