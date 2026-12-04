#!/usr/bin/env python3
"""Validate AGENTS.md, docs/rules/*.md budgets/parity, and triggered modules.

Checks:
- No CLAUDE.md or .claude/ at repository root.
- AGENTS.md exists, has no mixed line endings, <= 200 lines, and <= 18,000
  bytes under worst-case CRLF UTF-8 encoding.
- Every module in AGENTS.md's trigger table exists under docs/rules/, every
  file in docs/rules/ is listed in the table, each module is <= 18,000 bytes
  under worst-case CRLF encoding, and its **Trigger:** and **Paths:** header
  lines match the table word-for-word.
- All Paths patterns are valid comma-separated backticked POSIX globs/prefixes.

Usage:
  python tools/diag/check_rules.py
  python tools/diag/check_rules.py --triggered [PATH ...]
  python tools/diag/check_rules.py --triggered --base origin/master
"""

from __future__ import annotations

import argparse
import functools
import pathlib
import re
import subprocess
import sys
from typing import Iterable

ROOT = pathlib.Path(__file__).resolve().parents[2]
MAX_BYTES = 18_000
MAX_CORE_LINES = 200
FORBIDDEN_AGENT_FILES = ("CLAUDE.md", ".claude")
RULES_REL_DIR = "docs/rules"

TRIGGER_LINE_RE = re.compile(r"^\*\*Trigger:\*\*\s*(.+?)\s*$")
PATHS_LINE_RE = re.compile(r"^\*\*Paths:\*\*\s*(.+?)\s*$")
MODULE_LINK_RE = re.compile(r"^\[([^\]]+)\]\(([^)]+)\)$")
BACKTICK_TOKEN_RE = re.compile(r"`([^`]+)`")


def crlf_byte_len(text: str) -> int:
    """Return UTF-8 byte length after normalizing newlines to CRLF."""
    normalized = text.replace("\r\n", "\n")
    return len(normalized.replace("\n", "\r\n").encode("utf-8"))


def read_normalized(path: pathlib.Path, rel_label: str) -> tuple[str, list[str]]:
    """Read UTF-8 text normalized to LF, reporting mixed line endings."""
    raw = path.read_bytes()
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        return "", [f"{rel_label}: invalid UTF-8 ({exc})"]
    errors: list[str] = []
    crlf_count = text.count("\r\n")
    lf_count = text.count("\n")
    if crlf_count and crlf_count != lf_count:
        errors.append(f"{rel_label}: mixed CRLF and LF line endings")
    if "\r" in text.replace("\r\n", ""):
        errors.append(f"{rel_label}: bare CR line endings")
    return text.replace("\r\n", "\n"), errors


def _split_md_row(line: str) -> list[str]:
    stripped = line.strip()
    if stripped.startswith("|"):
        stripped = stripped[1:]
    if stripped.endswith("|"):
        stripped = stripped[:-1]
    return [cell.strip() for cell in stripped.split("|")]


def _is_separator_row(cells: list[str]) -> bool:
    return bool(cells) and all(bool(re.fullmatch(r":?-{3,}:?", c)) for c in cells)


def parse_trigger_table(agents_text: str) -> tuple[list[dict], list[str]]:
    """Parse the | Module | Trigger | Paths | table from AGENTS.md."""
    lines = agents_text.split("\n")
    header_idx: int | None = None
    for idx, line in enumerate(lines):
        if not line.lstrip().startswith("|"):
            continue
        cells = _split_md_row(line)
        if cells == ["Module", "Trigger", "Paths"]:
            if header_idx is not None:
                return [], ["AGENTS.md: multiple Module/Trigger/Paths tables found"]
            header_idx = idx

    if header_idx is None:
        return [], ["AGENTS.md: missing `| Module | Trigger | Paths |` table"]

    if header_idx + 1 >= len(lines) or not _is_separator_row(
        _split_md_row(lines[header_idx + 1])
    ):
        return [], ["AGENTS.md: trigger table is missing its Markdown separator row"]

    modules: list[dict] = []
    errors: list[str] = []
    seen_paths: set[str] = set()

    for line_no, line in enumerate(lines[header_idx + 2 :], start=header_idx + 3):
        if not line.lstrip().startswith("|"):
            break
        cells = _split_md_row(line)
        if len(cells) != 3:
            errors.append(
                f"AGENTS.md:{line_no}: trigger table row must have 3 columns"
            )
            continue
        module_cell, trigger_cell, paths_cell = cells
        link_match = MODULE_LINK_RE.match(module_cell)
        if not link_match:
            errors.append(
                f"AGENTS.md:{line_no}: Module cell must be a Markdown link: {module_cell!r}"
            )
            continue
        rel_path = link_match.group(2).strip()
        if not rel_path.startswith(f"{RULES_REL_DIR}/") or not rel_path.endswith(".md"):
            errors.append(
                f"AGENTS.md:{line_no}: module link must live under {RULES_REL_DIR}/ and end in .md: {rel_path}"
            )
            continue
        if rel_path in seen_paths:
            errors.append(f"AGENTS.md:{line_no}: duplicate module entry: {rel_path}")
            continue
        seen_paths.add(rel_path)
        modules.append(
            {
                "path": rel_path,
                "trigger": trigger_cell,
                "paths_raw": paths_cell,
            }
        )

    if not modules and not errors:
        errors.append("AGENTS.md: trigger table contains no module rows")
    return modules, errors


