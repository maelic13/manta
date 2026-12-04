#!/usr/bin/env python3
"""Show an agent what to read in docs/PLAN.md, and where.

docs/PLAN.md is the forward roadmap and too large to load whole on every
session. This prints the active orientation slices with line ranges and CRLF
byte sizes so each read is bounded:

- with no argument: the current open leaf, the `### Active workflow register`
  in row order, and the spans of key named sections;
- with a step ID: that step's head, register row, parent spans, sub-steps,
  and optionally its text (`--text`).

Usage:
  python tools/diag/plan_leaf.py              # register and current leaf
  python tools/diag/plan_leaf.py A.2.1        # one step
  python tools/diag/plan_leaf.py A.2.1 --text # one step with its text
"""
from __future__ import annotations

import argparse
import pathlib
import re
import sys

DIAG_DIR = pathlib.Path(__file__).resolve().parent
if str(DIAG_DIR) not in sys.path:
    sys.path.insert(0, str(DIAG_DIR))

import guide_board

ROOT = DIAG_DIR.parents[1]
PLAN = ROOT / "docs" / "PLAN.md"
REGISTER = "### Active workflow register"
NAMED = (
    "## 2. Operating rules",
    "### Workflow states and capability classes",
    "### Current checkpoint",
    "### Holds and obligations",
    REGISTER,
)
HEADING = re.compile(r"^(#{1,6}) ")
ROW = re.compile(
    r"^\|\s*([A-Z]\.\d+(?:\.\d+){0,2})\s*\|\s*([A-Z_]+)\s*\|\s*([A-Z]\d?)\s*\|\s*(.*?)\s*\|\s*$"
)


def section_span(lines: list[str], heading: str) -> tuple[int, int] | None:
    """(first, last) 1-based lines of the section `heading` opens, or None."""
    for i, line in enumerate(lines):
        if line.rstrip() == heading:
            m_head = HEADING.match(line)
            if not m_head:
                return None
            level = len(m_head.group(1))
            for j in range(i + 1, len(lines)):
                m = HEADING.match(lines[j])
                if m and len(m.group(1)) <= level:
                    return i + 1, j
            return i + 1, len(lines)
    return None


def step_spans(lines: list[str]) -> dict[str, tuple[int, int]]:
    """{step ID: (first, last)} for every step head of an open phase."""
    heads: list[tuple[int, str | None]] = []
    phase_open = False
    for i, line in enumerate(lines):
        if line.startswith("## "):
            phase_open = bool(guide_board.PHASE.match(line)) and "— CLOSED" not in line
            heads.append((i, None))
            continue
        if HEADING.match(line):
            heads.append((i, None))
            continue
        m = guide_board.STEP.match(line)
        if phase_open and m:
            heads.append((i, m.group(1)))
    spans: dict[str, tuple[int, int]] = {}
    for k, (i, sid) in enumerate(heads):
        if sid is None or sid in spans:
            continue
        end = len(lines)
        for j, other in heads[k + 1 :]:
            if other is None or not other.startswith(sid + "."):
                end = j
                break
        while end > i + 1 and not lines[end - 1].strip():
            end -= 1
        spans[sid] = (i + 1, end)
    return spans


def register_rows(lines: list[str]) -> list[tuple[str, str, str, str, int]]:
    """The active workflow register's rows in order: (leaf, state, class, decision, line)."""
    span = section_span(lines, REGISTER)
    if span is None:
        return []
    first, last = span
    rows: list[tuple[str, str, str, str, int]] = []
    seen: set[str] = set()
    for n in range(first, last + 1):
        m = ROW.match(lines[n - 1])
        if m and m.group(2) != "Workflow state" and m.group(1) not in seen:
            seen.add(m.group(1))
            rows.append((m.group(1), m.group(2), m.group(3), m.group(4), n))
    return rows


def size(lines: list[str], span: tuple[int, int]) -> int:
    """Bytes of a span under worst-case CRLF encoding."""
    return sum(len(line.encode("utf-8")) + 2 for line in lines[span[0] - 1 : span[1]])


def where(lines: list[str], span: tuple[int, int]) -> str:
    return f"docs/PLAN.md:{span[0]}-{span[1]} ({size(lines, span):,} bytes)"


