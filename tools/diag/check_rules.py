#!/usr/bin/env python3
"""Validate AGENTS.md, docs/rules/*.md budgets/parity, and triggered modules.

Checks:
- No alternate tool stubs, directories, or nested rule files (CLAUDE.md,
  CLAUDE.local.md, GEMINI.md, AGENTS.override.md, .claude/, .agents/rules/,
  .agent/rules/, nested AGENTS.md/CLAUDE.md/GEMINI.md, etc.).
- AGENTS.md exists, has no mixed line endings, <= 200 lines, <= 18,000 bytes
  under worst-case CRLF UTF-8 encoding, and never imports a rule module.
- Every module in AGENTS.md's trigger table exists under docs/rules/, every
  file in docs/rules/ is listed in the table, each module is <= 18,000 bytes
  under worst-case CRLF encoding, and its **Trigger:** and **Paths:** header
  lines match the table word-for-word.
- All Paths patterns are valid comma-separated backticked POSIX globs/prefixes.
- If docs/PLAN.md or PLAN.md exists, its `### Active workflow register`
  section is unique and <= 18,000 bytes under worst-case CRLF encoding.

Usage:
  python tools/diag/check_rules.py
  python tools/diag/check_rules.py --triggered [--base <rev>]
  python tools/diag/check_rules.py --triggered [PATH ...]
"""

from __future__ import annotations

import argparse
import functools
import os
import pathlib
import posixpath
import re
import subprocess
import sys
from typing import Iterable

ROOT = pathlib.Path(__file__).resolve().parents[2]
MAX_BYTES = 18_000
MAX_CORE_LINES = 200
ORIENTATION_BUDGET = 18_000
REGISTER_HEADING = "### Active workflow register"
RULES_REL_DIR = "docs/rules"

FORBIDDEN_ROOT_PATHS = (
    "CLAUDE.md",
    "CLAUDE.local.md",
    "GEMINI.md",
    "AGENTS.override.md",
    ".claude",
    ".agents",
    ".agent/rules",
)
FORBIDDEN_DIR_PREFIXES = (
    ".claude/",
    ".agents/",
    ".agent/rules/",
)
FORBIDDEN_NESTED_NAMES = {
    "AGENTS.md",
    "AGENTS.override.md",
    "CLAUDE.md",
    "CLAUDE.local.md",
    "GEMINI.md",
}
SKIP_WALK_DIRS = {
    ".git",
    ".zig-cache",
    "zig-out",
    "zig-pkg",
    "local",
    ".venv",
    "venv",
    "node_modules",
}

TRIGGER_LINE_RE = re.compile(r"^\*\*Trigger:\*\*\s*(.+?)\s*$")
PATHS_LINE_RE = re.compile(r"^\*\*Paths:\*\*\s*(.+?)\s*$")
MODULE_LINK_RE = re.compile(r"^\[([^\]]+)\]\(([^)]+)\)$")
BACKTICK_TOKEN_RE = re.compile(r"`([^`]+)`")
FENCE_RE = re.compile(r"(?ms)^(```|~~~).*?^\1[^\n]*$")
INLINE_SPAN_RE = re.compile(r"`[^`\n]*`")
INCLUDE_RE = re.compile(r"@\[[^\]\n]*\]\(([^)\s]+)\)")
IMPORT_RE = re.compile(r"(?<![\w@/.])@((?:~/|\.{0,2}/)?[\w.-]+(?:/[\w.-]+)*)")


class GitError(Exception):
    """Raised when a git query invoked by check_rules fails."""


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
        else:
            for seg in pat.rstrip("/").split("/"):
                if seg and seg != "**":
                    try:
                        _compile_segment(seg)
                    except re.error as exc:
                        errors.append(
                            f"{owner}: invalid character class in pattern {pat!r}: {exc}"
                        )
                        break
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


