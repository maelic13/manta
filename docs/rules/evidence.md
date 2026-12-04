# Rules: Evidence, `/local/` Boundary, Phase Sweeps, and Provenance

**Trigger:** Recording experiment registrations or verdicts, archiving closed phases, handling external/donor files, or managing PR/CI provenance.
**Paths:** `docs/EXPERIMENTS.md`, `docs/experiments/**`, `analysis/**`, `.gitignore`, `.github/**`, `tools/diag/**`

## 1. `/local/` boundary and foreign-code hygiene

- `/local/` is the single untracked mirror root for raw match results, PGNs, logs, compiled binaries, downloaded tools/books/tablebases, donor trees/patches, and swept closed-phase archives.
- Keep **zero foreign donor/engine code or foreign patches tracked in Git**. Donor bridges and patches live under `/local/` with SHA-256 verification in the scripts that apply them. The sole tracked third-party runtime dependency is the pinned MIT-licensed Fathom Syzygy probe library under `third_party/fathom/` (`config/fathom-vendor.json`), whose revision moves only with re-recorded hashes, deterministic gates, and an ADR amendment.
- Nothing tracked in Git and no CI job may depend on `/local/`.

## 2. Experiment registration, freeze, and disposition sync

- Register every match gate in `docs/EXPERIMENTS.md` + `docs/experiments/MAN-*.md` **before** building or running games, with one verbatim reproducible command/recipe that spells out defaults (time control, Hash, Threads, affinity, book, zero adjudication, cap).
- **Freeze separation (`tools/diag/check_freeze.py`):** never introduce a prediction and a non-`open` disposition in the same commit, and never mix an experiment registration and its result in one `analysis/` commit. Append calibration/verdict afterwards without rewriting the original prediction.
- **Disposition sync (`tools/diag/check_dispositions.py`):** keep matching leading disposition words between `docs/EXPERIMENTS.md` and individual experiment files (`docs/experiments/MAN-*.md`).
- Raw outputs (`manifest`, logs, PGNs, checkpoints) remain untracked/ignored; only concise verified summaries and frozen predictions live in tracked evidence files.

## 3. Phase-close sweep (`tools/diag/phase_sweep.py`)

While a phase is open, keep all its experiment registrations, analyses, recipes, and study scripts tracked. When the phase's last leaf closes:
1. Mark `## Phase X — ... — CLOSED YYYY-MM-DD` in `docs/PLAN.md` above a 1–2 sentence summary, and move the closed phase body and cut checkpoint/holds verbatim to `local/docs/archive/PLAN-phase-<X>-<date>.md`.
2. Append the phase's closed steps and outcomes to `docs/HISTORY.md`.
3. Run `python tools/diag/phase_sweep.py --apply` to move unreferenced `docs/experiments/`, `analysis/`, and `tools/` study artifacts via `git rm --cached` into `/local/` at identical paths, convert kept-doc markdown links pointing at swept files into plain text, and prune unreferenced foreign citations (`python tools/diag/check_citations.py --prune`).
4. Commit the sweep alone and record its parent commit SHA in `docs/HISTORY.md` so every swept file stays permanently readable via `git show <parent>:<path>` even without `/local/`.

## 4. Commit citation reachability and PR/CI provenance

- Every commit SHA cited in tracked docs must be reachable on `master`, `refs/remotes/origin/pr/*`, a release tag, or the active branch (or explicitly listed in `tools/diag/citation_foreign.tsv`, verified by `tools/diag/check_citations.py`).
- Local maintainer clones retain PR head commits across `git fetch --prune` via `+refs/pull/*/head:refs/remotes/origin/pr/*`.
- **CI checks today:** CI enforces `zig build lint`, rule budgets and trigger parity (`check_rules.py`), board sync (`guide_board.py --check`), document/link/ledger checks (`check_guide.py`, `phase_sweep.py --links`), prediction-freeze separation (`check_freeze.py`), disposition sync (`check_dispositions.py`), citation reachability (`check_citations.py`), architecture boundaries (`check_arch.py`), `tools/diag` and `tools/ci` unit tests, and multi-mode Zig compilation/tests (`Debug`, `ReleaseSafe`, `ReleaseFast`).
- **Planned CI additions (`A.2.4`):** dedicated `documents` job, `bench-agreement`, `verify_isa`, unpack-verify, and `ci-ok` / `release-ok` gates.
