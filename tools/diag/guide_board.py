#!/usr/bin/env python3
"""Generate GUIDE.md's status board from docs/PLAN.md (with root PLAN.md fallback).

docs/PLAN.md is the single source of truth for step titles, capability classes,
and statuses. GUIDE.md renders the generated board between BEGIN and END markers
so the two cannot drift.

What PLAN must look like (the grammar this reads):

- a phase is a level-2 heading `## Phase X — <name>`; a finished phase's
  heading ends `— CLOSED <date>` and its first paragraph is the one- or
  two-sentence summary the board shows instead of steps;
- a step head is a list item whose bold run reads
  `**<ID> <title> — <class field>.**`, possibly wrapped over several lines.
  The title is what the board shows; the class is the first backticked
  capability class in the field (`R3`, `R2`, `I2`, `I1`, `M`, `V`); a field
  containing DONE, CLOSED or NO_CHANGE (with an optional date) ticks the step;
- a leaf with a row in the active workflow register shows `STATE / CLASS`;
  the register's rows are in the order of work, and its first open row is
  the board's Now (without one, the first open non-parent leaf in PLAN order).

Usage:
  python tools/diag/guide_board.py            # rewrite GUIDE's board in place
  python tools/diag/guide_board.py --check    # exit 1 if GUIDE's board is stale
  python tools/diag/guide_board.py --self-test
"""

from __future__ import annotations

import argparse
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
DEFAULT_GUIDE = ROOT / "GUIDE.md"

BEGIN = (
    "<!-- board: generated from docs/PLAN.md by "
    "`python tools/diag/guide_board.py`; edit docs/PLAN.md, never this block -->"
)
END = "<!-- end of generated board -->"
REGISTER_HEADING = "### Active workflow register"

PHASE = re.compile(r"^## Phase ([A-Z]) — (.+)$")
STEP = re.compile(r"^ *- \*\*([A-Z]\.\d+(?:\.\d+){0,2}) ")
CLASS = re.compile(r"`(R3|R2|I2|I1|M|V)`")
DONE = re.compile(r"\b(DONE|CLOSED|NO_CHANGE)\b(?: (\d{4}-\d{2}-\d{2}))?")
REGISTER_ROW = re.compile(
    r"^\|\s*([A-Z]\.\d+(?:\.\d+){0,2})\s*\|\s*([A-Z_]+)\s*\|\s*([A-Z]\d?)\s*\|"
)


class PlanError(Exception):
    """PLAN does not follow the grammar the board is generated from."""


def resolve_plan(root: pathlib.Path = ROOT) -> pathlib.Path:
    """Prefer docs/PLAN.md once migrated; fall back to root PLAN.md."""
    docs_plan = root / "docs" / "PLAN.md"
    if docs_plan.is_file():
        return docs_plan
    return root / "PLAN.md"


def _bold_run(lines: list[str], i: int) -> str:
    """The text of the bold run that opens on line i, joined across wraps."""
    joined = lines[i]
    j = i
    while joined.count("**") < 2:
        j += 1
        if j >= len(lines) or not lines[j].strip():
            raise PlanError(f"docs/PLAN.md:{i + 1}: step head's bold run never closes")
        joined += " " + lines[j].strip()
    start = joined.index("**") + 2
    return joined[start : joined.index("**", start)]


def _register_lines(lines: list[str]) -> list[str]:
    """Return lines belonging to the `### Active workflow register` section."""
    starts = [i for i, line in enumerate(lines) if line.rstrip() == REGISTER_HEADING]
    if not starts:
        return []
    start = starts[0] + 1
    end = len(lines)
    for j in range(start, len(lines)):
        if re.match(r"#{1,3} ", lines[j]):
            end = j
            break
    return lines[start:end]