def parents(sid: str) -> list[str]:
    """A.2.1.1 -> [A.2.1, A.2]."""
    parts = sid.split(".")
    return [".".join(parts[:k]) for k in range(len(parts) - 1, 1, -1)]


def overview(plan_text: str) -> list[str]:
    """Build the no-argument orientation report."""
    lines = plan_text.split("\n")
    steps = {s["id"]: s for p in guide_board.parse_plan(plan_text) for s in p["steps"]}
    spans = step_spans(lines)
    rows = register_rows(lines)
    out: list[str] = []
    now = next((r for r in rows if r[0] in steps and steps[r[0]]["status"] is None), None)
    if now:
        out.append(
            f"Current leaf: {now[0]} ({now[1]} / {now[2]}), {steps[now[0]]['title']}"
        )
        out.append(f"  its text: {where(lines, spans[now[0]])}")
        for parent in parents(now[0]):
            if parent in spans:
                out.append(f"  under {parent}: {where(lines, spans[parent])}")
    else:
        out.append("Current leaf: none; the register has no open row")
    span = section_span(lines, REGISTER)
    if span:
        out.append("")
        out.append(f"Register, in the order of work: {where(lines, span)}")
        out.append("Read a row in full before acting on it.")
        for leaf, state, cls, decision, n in rows:
            short = decision if len(decision) <= 96 else decision[:95].rstrip() + "…"
            out.append(f"  {leaf:<9s} {state:<25s} {cls:<2s} {n:5d}  {short}")
    out.append("")
    for heading in NAMED[:-1]:
        sec = section_span(lines, heading)
        if sec:
            out.append(f"{heading.lstrip('# ')}: {where(lines, sec)}")
    return out


def one_step(plan_text: str, sid: str, with_text: bool) -> list[str] | None:
    """Build the single-step report, or None if `sid` is not in an open phase."""
    lines = plan_text.split("\n")
    steps = {s["id"]: s for p in guide_board.parse_plan(plan_text) for s in p["steps"]}
    spans = step_spans(lines)
    if sid not in steps or sid not in spans:
        return None
    step = steps[sid]
    state = (
        step["status"]
        or (f"{step['register'][0]} / {step['register'][1]}" if step["register"] else step["cls"])
    )
    out = [
        f"{sid} ({state}), {step['title']}",
        f"  its text: {where(lines, spans[sid])}",
    ]
    for parent in parents(sid):
        if parent in spans:
            out.append(f"  under {parent}: {where(lines, spans[parent])}")
    kids = [
        k for k in steps if k.startswith(sid + ".") and k.count(".") == sid.count(".") + 1
    ]
    if kids:
        kid_labels = ", ".join(
            f"{k}{' (done)' if steps[k]['status'] else ''}" for k in kids
        )
        out.append(f"  sub-steps: {kid_labels}")
    row = [r for r in register_rows(lines) if r[0] == sid]
    if row:
        out.append(f"  register row, docs/PLAN.md:{row[0][4]}: {row[0][3]}")
    elif step["status"] is None and not kids:
        out.append("  no register row: not an open leaf of the active phase")
    if with_text:
        first, last = spans[sid]
        out.append("")
        out.extend(lines[first - 1 : last])
    return out


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Show what to read in docs/PLAN.md.")
    ap.add_argument("step", nargs="?", help="a step ID, such as A.2.1")
    ap.add_argument("--text", action="store_true", help="print the step's text too")
    ap.add_argument("--plan", type=pathlib.Path, default=PLAN, help="override docs/PLAN.md path")
    args = ap.parse_args(argv)
    sys.stdout.reconfigure(encoding="utf-8")
    if not args.plan.is_file():
        sys.stdout.write(f"FAIL: {args.plan} is missing\n")
        return 1
    plan_text = args.plan.read_bytes().decode("utf-8").replace("\r\n", "\n")
    try:
        report = one_step(plan_text, args.step, args.text) if args.step else overview(plan_text)
    except guide_board.PlanError as exc:
        sys.stdout.write(f"FAIL: {exc}\n")
        return 1
    if report is None:
        sys.stdout.write(
            f"FAIL: {args.step} is not a step of an open phase in docs/PLAN.md; a "
            "closed phase's steps are in local/docs/archive/ and Git's history\n"
        )
        return 1
    sys.stdout.write("\n".join(report) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
