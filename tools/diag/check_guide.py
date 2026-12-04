#!/usr/bin/env python3
"""Check GUIDE.md, docs/PLAN.md, docs/EXPERIMENTS.md, and doc links mechanically.

Guards:
1. Generated board freshness (`guide_board.board_problems`) and board-only
   `GUIDE.md` (title + generated board block, nothing else).
2. Sub-item indentation (4 spaces for depth 2, 8 spaces for depth 3), hanging
   parents, closed-phase summaries without checkboxes, and required phases A-I.
3. `SUPERSEDED -> <leaf>` markers pointing only to existing open leaves.
4. Bidirectional sync between `docs/PLAN.md` and `GUIDE.md` plus valid active
   workflow metadata (`### Active workflow register`, active phase read from
   `### Current checkpoint`), with no vendor model names on checklist lines.
5. Fingerprint sync between `docs/PLAN.md` (`Development head` and `Fingerprint`
   rows) and `docs/rules/engine.md` (supports `bench 6` = `N` and `N / EBF x.xxx`).
6. Ledger index sync between `docs/EXPERIMENTS.md` and `docs/experiments/MAN-*.md`.
7. Relative Markdown links and heading anchors across tracked `.md` files.
8. Backticked repository paths in current docs (skipping templates, gitignored
   paths, and explicitly marked planned paths).

Usage:
  python tools/diag/check_guide.py
  python tools/diag/check_guide.py --next 8
  python tools/diag/check_guide.py --self-test
"""
from __future__ import annotations

import argparse
import pathlib
import posixpath
import re
import subprocess
import sys

DIAG_DIR = pathlib.Path(__file__).resolve().parent
if str(DIAG_DIR) not in sys.path:
    sys.path.insert(0, str(DIAG_DIR))

import guide_board

ROOT = DIAG_DIR.parents[1]
GUIDE_REL = pathlib.Path("GUIDE.md")
PLAN_REL = pathlib.Path("docs") / "PLAN.md"
LEDGER_REL = pathlib.Path("docs") / "EXPERIMENTS.md"
ENTRIES_REL = pathlib.Path("docs") / "experiments"
RULE_CORE = "AGENTS.md"
RULE_MODULES_REL = pathlib.Path("docs") / "rules"

PARENT = re.compile(r"^- \[([ x])\] \*\*([A-Z]\.\d+)\*\*")
CHILD = re.compile(r"^( *)- \[([ x])\] \*\*([A-Z]\.\d+\.\d+(?:\.\d+)?)\*\*")
STRAY = re.compile(r"^ *- \[[ x]\] \*\*[A-Z]\.\d+(?:\.\d+){0,2} [^*]")
PHASE = re.compile(r"^## Phase ([A-Z])\b")
CLOSED_PHASE = re.compile(r"^## Phase ([A-Z])\b.*\bCLOSED\b")
REQUIRED_PHASES = set("ABCDEFGHI")

STEP_IN_PLAN = re.compile(r"(?<![\d.])%s(?![\d])")
SUPERSEDED = re.compile(
    r"\*\*([A-Z]\.\d+(?:\.\d+){0,2})\*\*.*?SUPERSEDED\s*->\s*"
    r"([A-Z]\.\d+(?:\.\d+){0,2})"
)
PLAN_DEFINITION = re.compile(r"\*\*([A-Z]\.\d+\.\d+(?:\.\d+)?)\s+\S")
WORKFLOW_ROW = re.compile(
    r"^\|\s*([A-Z]\.\d+(?:\.\d+){0,2})\s*\|\s*([A-Z_]+)\s*\|\s*([A-Z]\d?)\s*\|"
)
GUIDE_WORKFLOW = re.compile(
    r"\*\*([A-Z]\.\d+(?:\.\d+){0,2})\*\*.*?\*\*([A-Z_]+)\s*/\s*([A-Z]\d?)\*\*"
)
ACTIVE_PHASE_ROW = re.compile(r"^\|\s*Active phase\s*\|\s*`?Phase ([A-Z])`?\s*\|")
# Case-sensitive so lowercase ARM64 `neon` SIMD is never flagged.
MODEL_TAG = re.compile(r"\b(?:Gemini|Claude|Neon|Carbon|Opus|Sonnet|Fable|Flash|Astra|Terra|Sol)\b")
VALID_STATES = {
    "RESEARCH",
    "READY_FOR_IMPLEMENTATION",
    "IMPLEMENTED",
    "LOCAL_QUALIFIED",
    "GAME_GATE",
    "CLOSED",
}
VALID_CLASSES = {"R3", "R2", "I2", "I1", "M", "V"}