def parse_plan(plan_text: str) -> list[dict]:
    """Return the phases in order with summary (if closed) and parsed steps."""
    lines = plan_text.split("\n")
    register: dict[str, tuple[str, str]] = {}
    for line in _register_lines(lines):
        m = REGISTER_ROW.match(line)
        if m and m.group(2) not in ("Workflow state",):
            register[m.group(1)] = (m.group(2), m.group(3))

    phases: list[dict] = []
    current: dict | None = None
    seen: set[str] = set()
    for i, line in enumerate(lines):
        ph = PHASE.match(line)
        if ph:
            current = {
                "letter": ph.group(1),
                "heading": line,
                "steps": [],
                "closed": "— CLOSED" in line,
                "summary": None,
            }
            phases.append(current)
            if current["closed"]:
                para: list[str] = []
                for nxt in lines[i + 1 :]:
                    if not nxt.strip():
                        if para:
                            break
                        continue
                    if nxt.startswith("#"):
                        break
                    para.append(nxt.rstrip())
                if not para:
                    raise PlanError(f"{line} has no summary paragraph")
                current["summary"] = "\n".join(para)
            continue
        if line.startswith("## "):
            current = None
            continue
        if current is None or current["closed"]:
            continue
        m = STEP.match(line)
        if not m:
            continue
        sid = m.group(1)
        if sid[0] != current["letter"]:
            raise PlanError(
                f"docs/PLAN.md:{i + 1}: step {sid} under Phase {current['letter']}"
            )
        if sid in seen:
            raise PlanError(f"docs/PLAN.md:{i + 1}: step {sid} defined twice")
        seen.add(sid)
        bold = _bold_run(lines, i)
        rest = bold[len(sid) + 1 :]
        if " — " not in rest:
            raise PlanError(f"docs/PLAN.md:{i + 1}: step {sid} head lacks ' — <class>'")
        title, field = rest.split(" — ", 1)
        done = DONE.search(field)
        cls = CLASS.search(field)
        if not done and not cls:
            raise PlanError(
                f"docs/PLAN.md:{i + 1}: step {sid} head names no capability class"
            )
        current["steps"].append(
            {
                "id": sid,
                "title": title.strip(),
                "cls": cls.group(1) if cls else None,
                "status": " ".join(g for g in done.groups() if g) if done else None,
                "register": register.get(sid),
            }
        )
    return phases


def register_order(plan_text: str) -> list[str]:
    """The leaves of the active workflow register, in its row order."""
    order: list[str] = []
    for line in _register_lines(plan_text.split("\n")):
        m = REGISTER_ROW.match(line)
        if (
            m
            and m.group(2) not in ("Workflow state",)
            and m.group(1) not in order
        ):
            order.append(m.group(1))
    return order


def build_board(plan_text: str) -> str:
    """The board text that belongs between BEGIN and END ('\\n' newlines)."""
    phases = parse_plan(plan_text)
    items = [s for p in phases for s in p["steps"]]
    open_steps = {s["id"]: s for s in items if s["status"] is None}
    now = next(
        (open_steps[sid] for sid in register_order(plan_text) if sid in open_steps),
        None,
    )
    for k, s in enumerate(items):
        if now is not None:
            break
        has_children = k + 1 < len(items) and items[k + 1]["id"].startswith(
            s["id"] + "."
        )
        if s["status"] is None and not has_children:
            now = s
    out: list[str] = []
    if now:
        now_cls = now["cls"] or (now["register"][1] if now["register"] else "")
        out.append(f"**Now: {now['id']}** (`{now_cls}`): {now['title'].rstrip('.')}.")
    else:
        out.append("**Now:** no open step.")
    for p in phases:
        out += ["", p["heading"], ""]
        if p["closed"]:
            out.append(p["summary"])
            continue
        for s in p["steps"]:
            indent = " " * (4 * (s["id"].count(".") - 1))
            if s["status"]:
                box, suffix = "x", s["status"]
            elif s["register"]:
                box, suffix = " ", f"**{s['register'][0]} / {s['register'][1]}**"
            else:
                box, suffix = " ", f"**{s['cls']}**"
            out.append(
                f"{indent}- [{box}] **{s['id']}** {s['title']} — {suffix}"
            )
    return "\n".join(out) + "\n"


def _split(guide_text: str) -> tuple[str, str, str]:
    if guide_text.count(BEGIN) != 1 or guide_text.count(END) != 1:
        raise PlanError(
            "GUIDE.md must hold exactly one board block between "
            "the generated-board markers"
        )
    a = guide_text.index(BEGIN) + len(BEGIN)
    b = guide_text.index(END)
    if a > b:
        raise PlanError("GUIDE.md's board markers are out of order")
    return guide_text[:a], guide_text[a:b], guide_text[b:]


def board_problems(guide_text: str, plan_text: str) -> list[str]:
    """Return [] when GUIDE's board equals the one PLAN generates, else problems."""
    try:
        _, block, _ = _split(guide_text.replace("\r\n", "\n"))
        want = "\n" + build_board(plan_text.replace("\r\n", "\n"))
    except PlanError as e:
        return [str(e)]
    if block != want:
        return [
            "GUIDE.md's board is stale against docs/PLAN.md: run "
            "`python tools/diag/guide_board.py`"
        ]
    return []


def write_board(
    plan_path: pathlib.Path | None = None,
    guide_path: pathlib.Path | None = None,
) -> None:
    plan_file = plan_path or resolve_plan(ROOT)
    guide_file = guide_path or DEFAULT_GUIDE
    raw = guide_file.read_bytes().decode("utf-8")
    crlf = "\r\n" in raw
    if crlf and raw.count("\r\n") != raw.count("\n"):
        raise PlanError("GUIDE.md has mixed line endings")
    head, _, tail = _split(raw.replace("\r\n", "\n"))
    plan = plan_file.read_text(encoding="utf-8").replace("\r\n", "\n")
    text = head + "\n" + build_board(plan) + tail
    guide_file.write_bytes(
        (text.replace("\n", "\r\n") if crlf else text).encode("utf-8")
    )