def parse_module_header(text: str, rel_path: str) -> tuple[str | None, str | None, list[str]]:
    """Extract unique **Trigger:** and **Paths:** lines before the first ## heading."""
    trigger: str | None = None
    paths_raw: str | None = None
    errors: list[str] = []

    for line in text.split("\n"):
        if line.startswith("## "):
            break
        m_trig = TRIGGER_LINE_RE.match(line)
        if m_trig:
            if trigger is not None:
                errors.append(f"{rel_path}: duplicate **Trigger:** header line")
            trigger = m_trig.group(1)
            continue
        m_paths = PATHS_LINE_RE.match(line)
        if m_paths:
            if paths_raw is not None:
                errors.append(f"{rel_path}: duplicate **Paths:** header line")
            paths_raw = m_paths.group(1)

    if trigger is None:
        errors.append(f"{rel_path}: missing **Trigger:** header line before first section")
    if paths_raw is None:
        errors.append(f"{rel_path}: missing **Paths:** header line before first section")
    return trigger, paths_raw, errors


def parse_path_patterns(paths_raw: str, owner: str) -> tuple[list[str], list[str]]:
    """Parse and validate comma-separated backticked path globs/prefixes."""
    errors: list[str] = []
    if not paths_raw.strip():
        return [], [f"{owner}: Paths list is empty"]

    parts = [part.strip() for part in paths_raw.split(",")]
    patterns: list[str] = []
    seen: set[str] = set()

    for part in parts:
        if not part:
            errors.append(f"{owner}: empty entry in Paths list ({paths_raw!r})")
            continue
        m = BACKTICK_TOKEN_RE.fullmatch(part)
        if not m:
            errors.append(
                f"{owner}: Paths entry must be a single backticked pattern: {part!r}"
            )
            continue
        pat = m.group(1).strip()
        if not pat:
            errors.append(f"{owner}: blank pattern in Paths list")
            continue
        if "\\" in pat:
            errors.append(f"{owner}: use '/' instead of '\\' in pattern: {pat!r}")
        if pat.startswith("/") or pat.startswith("./"):
            errors.append(
                f"{owner}: pattern must be repo-relative without leading '/' or './': {pat!r}"
            )
        if "//" in pat:
            errors.append(f"{owner}: empty path segment '//' in pattern: {pat!r}")
        if ".." in pat.split("/"):
            errors.append(f"{owner}: '..' is forbidden in pattern: {pat!r}")
        if not _has_balanced_brackets(pat):
            errors.append(f"{owner}: unbalanced '[' bracket in pattern: {pat!r}")
        if pat in seen:
            errors.append(f"{owner}: duplicate pattern in Paths list: {pat!r}")
            continue
        seen.add(pat)
        patterns.append(pat)

    return patterns, errors


def _has_balanced_brackets(pattern: str) -> bool:
    idx = 0
    while idx < len(pattern):
        if pattern[idx] == "[":
            close = pattern.find("]", idx + 1)
            if close == -1 or close == idx + 1:
                return False
            idx = close + 1
        else:
            idx += 1
    return True