FINGERPRINT_EBF = re.compile(r"(\d{1,3}(?:,\d{3})+) / EBF (\d\.\d{3})")
FINGERPRINT_NODES = re.compile(r"`bench (?:6|13)(?: 1)?`[^`\n]{0,20}`(\d{1,3}(?:,\d{3})+)`")

INDEX_ROW = re.compile(r"^\| \[(MAN-[A-Z]+\d+)\]\(experiments/(MAN-[A-Z]+\d+)\.md\) \|")

CURRENT_DOCS = ("GUIDE.md", "docs/PLAN.md", "docs/PROCESS.md", "docs/DESIGN.md", "AGENTS.md")
REPO_PATH = re.compile(
    r"`((?:src|tests|tools|analysis|docs|config|third_party|build_support|logo|\.github)"
    r"/[^`\s]*)`"
)
TEMPLATE = re.compile(r"[<>*{}…]|\.\.\.")
PLANNED_HINT = re.compile(
    r"^\s*(?:,?\s*once added in\b|\(planned\b|\(once added in\b|,?\s*planned\b)",
    re.IGNORECASE,
)

FENCE_RE = re.compile(r"(?ms)^(`{3,}|~{3,}).*?^\1[^\n]*$")
INLINE_CODE_RE = re.compile(r"`[^`\n]*`")
MD_LINK_RE = re.compile(r"(?<!!)\[[^\]\n]*\]\(([^)\n]+)\)")


def active_phase_prefixes(plan_text: str) -> tuple[str, ...]:
    """Read the active phase letter from `### Current checkpoint` (e.g. `('A.',)`)."""
    for line in plan_text.splitlines():
        m = ACTIVE_PHASE_ROW.match(line)
        if m:
            return (f"{m.group(1)}.",)
    return ()


def _register_section_lines(lines: list[str]) -> list[tuple[int, str]]:
    """Return [(1-based line_no, line)] inside `### Active workflow register`."""
    heading = "### Active workflow register"
    for i, line in enumerate(lines):
        if line.rstrip() == heading:
            out: list[tuple[int, str]] = []
            for j in range(i + 1, len(lines)):
                if re.match(r"#{1,3} ", lines[j]):
                    break
                out.append((j + 1, lines[j]))
            return out
    return []


def parse_workflow_rows(
    lines: list[str], active_prefixes: tuple[str, ...]
) -> tuple[dict[str, tuple[str, str]], list[str]]:
    """Return active PLAN register metadata and any structural problems."""
    rows: dict[str, tuple[str, str]] = {}
    problems: list[str] = []
    section = _register_section_lines(lines)
    if not section:
        # Allow direct snippet calls in unit tests without a heading.
        section = list(enumerate(lines, 1))
    for n, line in section:
        match = WORKFLOW_ROW.match(line)
        if not match:
            continue
        leaf, state, capability = match.groups()
        if state == "Workflow state":
            continue
        if active_prefixes and not leaf.startswith(active_prefixes):
            continue
        if leaf in rows:
            problems.append(f"docs/PLAN.md:{n}: duplicate workflow metadata for {leaf}")
        rows[leaf] = (state, capability)
        if state not in VALID_STATES:
            problems.append(f"docs/PLAN.md:{n}: {leaf} has invalid workflow state {state}")
        if capability not in VALID_CLASSES:
            problems.append(f"docs/PLAN.md:{n}: {leaf} has invalid capability class {capability}")
    return rows, problems