def _tree_files(root: pathlib.Path) -> list[str]:
    """Return sorted repo-relative POSIX paths for tracked+unignored files (or os.walk)."""
    top = subprocess.run(
        ["git", "-C", str(root), "rev-parse", "--show-toplevel"],
        capture_output=True,
        check=False,
    )
    if top.returncode == 0:
        try:
            top_resolved = pathlib.Path(
                top.stdout.decode("utf-8", errors="replace").strip()
            ).resolve()
            if top_resolved == root.resolve():
                listed = subprocess.run(
                    [
                        "git",
                        "-C",
                        str(root),
                        "ls-files",
                        "-z",
                        "--cached",
                        "--others",
                        "--exclude-standard",
                    ],
                    capture_output=True,
                    check=False,
                )
                if listed.returncode == 0:
                    return sorted(
                        {
                            p
                            for p in listed.stdout.decode("utf-8", errors="replace").split("\0")
                            if p
                        }
                    )
        except OSError:
            pass

    found: list[str] = []
    for base, dirs, names in os.walk(root):
        dirs[:] = [d for d in dirs if d not in SKIP_WALK_DIRS]
        for name in names:
            rel = os.path.relpath(os.path.join(base, name), root).replace("\\", "/")
            found.append(rel)
    return sorted(found)


def _find_module_imports(
    text: str, known_modules: set[str]
) -> list[str]:
    """Return rule module paths imported via @path or @[label](path) outside code."""
    prose = INLINE_SPAN_RE.sub(" ", FENCE_RE.sub(" ", text))
    raw_targets = INCLUDE_RE.findall(prose) + IMPORT_RE.findall(prose)
    imported: list[str] = []
    for raw in raw_targets:
        cleaned = raw.rstrip(".,;:").replace("\\", "/")
        norm = posixpath.normpath(cleaned)
        if norm in known_modules or norm.startswith(f"{RULES_REL_DIR}/"):
            if norm not in imported:
                imported.append(norm)
    return imported


def _check_plan_orientation(root: pathlib.Path) -> list[str]:
    """Ensure active PLAN register fits within ORIENTATION_BUDGET if present."""
    docs_plan = root / "docs" / "PLAN.md"
    root_plan = root / "PLAN.md"
    if docs_plan.is_file() and root_plan.is_file():
        return [
            "both docs/PLAN.md and root PLAN.md exist; remove legacy root PLAN.md"
        ]
    if docs_plan.is_file():
        plan_path = docs_plan
        label = "docs/PLAN.md"
    elif root_plan.is_file():
        plan_path = root_plan
        label = "PLAN.md"
    else:
        return []

    plan_text, errs = read_normalized(plan_path, label)
    if errs:
        return errs

    lines = plan_text.split("\n")
    starts = [i for i, line in enumerate(lines) if line.rstrip() == REGISTER_HEADING]
    if len(starts) != 1:
        return [
            f"{label}: expected exactly 1 '{REGISTER_HEADING}' section, found {len(starts)}"
        ]

    end = len(lines)
    for j in range(starts[0] + 1, len(lines)):
        if re.match(r"#{1,3} ", lines[j]):
            end = j
            break
    section_text = "\n".join(lines[starts[0] : end]) + "\n"
    size = crlf_byte_len(section_text)
    if size > ORIENTATION_BUDGET:
        return [
            f"{label}: '{REGISTER_HEADING}' is {size} bytes under CRLF "
            f"(limit {ORIENTATION_BUDGET})"
        ]
    return []