@functools.lru_cache(maxsize=256)
def _compile_segment(seg_pattern: str) -> re.Pattern[str]:
    out: list[str] = ["^"]
    idx = 0
    n = len(seg_pattern)
    while idx < n:
        ch = seg_pattern[idx]
        if ch == "*":
            out.append(".*")
            idx += 1
        elif ch == "?":
            out.append(".")
            idx += 1
        elif ch == "[":
            close = seg_pattern.find("]", idx + 1)
            if close == -1:
                out.append(re.escape(ch))
                idx += 1
            else:
                body = seg_pattern[idx + 1 : close]
                if body.startswith("!") or body.startswith("^"):
                    body = "^" + body[1:]
                out.append(f"[{body}]")
                idx = close + 1
        else:
            out.append(re.escape(ch))
            idx += 1
    out.append("$")
    return re.compile("".join(out))


def _match_segments(pat_segs: tuple[str, ...], path_segs: tuple[str, ...]) -> bool:
    @functools.lru_cache(maxsize=None)
    def dp(pi: int, si: int) -> bool:
        if pi == len(pat_segs) and si == len(path_segs):
            return True
        if pi < len(pat_segs) and pat_segs[pi] == "**":
            if dp(pi + 1, si):
                return True
            if si < len(path_segs) and dp(pi, si + 1):
                return True
            return False
        if pi == len(pat_segs) or si == len(path_segs):
            return False
        if _compile_segment(pat_segs[pi]).match(path_segs[si]) is None:
            return False
        return dp(pi + 1, si + 1)

    return dp(0, 0)


def match_pattern(rel_path: str, pattern: str) -> bool:
    """Match a repo-relative POSIX path against a Paths glob or directory prefix."""
    norm_path = rel_path.replace("\\", "/").lstrip("/")
    while norm_path.startswith("./"):
        norm_path = norm_path[2:]
    if not norm_path:
        return False
    if pattern.endswith("/"):
        return norm_path.startswith(pattern)
    pat_segs = tuple(pattern.split("/"))
    path_segs = tuple(norm_path.split("/"))
    return _match_segments(pat_segs, path_segs)


def check_rules(root: pathlib.Path = ROOT) -> tuple[list[str], list[dict]]:
    """Validate AGENTS.md and docs/rules/*.md; return (errors, parsed_modules)."""
    errors: list[str] = []

    for forbidden in FORBIDDEN_AGENT_FILES:
        target = root / forbidden
        if target.exists() or target.is_symlink():
            errors.append(
                f"forbidden agent instruction path present: {forbidden} (AGENTS.md is the sole contract)"
            )

    agents_path = root / "AGENTS.md"
    if not agents_path.is_file():
        errors.append("AGENTS.md is missing")
        return errors, []

    agents_text, read_errs = read_normalized(agents_path, "AGENTS.md")
    errors.extend(read_errs)

    line_count = len(agents_text.splitlines())
    if line_count > MAX_CORE_LINES:
        errors.append(
            f"AGENTS.md has {line_count} lines (limit {MAX_CORE_LINES})"
        )
    agents_bytes = crlf_byte_len(agents_text)
    if agents_bytes > MAX_BYTES:
        errors.append(
            f"AGENTS.md is {agents_bytes} bytes under CRLF (limit {MAX_BYTES})"
        )

    modules, table_errs = parse_trigger_table(agents_text)
    errors.extend(table_errs)

    rules_dir = root / RULES_REL_DIR
    if not rules_dir.is_dir():
        errors.append(f"{RULES_REL_DIR}/ directory is missing")
        return errors, modules

    disk_files = {
        f"{RULES_REL_DIR}/{p.name}"
        for p in sorted(rules_dir.iterdir())
        if p.is_file()
    }
    table_paths = {m["path"] for m in modules}

    for orphan in sorted(disk_files - table_paths):
        errors.append(f"unlisted file in {RULES_REL_DIR}/ (not in AGENTS.md table): {orphan}")

    for mod in modules:
        rel_path = mod["path"]
        mod_path = root / rel_path
        if not mod_path.is_file():
            errors.append(f"missing rule module referenced by AGENTS.md: {rel_path}")
            continue

        mod_text, mod_read_errs = read_normalized(mod_path, rel_path)
        errors.extend(mod_read_errs)

        mod_bytes = crlf_byte_len(mod_text)
        if mod_bytes > MAX_BYTES:
            errors.append(
                f"{rel_path} is {mod_bytes} bytes under CRLF (limit {MAX_BYTES})"
            )

        mod_trigger, mod_paths_raw, hdr_errs = parse_module_header(mod_text, rel_path)
        errors.extend(hdr_errs)

        if mod_trigger is not None and mod_trigger != mod["trigger"]:
            errors.append(
                f"{rel_path}: **Trigger:** mismatch vs AGENTS.md table\n"
                f"  AGENTS.md: {mod['trigger']}\n"
                f"  module:    {mod_trigger}"
            )
        if mod_paths_raw is not None and mod_paths_raw != mod["paths_raw"]:
            errors.append(
                f"{rel_path}: **Paths:** mismatch vs AGENTS.md table\n"
                f"  AGENTS.md: {mod['paths_raw']}\n"
                f"  module:    {mod_paths_raw}"
            )

        patterns, pat_errs = parse_path_patterns(mod["paths_raw"], rel_path)
        errors.extend(pat_errs)
        mod["patterns"] = patterns
        mod["crlf_bytes"] = mod_bytes

    return errors, modules


