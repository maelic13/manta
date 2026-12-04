#!/usr/bin/env python3
"""Phase-close sweep: move unreferenced study/experiment artifacts to local/.

While a phase is open, its experiment registrations, analyses, and study
scripts stay tracked in Git. When a phase closes, `docs/PLAN.md` replaces the
phase body with a 1-2 sentence summary, and this tool untracks unreferenced
files under `docs/`, `analysis/`, and `tools/` via `git rm --cached`, moves
their bytes to `local/` at the identical relative path, converts markdown links
in kept documents pointing at swept files into plain text, and prunes
`tools/diag/disposition_exempt.txt`.

Usage:
  python tools/diag/phase_sweep.py               # dry-run counts by group
  python tools/diag/phase_sweep.py --list GROUP  # list kept/going in GROUP
  python tools/diag/phase_sweep.py --links       # fail if tracked docs link to untracked files
  python tools/diag/phase_sweep.py --apply       # untrack and move unreferenced files to local/
  python tools/diag/phase_sweep.py --move PATH.. # explicitly untrack and move named paths to local/
"""
from __future__ import annotations

import os
import re
import subprocess
import sys
from collections import defaultdict
from pathlib import Path, PurePosixPath
from typing import Callable

ROOT = Path(__file__).resolve().parents[2]
LOCAL = "local"

SWEEPABLE = ("docs/", "analysis/", "tools/")
ROOT_PREFIXES = ("docs/rules/", "tools/ci/", "tools/zlint/")
ROOT_FILES = {
    "docs/PLAN.md",
    "docs/PROCESS.md",
    "docs/DESIGN.md",
    "docs/EXPERIMENTS.md",
    "docs/HISTORY.md",
    "docs/DEVELOPMENT.md",
    "docs/RELEASING.md",
    "docs/UCI.md",
    "docs/PROCESS_MIGRATION.md",
    "docs/DONOR_ARCHITECTURE_RESEARCH.md",
    "docs/adr/README.md",
    "docs/experiments/README.md",
    "analysis/README.md",
}
NAMES_NOTHING = {
    "docs/HISTORY.md",
    "GUIDE.md",
    "analysis/README.md",
    ".gitattributes",
    ".gitignore",
}
RETRY_MAP = "## 5. Rejected or parked hypotheses and open retry map"
NO_EXPAND = {
    "tools/diag",
    "docs/experiments",
    "analysis/arm_patches",
    "docs/archive",
    "analysis/archive",
    "docs/rules",
    "docs/adr",
    "analysis",
    "tools",
    "docs",
}
BINARY = {".png", ".jpg", ".ico", ".svg", ".bin", ".pdf", ".webp", ".exe", ".dll"}
CODE = {".py", ".ps1", ".sh", ".zig", ".yml", ".toml"}

LEDGER_ID = re.compile(r"\bMAN-[A-Z]+\d+[a-z]?\b")
PATHLIKE = re.compile(r"(?<![A-Za-z0-9_])((?:\.\./)*(?:[A-Za-z0-9_.-]+/)+[A-Za-z0-9_.-]+)")
MD_LINK = re.compile(r"\[([^\]\n]*)\]\(([^)#\s]+)(#[^)\s]*)?\)")
FENCE_RE = re.compile(r"(?ms)^(`{3,}|~{3,}).*?^\1[^\n]*$")
INLINE_CODE_RE = re.compile(r"`[^`\n]*`")
PY_IMPORT = re.compile(r"^\s*(?:from|import)\s+([A-Za-z_][A-Za-z0-9_]*)", re.M)
SCRIPT_NAME = re.compile(r"[A-Za-z0-9_.-]+\.(?:py|ps1|sh|zig)\b")
FILE_NAME = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.-]*\.[A-Za-z0-9]+")
SIDECARS = (".manifest.txt", ".sha256")


def is_root(path: str) -> bool:
    return (
        (not path.startswith(SWEEPABLE))
        or path in ROOT_FILES
        or path.startswith(ROOT_PREFIXES)
    )


def resolve(base_dir: str, ref: str) -> str:
    """Resolve `ref` relative to `base_dir` as a repo-relative POSIX path."""
    parts: list[str] = []
    for part in (PurePosixPath(base_dir) / ref).parts:
        if part == "..":
            if parts:
                parts.pop()
        elif part != ".":
            parts.append(part)
    return "/".join(parts)


def retry_map(text: str) -> str:
    start = text.find(RETRY_MAP)
    if start < 0:
        return ""
    end = text.find("\n## ", start + len(RETRY_MAP))
    return text[start:] if end < 0 else text[start:end]


def naming_text(path: str, text: str) -> str:
    """Return the portion of a root file whose references keep target files."""
    if path in NAMES_NOTHING:
        return ""
    if path == "docs/EXPERIMENTS.md":
        return retry_map(text)
    return text