def _extract_fingerprint(line: str) -> str | None:
    m_ebf = FINGERPRINT_EBF.search(line)
    if m_ebf:
        return m_ebf.group(0)
    m_nodes = FINGERPRINT_NODES.search(line)
    if m_nodes:
        return m_nodes.group(1)
    return None


def fingerprint_problems(plan_text: str, rule_texts: dict[str, str]) -> list[str]:
    """Check Development head fingerprint parity across docs/PLAN.md and rule modules."""
    problems: list[str] = []
    head = [line for line in plan_text.splitlines() if line.startswith("| Development head")]
    if len(head) != 1:
        return [
            f"docs/PLAN.md: {len(head)} '| Development head' checkpoint rows; "
            "the fingerprint must be declared in exactly one"
        ]
    canonical = _extract_fingerprint(head[0])
    if canonical is None:
        return [
            "docs/PLAN.md: the Development head row carries no recognized bench fingerprint"
        ]

    quoted = 0
    for name, text in rule_texts.items():
        for n, line in enumerate(text.splitlines(), 1):
            if "currently" in line or "fingerprint" in line.lower():
                found = _extract_fingerprint(line)
                if found is not None:
                    quoted += 1
                    if found != canonical:
                        problems.append(
                            f"{name}:{n}: fingerprint {found} disagrees with "
                            f"docs/PLAN.md Development head {canonical}"
                        )
    if not quoted:
        problems.append(
            "no rule file quotes the current fingerprint: the fingerprint check is passing on nothing"
        )
    for row in plan_text.splitlines():
        if row.startswith("| Fingerprint |"):
            found = _extract_fingerprint(row)
            if found and found != canonical:
                problems.append(
                    f"docs/PLAN.md Fingerprint row: fingerprint {found} disagrees with "
                    f"Development head {canonical}"
                )
    return problems


def guide_only_problems(guide_text: str) -> list[str]:
    """Ensure GUIDE.md holds only its title and the generated board block."""
    lines = guide_text.splitlines()
    if guide_board.BEGIN not in lines or guide_board.END not in lines:
        return []
    begin, end = lines.index(guide_board.BEGIN), lines.index(guide_board.END)
    outside = [
        n
        for n, line in enumerate(lines, 1)
        if (n - 1 < begin or n - 1 > end)
        and line.strip()
        and not (n - 1 < begin and line.startswith("# "))
    ]
    if not outside:
        return []
    return [
        f"GUIDE.md:{outside[0]}: {len(outside)} line(s) outside the board; "
        "GUIDE holds the board only, the rest belongs in docs/PLAN.md"
    ]


def dead_path_problems(texts: dict[str, str], exists) -> list[str]:
    """Check backticked repository paths in current docs exist (unless planned/template)."""
    problems: list[str] = []
    for name, text in texts.items():
        for n, line in enumerate(text.splitlines(), 1):
            for m in REPO_PATH.finditer(line):
                path = m.group(1).rstrip(".,;:")
                path = re.sub(r":\d+(?:-\d+)?$", "", path).split("#")[0]
                if TEMPLATE.search(path):
                    continue
                tail = line[m.end() :]
                if PLANNED_HINT.match(tail):
                    continue
                if not exists(path):
                    problems.append(
                        f"{name}:{n}: `{path}` exists neither on disk nor in gitignore"
                    )
    return problems


def closed_phase_problems(lines: list[str]) -> tuple[set[str], list[str]]:
    """Return closed phase letters and any checkbox left under a closed phase."""
    closed: set[str] = set()
    problems: list[str] = []
    current: str | None = None
    for n, line in enumerate(lines, 1):
        ph = PHASE.match(line)
        if ph:
            current = ph.group(1)
            if CLOSED_PHASE.match(line):
                closed.add(current)
            continue
        if line.startswith("## "):
            current = None
            continue
        if current in closed and (PARENT.match(line) or CHILD.match(line)):
            problems.append(
                f"GUIDE.md:{n}: Phase {current} is marked CLOSED but carries a checkbox; "
                "a closed phase is a summary"
            )
    return closed, problems