def triggered_modules(
    modules: list[dict], paths: Iterable[str]
) -> list[tuple[str, list[str]]]:
    """Return [(module_path, sorted_matched_paths), ...] in table order."""
    norm_paths = sorted(
        {
            p.replace("\\", "/").lstrip("/")
            for p in paths
            if p and p.strip()
        }
    )
    results: list[tuple[str, list[str]]] = []
    for mod in modules:
        patterns = mod.get("patterns", [])
        matched = [
            path
            for path in norm_paths
            if any(match_pattern(path, pat) for pat in patterns)
        ]
        if matched:
            results.append((mod["path"], matched))
    return results


def git_changed_paths(root: pathlib.Path, base: str | None = None) -> list[str]:
    """Collect changed/untracked paths from git working tree and optional base ref."""
    paths: set[str] = set()

    status = subprocess.run(
        ["git", "status", "--porcelain", "-z"],
        cwd=root,
        capture_output=True,
        check=False,
    )
    if status.returncode == 0:
        tokens = status.stdout.decode("utf-8", errors="replace").split("\0")
        idx = 0
        while idx < len(tokens):
            entry = tokens[idx]
            idx += 1
            if len(entry) < 4:
                continue
            code = entry[:2]
            path = entry[3:]
            if path:
                paths.add(path)
            if ("R" in code or "C" in code) and idx < len(tokens):
                # Also consume rename source path entry in -z output.
                if tokens[idx]:
                    paths.add(tokens[idx])
                idx += 1

    if base:
        diff = subprocess.run(
            ["git", "diff", "--name-only", "-z", f"{base}...HEAD"],
            cwd=root,
            capture_output=True,
            check=False,
        )
        if diff.returncode == 0:
            for item in diff.stdout.decode("utf-8", errors="replace").split("\0"):
                if item:
                    paths.add(item)

    return sorted(paths)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Check AGENTS.md + docs/rules/*.md budgets and trigger parity."
    )
    parser.add_argument(
        "--root",
        type=pathlib.Path,
        default=ROOT,
        help="Repository root directory (defaults to repo root).",
    )
    parser.add_argument(
        "--triggered",
        nargs="*",
        metavar="PATH",
        help="List rule modules triggered by PATH... (or git changed files if none given).",
    )
    parser.add_argument(
        "--base",
        metavar="REF",
        help="With --triggered (and no explicit paths), also include git diff REF...HEAD.",
    )
    parser.add_argument(
        "--quiet",
        action="store_true",
        help="With --triggered, print only triggered module paths, one per line.",
    )
    args = parser.parse_args(argv)

    root = args.root.resolve()
    errors, modules = check_rules(root)
    if errors:
        for err in errors:
            print(f"check_rules: ERROR: {err}", file=sys.stderr)
        return 1

    if args.triggered is not None:
        paths = args.triggered if args.triggered else git_changed_paths(root, args.base)
        hits = triggered_modules(modules, paths)
        if args.quiet:
            for mod_path, _ in hits:
                print(mod_path)
        elif not paths:
            print("check_rules: no changed paths to check")
        elif not hits:
            print(f"check_rules: no rule modules triggered for {len(paths)} path(s)")
        else:
            for mod_path, matched in hits:
                print(f"{mod_path}: {', '.join(matched)}")
        return 0

    print(f"check_rules: PASS ({len(modules)} rule module(s) verified)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