def keep_set(
    tracked: set[str], read: Callable[[str], str]
) -> tuple[set[str], dict[str, str]]:
    """Compute kept files and, for each non-root file, the file that keeps it."""
    by_name: dict[str, set[str]] = defaultdict(set)
    data_by_name: dict[str, set[str]] = defaultdict(set)
    names_in_tree: dict[str, int] = defaultdict(int)
    for path in tracked:
        names_in_tree[PurePosixPath(path).name] += 1
    for path in tracked:
        if path.startswith(("docs/", "analysis/")):
            data_by_name[PurePosixPath(path).name].add(path)
        if not path.startswith("tools/"):
            continue
        if PurePosixPath(path).suffix in {".py", ".ps1", ".sh", ".zig"}:
            by_name[PurePosixPath(path).name].add(path)
            by_name[PurePosixPath(path).stem].add(path)
        else:
            data_by_name[PurePosixPath(path).name].add(path)
    records = {
        PurePosixPath(p).stem: p
        for p in tracked
        if p.startswith("docs/experiments/MAN-")
    }

    def named_path(base_dir: str, ref: str) -> set[str]:
        ref = ref.strip("`'\"<>.,;:)").rstrip("/")
        found: set[str] = set()
        for candidate in {ref, resolve(base_dir, ref)}:
            if candidate in tracked:
                found.add(candidate)
            elif candidate not in NO_EXPAND and "/" in candidate and len(candidate) > 6:
                prefix = candidate + "/"
                found.update(p for p in tracked if p.startswith(prefix))
        return found

    def names(path: str, text: str) -> set[str]:
        base_dir = str(PurePosixPath(path).parent)
        found = {records[i] for i in LEDGER_ID.findall(text) if i in records}
        for match in PATHLIKE.finditer(text):
            found |= named_path(base_dir, match.group(1))
        for match in MD_LINK.finditer(text):
            found |= named_path(base_dir, match.group(2))
        if PurePosixPath(path).suffix in CODE:
            for module in PY_IMPORT.findall(text):
                found |= {p for p in by_name.get(module, ()) if p.endswith(".py")}
            for name in SCRIPT_NAME.findall(text):
                found |= by_name.get(name, set())
            for name in set(FILE_NAME.findall(text)):
                if len(data_by_name.get(name, ())) == 1 and names_in_tree[name] == 1:
                    found |= data_by_name[name]
        found.discard(path)
        return found

    kept: set[str] = set()
    why: dict[str, str] = {}
    todo = sorted(p for p in tracked if is_root(p))
    roots = set(todo)
    while todo:
        path = todo.pop()
        if path in kept:
            continue
        kept.add(path)
        suffix = PurePosixPath(path).suffix
        if path.startswith("tools/") and not PurePosixPath(path).name.startswith("test_"):
            for ext in (".py", ".ps1"):
                test = "tools/diag/test_" + PurePosixPath(path).stem + ext
                if test in tracked and test not in kept:
                    why.setdefault(test, path)
                    todo.append(test)
        for sidecar in SIDECARS:
            if path + sidecar in tracked and path + sidecar not in kept:
                why.setdefault(path + sidecar, path)
                todo.append(path + sidecar)
        if suffix in BINARY:
            continue
        if path not in roots and suffix not in CODE:
            continue
        for named in names(path, naming_text(path, read(path))):
            if named not in kept:
                why.setdefault(named, path)
                todo.append(named)

    stems = {PurePosixPath(p).stem for p in tracked if p.startswith("tools/")}
    for path in tracked:
        if (
            path.startswith("tools/diag/test_")
            and PurePosixPath(path).stem[5:] not in stems
        ):
            if path not in kept:
                kept.add(path)
                why[path] = "a test without a subject by name"
    return kept, why


def unlink(text: str, base_dir: str, gone: set[str]) -> tuple[str, int]:
    """Replace markdown links pointing at files in `gone` with plain link text."""
    count = 0

    def plain(match: re.Match[str]) -> str:
        nonlocal count
        target = match.group(2)
        if "://" in target or target.startswith("mailto:"):
            return match.group(0)
        if resolve(base_dir, target) in gone or target in gone:
            count += 1
            return match.group(1)
        return match.group(0)

    return MD_LINK.sub(plain, text), count


def dangling_links(tracked: set[str], read: Callable[[str], str]) -> list[str]:
    """Find markdown links in tracked docs whose targets are not tracked in Git."""
    found: list[str] = []
    folders = {str(PurePosixPath(p).parent) for p in tracked}
    for path in sorted(p for p in tracked if p.endswith(".md")):
        base_dir = str(PurePosixPath(path).parent)
        stripped = INLINE_CODE_RE.sub(" ", FENCE_RE.sub(" ", read(path)))
        for match in MD_LINK.finditer(stripped):
            target = match.group(2)
            if "://" in target or target.startswith(("mailto:", "<")):
                continue
            target_path = resolve(base_dir, target).rstrip("/")
            if target_path not in tracked and target_path not in folders and target_path != "":
                found.append(f"{path}: link to {target}, not tracked")
    return found


def group(path: str) -> str:
    parts = path.split("/")
    if parts[0] in ("docs", "analysis", "tools") and len(parts) > 2:
        return parts[0] + "/" + parts[1]
    return parts[0] if len(parts) > 1 else "(top level)"