def ledger_problems(ledger_text: str, headings: dict[str, str]) -> list[str]:
    """Verify docs/EXPERIMENTS.md index rows match docs/experiments/MAN-*.md files."""
    problems: list[str] = []
    indexed: list[str] = []
    for n, line in enumerate(ledger_text.splitlines(), 1):
        m = INDEX_ROW.match(line)
        if m:
            if m.group(1) != m.group(2):
                problems.append(
                    f"docs/EXPERIMENTS.md:{n}: {m.group(1)} links {m.group(2)}.md"
                )
            indexed.append(m.group(1))
    for mid in sorted({r for r in indexed if indexed.count(r) > 1}):
        problems.append(f"docs/EXPERIMENTS.md: {mid} is indexed more than once")
    for mid in sorted(set(indexed) - set(headings)):
        problems.append(f"docs/EXPERIMENTS.md: {mid} has no docs/experiments/{mid}.md")
    for mid in sorted(set(headings) - set(indexed)):
        problems.append(
            f"docs/experiments/{mid}.md has no index row in docs/EXPERIMENTS.md"
        )
    for mid, first in sorted(headings.items()):
        if not first.startswith(f"# {mid} — "):
            problems.append(
                f"docs/experiments/{mid}.md: heading does not read '# {mid} — <title>'"
            )
    return problems


def heading_anchor(heading: str) -> str:
    """GitHub-compatible Markdown heading anchor."""
    out: list[str] = []
    for ch in heading.strip(" \t\r#"):
        if ch.isalnum():
            out.append(ch.lower())
        elif ch in (" ", "-"):
            out.append("-")
    return "".join(out)


def has_heading_anchor(content: str, wanted: str) -> bool:
    for line in content.splitlines():
        if len(line) < 2 or not line.startswith("#"):
            continue
        space = line.find(" ")
        if space == -1:
            continue
        if heading_anchor(line[space + 1 :]) == wanted:
            return True
    return False


def markdown_link_problems(root: pathlib.Path, md_files: list[str]) -> list[str]:
    """Check relative Markdown links and heading anchors across tracked `.md` files."""
    problems: list[str] = []
    cache: dict[str, str] = {}

    def read_doc(rel: str) -> str:
        if rel not in cache:
            cache[rel] = (root / rel).read_text(encoding="utf-8", errors="replace")
        return cache[rel]

    for rel in md_files:
        text = read_doc(rel)
        stripped = INLINE_CODE_RE.sub(" ", FENCE_RE.sub(" ", text))
        base_dir = posixpath.dirname(rel)
        for match in MD_LINK_RE.finditer(stripped):
            target = match.group(1).strip()
            if target.startswith("<") and target.endswith(">") and len(target) >= 2:
                target = target[1:-1]
            if not target or target.startswith(("https://", "http://", "mailto:")):
                continue
            path_part, _, anchor = target.partition("#")
            if not path_part:
                resolved = rel
            else:
                joined = posixpath.join(base_dir, path_part) if base_dir else path_part
                resolved = posixpath.normpath(joined)
            target_disk = root / resolved
            if not target_disk.exists():
                problems.append(f"{rel}: broken relative link `{target}`")
                continue
            if anchor and resolved.endswith(".md") and target_disk.is_file():
                if not has_heading_anchor(read_doc(resolved), anchor):
                    problems.append(f"{rel}: broken heading anchor `{target}`")
    return problems


def repository_path_exists(root: pathlib.Path, path: str) -> bool:
    if (root / path.rstrip("/")).exists():
        return True
    ignored = subprocess.run(
        ["git", "-C", str(root), "check-ignore", "-q", "--no-index", path],
        capture_output=True,
        check=False,
    )
    return ignored.returncode == 0


def tracked_markdown_files(root: pathlib.Path) -> list[str]:
    proc = subprocess.run(
        ["git", "-C", str(root), "ls-files"],
        capture_output=True,
        text=True,
        encoding="utf-8",
        check=False,
    )
    if proc.returncode == 0:
        return sorted(p for p in proc.stdout.splitlines() if p.endswith(".md"))
    return sorted(
        p.relative_to(root).as_posix()
        for p in root.rglob("*.md")
        if ".git" not in p.parts and "local" not in p.parts
    )


