#!/usr/bin/env python3
"""Enforce Manta's inward Clean Architecture dependency DAG in src/**/*.zig.

Permitted module dependency edges (see docs/DESIGN.md):
- chess        -> chess
- score.zig    -> chess
- eval         -> eval, chess, score.zig
- search       -> search, eval, chess, score.zig
- engine       -> engine, search, eval, chess, score.zig
- manta.zig    -> engine, search, eval, chess, score.zig
- uci          -> uci, manta (never direct relative bypasses into chess/eval/search/engine)
- main.zig     -> composition root (uci, manta, engine, etc.)
- generate_kpk.zig -> standalone generator (eval, chess)

Inward domain/policy layers (chess, score.zig, eval, search, engine) must never
import src/uci/ or perform direct stdout/stderr/file I/O (`std.Io.File`,
`.stdout()`, `.stderr()`).

Usage:
  python tools/diag/check_arch.py
"""
from __future__ import annotations

import argparse
import pathlib
import posixpath
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]

IMPORT_RE = re.compile(r'@import\(\s*"([^"]+)"\s*\)')
LINE_COMMENT_RE = re.compile(r"//[^\n]*")

INWARD_LAYERS = {"chess", "score.zig", "eval", "search", "engine"}
FORBIDDEN_INWARD_TOKENS = (
    "std.Io.File",
    ".stdout()",
    ".stderr()",
)

ALLOWED_IMPORTS: dict[str, set[str]] = {
    "chess": {"chess"},
    "score.zig": {"chess"},
    "eval": {"eval", "chess", "score.zig"},
    "search": {"search", "eval", "chess", "score.zig"},
    "engine": {"engine", "search", "eval", "chess", "score.zig"},
    "manta.zig": {"engine", "search", "eval", "chess", "score.zig"},
    "uci": {"uci", "manta"},
    "generate_kpk.zig": {"eval", "chess"},
    "main.zig": {"uci", "manta", "engine", "search", "eval", "chess", "score.zig"},
}

IGNORED_NAMED_IMPORTS = {
    "std",
    "builtin",
    "root",
    "c",
}


def strip_line_comments(text: str) -> str:
    """Remove Zig `//` comments so commented examples do not trigger false hits."""
    return LINE_COMMENT_RE.sub("", text)


def layer_of(rel_under_src: str) -> str:
    """Return the architectural layer name for a POSIX path relative to `src/`."""
    return rel_under_src.split("/", 1)[0]


def resolve_import_layer(rel_under_src: str, target: str) -> str | None:
    """Resolve an `@import(...)` target to its layer name, or None for build/std modules."""
    if target in IGNORED_NAMED_IMPORTS or target.endswith("_options"):
        return None
    if target == "manta":
        return "manta"
    if not target.endswith(".zig") and "/" not in target:
        return None
    src_dir = posixpath.dirname(rel_under_src)
    joined = posixpath.normpath(posixpath.join(src_dir, target)) if src_dir else posixpath.normpath(target)
    if joined.startswith("../") or joined == "..":
        return f"<outside:{joined}>"
    return layer_of(joined)


def check_source_file(rel_under_src: str, text: str) -> list[str]:
    """Validate imports and I/O boundaries for one file under `src/`."""
    errors: list[str] = []
    layer = layer_of(rel_under_src)
    code = strip_line_comments(text)
    full_rel = f"src/{rel_under_src}"

    if layer in INWARD_LAYERS:
        for token in FORBIDDEN_INWARD_TOKENS:
            if token in code:
                errors.append(
                    f"{full_rel}: inward layer `{layer}` uses forbidden outer I/O token `{token}`"
                )

    allowed = ALLOWED_IMPORTS.get(layer)
    for match in IMPORT_RE.finditer(code):
        raw_target = match.group(1)
        dst_layer = resolve_import_layer(rel_under_src, raw_target)
        if dst_layer is None:
            continue
        if allowed is None:
            continue
        if dst_layer not in allowed:
            if layer == "uci" and dst_layer in {"chess", "eval", "search", "engine", "score.zig"}:
                errors.append(
                    f"{full_rel}: UCI adapter bypasses `manta` facade with direct import `{raw_target}`"
                )
            elif layer == "manta.zig" and dst_layer == "uci":
                errors.append(
                    f"{full_rel}: non-UCI library facade imports the UCI adapter (`{raw_target}`)"
                )
            else:
                errors.append(
                    f"{full_rel}: forbidden dependency `{layer}` -> `{dst_layer}` via `@import(\"{raw_target}\")`"
                )
    return errors


def check_arch(root: pathlib.Path = ROOT) -> tuple[list[str], int]:
    """Validate all `.zig` files under `<root>/src/`."""
    src_dir = root / "src"
    if not src_dir.is_dir():
        return ["src/ directory is missing"], 0

    errors: list[str] = []
    checked = 0
    for zig_file in sorted(src_dir.rglob("*.zig")):
        checked += 1
        rel = zig_file.relative_to(src_dir).as_posix()
        text = zig_file.read_text(encoding="utf-8")
        errors.extend(check_source_file(rel, text))
    if checked == 0:
        errors.append("src/ contains no .zig files")
    return errors, checked


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(
        description="Enforce Manta's inward dependency DAG in src/**/*.zig."
    )
    ap.add_argument(
        "--root",
        type=pathlib.Path,
        default=ROOT,
        help="Repository root directory.",
    )
    args = ap.parse_args(argv)
    errors, checked = check_arch(args.root.resolve())
    for err in errors:
        print(f"check_arch: ERROR: {err}", file=sys.stderr)
    if errors:
        print(f"check_arch: FAIL ({len(errors)} issue(s) across {checked} file(s))", file=sys.stderr)
        return 1
    print(f"check_arch: PASS ({checked} Zig source file(s) verified)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