def check_rules(root: pathlib.Path = ROOT) -> tuple[list[str], list[dict]]:
    """Validate AGENTS.md, stubs/imports, docs/rules/*.md, and PLAN register."""
    errors: list[str] = []
    seen_forbidden: set[str] = set()

    for rel in FORBIDDEN_ROOT_PATHS:
        target = root / rel
        if target.exists() or target.is_symlink():
            seen_forbidden.add(rel)
            errors.append(
                f"forbidden alternate agent instruction path present: {rel} "
                "(AGENTS.md is the sole contract)"
            )

    for rel in _tree_files(root):
        if rel in seen_forbidden:
            continue
        base = rel.rsplit("/", 1)[-1]
        if any(rel.startswith(prefix) for prefix in FORBIDDEN_DIR_PREFIXES):
            if not any(rel.startswith(p + "/") for p in seen_forbidden):
                errors.append(
                    f"forbidden alternate agent rule path present: {rel} "
                    "(AGENTS.md is the sole contract)"
                )
        elif base in FORBIDDEN_NESTED_NAMES and rel != "AGENTS.md":
            errors.append(
                f"forbidden nested/alternate agent instruction file: {rel} "
                "(AGENTS.md is the sole contract)"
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

    for mod_imp in _find_module_imports(agents_text, table_paths | disk_files):
        errors.append(
            f"AGENTS.md imports rule module {mod_imp}; modules must be named by path, never imported"
        )

    for orphan in sorted(disk_files - table_paths):
        errors.append(
            f"unlisted file in {RULES_REL_DIR}/ (not in AGENTS.md table): {orphan}"
        )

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

    errors.extend(_check_plan_orientation(root))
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


def _run_git_z(root: pathlib.Path, *args: str) -> list[str]:
    """Run a NUL-delimited git command, raising GitError on non-zero exit."""
    proc = subprocess.run(
        ["git", "-C", str(root), *args],
        capture_output=True,
        check=False,
    )
    if proc.returncode != 0:
        detail = proc.stderr.decode("utf-8", errors="replace").strip()
        cmd_str = "git " + " ".join(args)
        raise GitError(f"{cmd_str} failed (exit {proc.returncode}): {detail}")
    return [item for item in proc.stdout.decode("utf-8", errors="replace").split("\0") if item]


def git_changed_paths(root: pathlib.Path, base: str = "master") -> list[str]:
    """Collect union of committed branch changes, working-tree changes, and untracked files."""
    committed = _run_git_z(root, "diff", "--no-renames", "--name-only", "-z", f"{base}...HEAD")
    worktree = _run_git_z(root, "diff", "--no-renames", "--name-only", "-z", "HEAD")
    untracked = _run_git_z(root, "ls-files", "-o", "--exclude-standard", "-z")
    return sorted(set(committed + worktree + untracked))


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
        help="List rule modules triggered by PATH... (or git changes vs --base + working tree).",
    )
    parser.add_argument(
        "--base",
        default=None,
        metavar="REF",
        help="Base git ref for --triggered when no PATHs are given (default: master).",
    )
    parser.add_argument(
        "--quiet",
        action="store_true",
        help="With --triggered, print only triggered module paths, one per line.",
    )
    args = parser.parse_args(argv)

    if args.base is not None and args.triggered is None:
        print("check_rules: ERROR: --base requires --triggered", file=sys.stderr)
        return 1
    if args.triggered and args.base is not None:
        print(
            "check_rules: ERROR: --base cannot be combined with explicit PATH arguments",
            file=sys.stderr,
        )
        return 1

    root = args.root.resolve()
    errors, modules = check_rules(root)
    if errors:
        for err in errors:
            print(f"check_rules: ERROR: {err}", file=sys.stderr)
        return 1

    if args.triggered is not None:
        if args.triggered:
            paths = args.triggered
        else:
            base = args.base if args.base is not None else "master"
            try:
                paths = git_changed_paths(root, base)
            except GitError as exc:
                print(f"check_rules: FAIL: {exc}", file=sys.stderr)
                return 1

        hits = triggered_modules(modules, paths)
        if args.quiet:
            for mod_path, _ in hits:
                print(mod_path)
            return 0

        if not paths:
            print("check_rules: no changed paths to check")
        elif not hits:
            print(f"check_rules: no rule modules triggered for {len(paths)} path(s)")
        else:
            for mod_path, matched in hits:
                print(f"{mod_path}: {', '.join(matched)}")
        print(
            "Reminder: Paths triggers only -- check each module's Trigger (activity) "
            "column in AGENTS.md by hand."
        )
        return 0

    print(f"check_rules: PASS ({len(modules)} rule module(s) verified)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
