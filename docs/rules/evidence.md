# Rules: Evidence, `/local/` Boundary, Phase Sweeps, and Provenance

**Trigger:** Recording experiment registrations or verdicts, archiving closed phases, handling external/donor files, or managing PR/CI provenance.
**Paths:** `EXPERIMENTS.md`, `docs/EXPERIMENTS.md`, `docs/experiments/**`, `analysis/**`, `.gitignore`, `.github/**`, `tools/diag/**`

## 1. `/local/` boundary and foreign-code hygiene

- `/local/` (`A.1.3`) is the single untracked mirror root for raw match results, PGNs, logs, compiled binaries, downloaded tools/books/tablebases, donor trees/patches, and swept closed-phase archives.
- Keep **zero foreign code or foreign patches tracked in Git**. Donor bridges and patches live under `/local/` with SHA-256 verification in the scripts that apply them.
- Nothing tracked in Git and no CI job may depend on `/local/`.

## 2. Experiment registration, freeze, and disposition sync

- Register every match gate in `EXPERIMENTS.md` (`docs/EXPERIMENTS.md` + `docs/experiments/MAN-*.md`) **before** building or running games, with one verbatim reproducible command/recipe that spells out defaults (time control, Hash, Threads, affinity, book, zero adjudication, cap).
- **Freeze separation (`check_freeze.py`):** never introduce a prediction and a non-`open` disposition in the same commit, and never mix an experiment registration and its result in one `analysis/` commit. Append calibration/verdict afterwards without rewriting the original prediction.
- **Disposition sync (`check_dispositions.py`):** keep matching leading disposition words between the index (`EXPERIMENTS.md` / `docs/EXPERIMENTS.md`) and individual experiment files (`docs/experiments/MAN-*.md`).
- Raw outputs (`manifest`, logs, PGNs, checkpoints) remain untracked/ignored; only concise verified summaries and frozen predictions live in tracked evidence files.

## 3. Phase-close sweep (`phase_sweep.py`)

While a phase is open, keep all its experiment registrations, analyses, recipes, and study scripts tracked. When the phase's last leaf closes:
1. Mark `## Phase X — ... — CLOSED YYYY-MM-DD` in `PLAN.md` (`docs/PLAN.md`) above a 1–2 sentence summary, and move the closed phase body and cut checkpoint/holds verbatim to `local/docs/archive/PLAN-phase-<X>-<date>.md`.
2. Append the phase's closed steps and outcomes to `docs/HISTORY.md`.
3. Run `python tools/diag/phase_sweep.py --apply` to move unreferenced `docs/experiments/`, `analysis/`, and `tools/` study artifacts via `git rm --cached` into `/local/` at identical paths, convert kept-doc markdown links pointing at swept files into plain text, and prune unreferenced foreign citations (`check_citations.py --prune`).
4. Commit the sweep alone and record its parent commit SHA in `docs/HISTORY.md` so every swept file stays permanently readable via `git show <parent>:<path>` even without `/local/`.

## 4. Commit citation reachability and PR/CI provenance

- Every commit SHA cited in tracked docs must be reachable on `master`, `refs/remotes/origin/pr/*`, a release tag, or the active branch (or explicitly listed in `citation_foreign.tsv`).
- Local maintainer clones retain PR head commits across `git fetch --prune` via `+refs/pull/*/head:refs/remotes/origin/pr/*`.
- CI enforces rule budgets and trigger parity (`check_rules.py`), board sync (`guide_board.py --check`), document/freeze/citation/arch checkers, multi-mode Zig tests, and release verification behind `ci-ok` / `release-ok` gates.
