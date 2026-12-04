#!/usr/bin/env python3
"""Fail when a ledger entry and its index row disagree on the disposition.

An entry (`docs/experiments/MAN-<area><N>.md`) states its disposition on one
line:

  - Disposition: <word>[ then `,` `.` `;` `:` or ` — ` and any explanation]

and its index row in `docs/EXPERIMENTS.md` (`| [MAN-...](experiments/MAN-....md)
| <leaf> | <summary> | <disposition> |`) starts its Disposition cell with the
same leading word.

Usage:
  python tools/diag/check_dispositions.py
"""
from __future__ import annotations

import argparse
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
INDEX_REL = pathlib.Path("docs") / "EXPERIMENTS.md"
ENTRIES_REL = pathlib.Path("docs") / "experiments"
EXEMPT_REL = pathlib.Path("tools") / "diag" / "disposition_exempt.txt"

DISPOSITIONS = (
    "accepted",
    "retained",
    "rejected",
    "refuted",
    "inconclusive",
    "observation",
    "no-change",
    "deferred",
    "withdrawn",
    "open",
)
WORD = "|".join(re.escape(word) for word in DISPOSITIONS)
ENTRY_LINE = re.compile(rf"^- Disposition:\s*({WORD})(?=\s*$|[.,;:]|\s+—)", re.MULTILINE)
# Match 3- or 4-column index tables:
# | [MAN-S01](experiments/MAN-S01.md) | <leaf> | <summary> | <disposition> |
INDEX_ROW = re.compile(
    r"^\| \[(MAN-[A-Z]+\d+)\]\(experiments/\1\.md\) \|(?:[^|\n]*\|){1,2}([^|\n]*)\|\s*$",
    re.MULTILINE,
)
INDEX_CELL = re.compile(rf"^({WORD})(?=\s*$|[.,;:]|\s+—)")


def entry_disposition(text: str) -> str | None | list[str]:
    """Return the entry's disposition word, None if missing, or list if duplicated."""
    words = ENTRY_LINE.findall(text)
    if not words:
        return None
    return words[0] if len(words) == 1 else words


def index_dispositions(text: str) -> dict[str, list[str | None]]:
    """Map each linked MAN ID to the leading disposition word of each index row."""
    rows: dict[str, list[str | None]] = {}
    for match in INDEX_ROW.finditer(text):
        cell = INDEX_CELL.match(match.group(2).strip())
        rows.setdefault(match.group(1), []).append(cell.group(1) if cell else None)
    return rows


def load_exempt(text: str, label: str = "disposition_exempt.txt") -> set[str]:
    """Parse one MAN ID per line; `#` starts a comment."""
    exempt: set[str] = set()
    for number, line in enumerate(text.splitlines(), 1):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if not re.fullmatch(r"MAN-[A-Z]+\d+", line):
            raise ValueError(f"{label}:{number}: expected one ledger ID, got {line!r}")
        if line in exempt:
            raise ValueError(f"{label}:{number}: {line} listed twice")
        exempt.add(line)
    return exempt


def problems(entries: dict[str, str], index: str, exempt: set[str]) -> list[str]:
    """Return all disposition disagreements between entries and index."""
    found: list[str] = []
    rows = index_dispositions(index)
    for name in sorted(exempt - entries.keys()):
        found.append(f"{name}: exempt but has no entry file")
    for name, text in sorted(entries.items()):
        entry = entry_disposition(text)
        row = rows.get(name, [])
        if isinstance(entry, list):
            found.append(f"{name}: the entry states a disposition {len(entry)} times")
            continue
        if len(row) > 1:
            found.append(f"{name}: {len(row)} index rows")
            continue
        cell = row[0] if row else None
        if name in exempt:
            if entry is not None and cell is not None:
                found.append(
                    f"{name}: carries the form on both sides; remove it from disposition_exempt.txt"
                )
            continue
        if not row:
            found.append(f"{name}: no index row")
        elif cell is None:
            found.append(
                f"{name}: the index row's disposition starts with none of {', '.join(DISPOSITIONS)}"
            )
        if entry is None:
            found.append(f"{name}: no `- Disposition: <word>` line")
        if entry is not None and cell is not None and entry != cell:
            found.append(f"{name}: the entry says {entry}, the index row {cell}")
    return found


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Check experiment disposition sync.")
    ap.add_argument("--root", type=pathlib.Path, default=ROOT)
    args = ap.parse_args(argv)
    sys.stdout.reconfigure(encoding="utf-8")

    root = args.root.resolve()
    exempt_path = root / EXEMPT_REL
    try:
        exempt = (
            load_exempt(exempt_path.read_text(encoding="utf-8"), exempt_path.name)
            if exempt_path.is_file()
            else set()
        )
    except ValueError as error:
        print(error)
        return 1

    entries_dir = root / ENTRIES_REL
    entries = (
        {path.stem: path.read_text(encoding="utf-8") for path in sorted(entries_dir.glob("MAN-*.md"))}
        if entries_dir.is_dir()
        else {}
    )
    index_path = root / INDEX_REL
    index_text = index_path.read_text(encoding="utf-8") if index_path.is_file() else ""
    found = problems(entries, index_text, exempt)
    for line in found:
        print(line)
    print(f"check_dispositions: {len(entries)} entries, {len(exempt)} exempt, {len(found)} problem(s)")
    return 1 if found else 0


if __name__ == "__main__":
    raise SystemExit(main())