def actionable(lines: list[str]) -> list[tuple[str, str]]:
    """Return unticked leaf (id, text) pairs in board order."""
    items: list[tuple[int, str, bool, str]] = []
    for line in lines:
        m = PARENT.match(line)
        if m:
            items.append((0, m.group(2), m.group(1) == "x", line[m.end() :].strip(" -—")))
            continue
        k = CHILD.match(line)
        if k:
            items.append(
                (len(k.group(1)), k.group(3), k.group(2) == "x", line[k.end() :].strip(" -—"))
            )
    out: list[tuple[str, str]] = []
    for i, (indent, number, ticked, text) in enumerate(items):
        has_children = i + 1 < len(items) and items[i + 1][1].startswith(number + ".")
        if has_children:
            continue
        if not ticked:
            out.append((number, text))
    return out


def check_guide(root: pathlib.Path = ROOT) -> tuple[list[str], int, set[str], list[str]]:
    """Run all guide/plan/ledger/link checks under `root`."""
    guide_path = root / GUIDE_REL
    plan_path = root / PLAN_REL
    lines = guide_path.read_text(encoding="utf-8").splitlines() if guide_path.is_file() else []
    problems: list[str] = []
    parent: tuple[str, bool] | None = None
    kids: list[bool] = []
    phases: set[str] = set()
    steps = 0
    step_numbers: list[str] = []

    def close_parent() -> None:
        if parent is not None and kids and all(kids) and not parent[1]:
            problems.append(
                f"hanging parent: {parent[0]} has every sub-step ticked but is not ticked"
            )

    for n, line in enumerate(lines, 1):
        ph = PHASE.match(line)
        if ph:
            phases.add(ph.group(1))
        m = PARENT.match(line)
        if m:
            close_parent()
            parent = (m.group(2), m.group(1) == "x")
            kids = []
            steps += 1
            step_numbers.append(m.group(2))
            continue
        if STRAY.match(line):
            problems.append(
                f"GUIDE.md:{n}: text inside the step number's bold run; keep only the ID bold"
            )
        k = CHILD.match(line)
        if k:
            steps += 1
            step_numbers.append(k.group(3))
            indent = len(k.group(1))
            expected = 4 if k.group(3).count(".") == 2 else 8
            if indent != expected:
                problems.append(
                    f"GUIDE.md:{n}: sub-item {k.group(3)} indented {indent} spaces, "
                    f"must be {expected}"
                )
            if parent is not None and expected == 4:
                kids.append(k.group(2) == "x")
    close_parent()

    ticked: dict[str, bool] = {}
    headings: set[str] = set()
    last_parent: str | None = None
    for line in lines:
        m = PARENT.match(line)
        if m:
            last_parent = m.group(2)
            ticked[last_parent] = m.group(1) == "x"
            continue
        k = CHILD.match(line)
        if k:
            ticked[k.group(3)] = k.group(2) == "x"
            if last_parent is not None:
                headings.add(last_parent)
    for n, line in enumerate(lines, 1):
        marker = SUPERSEDED.search(line)
        if not marker:
            continue
        step, owner = marker.group(1), marker.group(2)
        if not ticked.get(step, False):
            problems.append(
                f"GUIDE.md:{n}: {step} carries SUPERSEDED but is not ticked"
            )
        if owner not in ticked:
            problems.append(
                f"GUIDE.md:{n}: {step} is SUPERSEDED -> {owner}, which is not on this board"
            )
        elif ticked[owner]:
            problems.append(
                f"GUIDE.md:{n}: {step} is SUPERSEDED -> {owner}, but {owner} is already ticked"
            )

    closed, closed_problems = closed_phase_problems(lines)
    problems.extend(closed_problems)

    plan_text = plan_path.read_text(encoding="utf-8") if plan_path.is_file() else ""
    if not plan_text:
        problems.append("docs/PLAN.md missing")
    else:
        problems.extend(guide_board.board_problems("\n".join(lines), plan_text))
        entries_dir = root / ENTRIES_REL
        entry_headings = (
            {
                p.stem: (p.read_text(encoding="utf-8").splitlines() or [""])[0]
                for p in sorted(entries_dir.glob("MAN-*.md"))
            }
            if entries_dir.is_dir()
            else {}
        )
        ledger_path = root / LEDGER_REL
        ledger_text = ledger_path.read_text(encoding="utf-8") if ledger_path.is_file() else ""
        problems.extend(ledger_problems(ledger_text, entry_headings))

        rules_dir = root / RULE_MODULES_REL
        rule_names = [RULE_CORE] + (
            sorted(p.relative_to(root).as_posix() for p in rules_dir.glob("*.md"))
            if rules_dir.is_dir()
            else []
        )
        rule_texts = {
            name: (root / name).read_text(encoding="utf-8")
            for name in rule_names
            if (root / name).is_file()
        }
        problems.extend(fingerprint_problems(plan_text, rule_texts))
        problems.extend(guide_only_problems("\n".join(lines)))

        texts = {
            name: (root / name).read_text(encoding="utf-8")
            for name in CURRENT_DOCS
            if (root / name).is_file()
        }
        texts.update(rule_texts)
        problems.extend(
            dead_path_problems(texts, lambda p: repository_path_exists(root, p))
        )

        absent = [
            s
            for s in step_numbers
            if not re.search(STEP_IN_PLAN.pattern % re.escape(s), plan_text)
        ]
        if absent:
            problems.append(
                f"step(s) in GUIDE.md that docs/PLAN.md never mentions: {', '.join(absent)}"
            )
        defined = {s for s in PLAN_DEFINITION.findall(plan_text) if s[0] not in closed}
        unlisted = sorted(defined - set(step_numbers))
        if unlisted:
            problems.append(
                f"sub-step(s) docs/PLAN.md defines that GUIDE.md does not list: {', '.join(unlisted)}"
            )

        active_prefixes = active_phase_prefixes(plan_text)
        metadata, metadata_problems = parse_workflow_rows(
            plan_text.splitlines(), active_prefixes
        )
        problems.extend(metadata_problems)
        active_open = {
            step
            for step, is_ticked in ticked.items()
            if not is_ticked and step.startswith(active_prefixes) and step not in headings
        }
        missing_metadata = sorted(active_open - set(metadata))
        if missing_metadata:
            problems.append(
                f"open active leaf/leaves missing PLAN workflow metadata: {', '.join(missing_metadata)}"
            )
        extra_metadata = sorted(set(metadata) - active_open)
        if extra_metadata:
            problems.append(
                f"PLAN workflow row(s) are not open active GUIDE leaves: {', '.join(extra_metadata)}"
            )

        guide_metadata: dict[str, tuple[str, str]] = {}
        for n, line in enumerate(lines, 1):
            item = CHILD.match(line)
            if item:
                if item.group(2) == "x":
                    continue
                leaf = item.group(3)
            else:
                item = PARENT.match(line)
                if not item or item.group(1) == "x" or item.group(2) in headings:
                    continue
                leaf = item.group(2)
            if MODEL_TAG.search(line):
                problems.append(
                    f"GUIDE.md:{n}: leaf {leaf} carries a vendor model tag; "
                    "use capability classes and AGENTS.md's mapping"
                )
            if not leaf.startswith(active_prefixes):
                continue
            match = GUIDE_WORKFLOW.search(line)
            if not match:
                problems.append(
                    f"GUIDE.md:{n}: open active leaf {leaf} lacks state/class suffix"
                )
                continue
            guide_metadata[leaf] = (match.group(2), match.group(3))

        drift = sorted(
            leaf
            for leaf in active_open
            if leaf in metadata and guide_metadata.get(leaf) != metadata[leaf]
        )
        if drift:
            problems.append(
                f"GUIDE/PLAN workflow metadata differs for: {', '.join(drift)}"
            )

    problems.extend(markdown_link_problems(root, tracked_markdown_files(root)))

    missing = sorted(REQUIRED_PHASES - phases)
    if missing:
        problems.append(
            f"missing phase heading(s): {', '.join(f'Phase {p}' for p in missing)}"
        )
    if steps == 0:
        problems.append("no step bullets matched in GUIDE.md")

    return problems, steps, phases, lines