def _git(root: Path, *args: str) -> str:
    return subprocess.run(
        ["git", *args], cwd=root, capture_output=True, text=True, check=True
    ).stdout


def _read_tracked(root: Path, path: str) -> str:
    try:
        return (root / path).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def _rewrite(root: Path, path: str, change: Callable[[str], str]) -> bool:
    raw = (root / path).read_bytes()
    text = raw.decode("utf-8")
    new = change(text)
    if new == text:
        return False
    (root / path).write_bytes(new.encode("utf-8"))
    return True


def apply_sweep(root: Path, going: list[str], kept: set[str]) -> int:
    ignored = subprocess.run(
        ["git", "check-ignore", "-q", f"{LOCAL}/probe"], cwd=root, check=False
    )
    if ignored.returncode != 0:
        print(f"FAIL: {LOCAL}/ is not ignored by Git; nothing was changed")
        return 1
    clashes: list[str] = []
    for path in going:
        target = root / LOCAL / path
        if target.exists() and target.read_bytes() != (root / path).read_bytes():
            clashes.append(path)
    if clashes:
        print(
            f"FAIL: {len(clashes)} files already under {LOCAL}/ with other bytes; "
            "nothing was changed"
        )
        for path in clashes[:20]:
            print("  " + path)
        return 1
    gone = set(going)
    for start in range(0, len(going), 100):
        _git(root, "rm", "--cached", "-q", "--", *going[start : start + 100])
    for path in going:
        target = root / LOCAL / path
        target.parent.mkdir(parents=True, exist_ok=True)
        os.replace(root / path, target)
        folder = (root / path).parent
        while folder != root and not any(folder.iterdir()):
            folder.rmdir()
            folder = folder.parent
    links = 0
    files = 0
    for path in sorted(p for p in kept if p.endswith(".md")):
        base_dir = str(PurePosixPath(path).parent)
        counted = [0]

        def change(text: str) -> str:
            new, counted[0] = unlink(text, base_dir, gone)
            return new

        if _rewrite(root, path, change):
            links += counted[0]
            files += 1
    gone_ids = {
        PurePosixPath(p).stem for p in going if p.startswith("docs/experiments/MAN-")
    }
    exempt = "tools/diag/disposition_exempt.txt"
    if (root / exempt).exists() and gone_ids:
        _rewrite(
            root,
            exempt,
            lambda text: "".join(
                line for line in text.splitlines(keepends=True) if line.strip() not in gone_ids
            ),
        )
    print(
        f"untracked and moved to {LOCAL}/: {len(going)} files; "
        f"{links} links made plain text in {files} documents"
    )
    return 0


def main(argv: list[str] | None = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)
    sys.stdout.reconfigure(encoding="utf-8")
    root = ROOT
    if "--root" in args:
        idx = args.index("--root")
        root = Path(args[idx + 1]).resolve()
        del args[idx : idx + 2]

    tracked = {p for p in _git(root, "ls-files").split("\n") if p}
    if "--links" in args:
        found = dangling_links(tracked, lambda p: _read_tracked(root, p))
        for line in found:
            print(line)
        print(f"phase_sweep --links: {len(found)} link(s) to untracked files")
        return 1 if found else 0
    if "--move" in args:
        named = args[args.index("--move") + 1 :]
        moving = sorted(
            p
            for p in tracked
            if any(p == n or p.startswith(n.rstrip("/") + "/") for n in named)
        )
        missing = [
            n
            for n in named
            if not any(p == n or p.startswith(n.rstrip("/") + "/") for p in moving)
        ]
        if missing or not moving:
            print(
                f"FAIL: not tracked: {', '.join(missing) or 'nothing named'}; nothing was changed"
            )
            return 1
        return apply_sweep(root, moving, tracked - set(moving))

    kept, why = keep_set(tracked, lambda p: _read_tracked(root, p))
    going = sorted(tracked - kept)
    sizes = {p: (root / p).stat().st_size for p in tracked if (root / p).exists()}
    stats: dict[str, list[int]] = defaultdict(lambda: [0, 0, 0, 0])
    for path in tracked:
        row = stats[group(path)]
        offset = 0 if path in kept else 2
        row[offset] += 1
        row[offset + 1] += sizes.get(path, 0)
    print(
        f"kept {len(kept)} files, {sum(sizes.get(p, 0) for p in kept) / 1e6:.2f} MB; "
        f"goes {len(going)} files, {sum(sizes.get(p, 0) for p in going) / 1e6:.2f} MB"
    )
    for name in sorted(stats, key=lambda g: -(stats[g][1] + stats[g][3])):
        k, ks, g, gs = stats[name]
        print(f"  {name:28s} kept {k:4d} {ks / 1e3:8.0f} KB   goes {g:4d} {gs / 1e3:8.0f} KB")
    if "--list" in args:
        wanted = args[args.index("--list") + 1]
        for path in sorted(tracked):
            if group(path) == wanted:
                if path in kept:
                    print(f"KEEP {path}  <- {why.get(path, 'root')}")
                else:
                    print(f"GO   {path}")
        return 0
    if "--apply" in args:
        return apply_sweep(root, going, kept)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