def self_test() -> int:
    plan = "\n".join(
        [
            "## Phase A — Old work — CLOSED 2026-01-01",
            "",
            "Everything was done.",
            "Twice.",
            "",
            "Pointer paragraph, not shown.",
            "",
            "### Active workflow register",
            "",
            "| Leaf | Workflow state | Class | Current decision |",
            "|---|---|---|---|",
            "| B.2 | RESEARCH | R3 | investigating |",
            "",
            "## Phase B — New work",
            "",
            "- **B.1 First step — `I1`, DONE 2026-02-02.** Body.",
            "- **B.2 Second step, wrapped",
            "  over two lines — `R3` investigation.** Body.",
            "- **B.3 Parent — `M`/`V`.** Body.",
            "    - **B.3.1 Child — `V`.** Body.",
            "        - **B.3.1.1 Leaf — `I2`.** Body.",
            "- Not a step: **B.9** is only cited here.",
            "",
            "## 3. Protocols",
            "- **B.7 Outside any phase — `V`.** Ignored.",
        ]
    )
    want = (
        "\n".join(
            [
                "**Now: B.2** (`R3`): Second step, wrapped over two lines.",
                "",
                "## Phase A — Old work — CLOSED 2026-01-01",
                "",
                "Everything was done.",
                "Twice.",
                "",
                "## Phase B — New work",
                "",
                "- [x] **B.1** First step — DONE 2026-02-02",
                "- [ ] **B.2** Second step, wrapped over two lines — **RESEARCH / R3**",
                "- [ ] **B.3** Parent — **M**",
                "    - [ ] **B.3.1** Child — **V**",
                "        - [ ] **B.3.1.1** Leaf — **I2**",
            ]
        )
        + "\n"
    )
    got = build_board(plan)
    if got != want:
        sys.stdout.write(
            f"FAIL: board self-test\n--- want\n{want}--- got\n{got}"
        )
        return 1
    guide = f"# G\n\n{BEGIN}\n{want}{END}\n\nrest\n"
    if board_problems(guide, plan):
        sys.stdout.write("FAIL: board self-test: a current board reads stale\n")
        return 1
    if not board_problems(guide.replace("Child", "Kid"), plan):
        sys.stdout.write("FAIL: board self-test: an edited board reads current\n")
        return 1
    reordered = plan.replace(
        "| B.2 | RESEARCH | R3 | investigating |",
        "| B.3.1.1 | READY_FOR_IMPLEMENTATION | I2 | first in order |\n"
        "| B.2 | RESEARCH | R3 | investigating |",
    )
    first = build_board(reordered).split("\n", 1)[0]
    if first != "**Now: B.3.1.1** (`I2`): Leaf.":
        sys.stdout.write(
            f"FAIL: board self-test: Now does not follow register (got {first!r})\n"
        )
        return 1
    no_register = "\n".join(
        line for line in plan.split("\n") if not line.startswith("| B.2 ")
    )
    if build_board(no_register).split("\n", 1)[0] != want.split("\n", 1)[0]:
        sys.stdout.write(
            "FAIL: board self-test: without a register row Now is not first open leaf\n"
        )
        return 1
    for bad, why in (
        (plan.replace(" — `V`.** Body.", ".** Body.", 1), "missing ' — '"),
        (plan.replace("- **B.3 Parent", "- **C.3 Parent"), "wrong phase"),
    ):
        try:
            build_board(bad)
        except PlanError:
            continue
        sys.stdout.write(f"FAIL: board self-test accepted a head with {why}\n")
        return 1
    sys.stdout.write(
        "board generator self-test: PASS (output, staleness, register order, 2 malformed heads)\n"
    )
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(
        description="Generate GUIDE.md's board from docs/PLAN.md."
    )
    ap.add_argument("--check", action="store_true", help="exit 1 if the board is stale")
    ap.add_argument("--self-test", action="store_true")
    ap.add_argument("--plan", type=pathlib.Path, help="override docs/PLAN.md path")
    ap.add_argument("--guide", type=pathlib.Path, help="override GUIDE.md path")
    args = ap.parse_args()
    sys.stdout.reconfigure(encoding="utf-8")
    if args.self_test:
        return self_test()
    plan_file = args.plan or resolve_plan(ROOT)
    guide_file = args.guide or DEFAULT_GUIDE
    try:
        if args.check:
            problems = board_problems(
                guide_file.read_text(encoding="utf-8"),
                plan_file.read_text(encoding="utf-8"),
            )
            for p in problems:
                sys.stdout.write(f"  {p}\n")
            return 1 if problems else 0
        write_board(plan_file, guide_file)
    except PlanError as e:
        sys.stdout.write(f"FAIL: {e}\n")
        return 1
    sys.stdout.write(
        f"GUIDE.md board regenerated from {plan_file.relative_to(ROOT) if plan_file.is_relative_to(ROOT) else plan_file}\n"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