def self_test() -> int:
    """Run negative self-tests for every major guard."""
    sample = [
        "| A.2.1 | WRONG_STATE | R3 | synthetic |",
        "| A.2.1 | RESEARCH | Z9 | duplicate and invalid |",
        "| A.2.0.1 | RESEARCH | I2 | three levels accepted |",
        "| A.2.0.1.1 | RESEARCH | I2 | four levels ignored |",
    ]
    rows, problems = parse_workflow_rows(sample, ("A.",))
    if "A.2.0.1" not in rows or "A.2.0.1.1" in rows:
        sys.stdout.write("FAIL: workflow self-test: three-level IDs parse, four-level do not\n")
        return 1
    for term in ("invalid workflow state", "duplicate workflow", "invalid capability"):
        if not any(term in p for p in problems):
            sys.stdout.write(f"FAIL: workflow self-test missed {term!r}\n")
            return 1

    head = "| Development head | `4a067ad` (`bench 6` = `355,879`) |"
    fp = fingerprint_problems(
        head + "\n| Fingerprint | `bench 6` = `123,456` |",
        {"docs/rules/engine.md": "currently `bench 6 1` (`999,999` nodes)"},
    )
    if len(fp) != 2:
        sys.stdout.write(f"FAIL: fingerprint self-test expected 2 problems, got {fp!r}\n")
        return 1

    board = f"# Title\n\n{guide_board.BEGIN}\nthe board\n{guide_board.END}\n"
    if guide_only_problems(board) or len(guide_only_problems(board + "\nextra\n")) != 1:
        sys.stdout.write("FAIL: board-only self-test failed\n")
        return 1

    dead = dead_path_problems(
        {"docs/PLAN.md": "see `src/main.zig`, `src/missing.zig`, `tools/foo.py` (planned)"},
        lambda p: p == "src/main.zig",
    )
    if len(dead) != 1 or "src/missing.zig" not in dead[0]:
        sys.stdout.write(f"FAIL: dead-path self-test got {dead!r}\n")
        return 1

    ledger = (
        "| ID | Leaf | Summary | Disposition |\n|---|---|---|---|\n"
        "| [MAN-S01](experiments/MAN-S01.md) | A.1 | ok | open |\n"
        "| [MAN-S02](experiments/MAN-S03.md) | A.1 | bad link | open |\n"
    )
    found = ledger_problems(
        ledger,
        {"MAN-S01": "# MAN-S01 — ok", "MAN-S03": "MAN-S03 bad heading"},
    )
    if len(found) < 3:
        sys.stdout.write(f"FAIL: ledger self-test got {found!r}\n")
        return 1

    sys.stdout.write("check_guide self-test: PASS\n")
    return guide_board.self_test()


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Check GUIDE.md, docs/PLAN.md, and doc links.")
    ap.add_argument("--root", type=pathlib.Path, default=ROOT)
    ap.add_argument(
        "--next",
        type=int,
        default=0,
        metavar="N",
        help="also print the next N actionable leaves in board order",
    )
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args(argv)
    sys.stdout.reconfigure(encoding="utf-8")

    if args.self_test:
        return self_test()

    problems, steps, phases, lines = check_guide(args.root.resolve())
    if problems:
        for p in problems:
            sys.stdout.write(f"  {p}\n")
        sys.stdout.write(f"check_guide: FAIL ({len(problems)} problem(s))\n")
        return 1
    sys.stdout.write(
        f"check_guide: PASS ({steps} steps, phases {', '.join(sorted(phases))})\n"
    )
    if args.next:
        queue = actionable(lines)
        sys.stdout.write(
            f"\n{len(queue)} actionable leaves open. Next {min(args.next, len(queue))}:\n"
        )
        for number, text in queue[: args.next]:
            sys.stdout.write(f"  {number:<9s} {text[:78]}\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
