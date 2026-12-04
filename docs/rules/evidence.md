# Rules: Evidence, `/local/` Boundary, Phase Sweeps, and Provenance

**Trigger:** Recording experiment registrations or verdicts, archiving closed phases, handling external/donor files, or managing PR/CI provenance.
**Paths:** `EXPERIMENTS.md`, `docs/EXPERIMENTS.md`, `docs/experiments/**`, `analysis/**`, `.gitignore`, `.github/**`, `tools/diag/**`

## 1. `/local/` boundary and foreign-code hygiene

- `/local/` (once added in `A.1.3`) is the single untracked mirror root for raw match results, PGNs, logs, compiled binaries, downloaded tools/books/tablebases, donor trees/patches, and swept closed-phase archives.
- Keep **zero foreign donor/engine code or foreign patches tracked in Git**. Donor bridges and patches live under `/local/` (once added in `A.1.3`) with SHA-256 verification in the scripts that apply them. The sole tracked third-party runtime dependency is the pinned MIT-licensed Fathom Syzygy probe library under `third_party/fathom/` (`config/fathom-vendor.json`), whose revision moves only with re-recorded hashes, deterministic gates, and an ADR amendment.
- Nothing tracked in Git and no CI job may depend on `/local/`.

## 2. Experiment registration, freeze, and disposition sync

- Register every match gate in `EXPERIMENTS.md` (splitting into `docs/EXPERIMENTS.md` + `docs/experiments/MAN-*.md` in `A.1.2`) **before** building or running games, with one verbatim reproducible command/recipe that spells out defaults (time control, Hash, Threads, affinity, book, zero adjudication, cap).
- **Freeze separation (`check_freeze.py`, once added in `A.1.3`):** never introduce a prediction and a non-`open` disposition in the same commit, and never mix an experiment registration and its result in one `analysis/` commit. Append calibration/verdict afterwards without rewriting the original prediction.
- **Disposition sync (`check_dispositions.py`, once added in `A.1.3`):** keep matching leading disposition words between the index (`EXPERIMENTS.md` / `docs/EXPERIMENTS.md`) and individual experiment files (`docs/experiments/MAN-*.md`).
- Raw outputs (`manifest`, logs, PGNs, checkpoints) remain untracked/ignored; only concise verified summaries and frozen predictions live in tracked evidence files.

## 3. Phase-close sweep (`phase_sweep.py`, once added in `A.1.3`)

While a phase is open, keep all its experiment registrations, analyses, recipes, and study scripts tracked. When the phase's last leaf closes:
1. Mark `## Phase X — ... — CLOSED YYYY-MM-DD` in `PLAN.md` (`docs/PLAN.md` after `A.1.2`) above a 1–2 sentence summary, and move the closed phase body and cut checkpoint/holds verbatim to `local/docs/archive/PLAN-phase-<X>-<date>.md`.
2. Append the phase's closed steps and outcomes to `docs/HISTORY.md` (created in `A.1.2`).
3. Run `python tools/diag/phase_sweep.py --apply` to move unreferenced `docs/experiments/`, `analysis/`, and `tools/` study artifacts via `git rm --cached` into `/local/` at identical paths, convert kept-doc markdown links pointing at swept files into plain text, and prune unreferenced foreign citations (`check_citations.py --prune`, once added in `A.1.3`).
4. Commit the sweep alone and record its parent commit SHA in `docs/HISTORY.md` so every swept file stays permanently readable via `git show <parent>:<path>` even without `/local/`.

## 4. Commit citation reachability and PR/CI provenance

- Every commit SHA cited in tracked docs must be reachable on `master`, `refs/remotes/origin/pr/*`, a release tag, or the active branch (or explicitly listed in `citation_foreign.tsv`, once `check_citations.py` is added in `A.1.3`).
- Local maintainer clones retain PR head commits across `git fetch --prune` via `+refs/pull/*/head:refs/remotes/origin/pr/*` (configured in `A.1.3`).
- **CI checks today:** CI currently enforces `zig build lint` (`tools/policy_check.zig`), rule budgets and trigger parity (`check_rules.py`), board sync (`guide_board.py --check`), `tools/diag` and `tools/ci` unit tests, and multi-mode Zig compilation/tests (`Debug`, `ReleaseSafe`, `ReleaseFast`).
- **Planned CI additions (`A.1.3` / `A.2.4`):** `A.1.3` adds `check_freeze.py`, `check_dispositions.py`, `check_citations.py`, and `check_arch.py`; `A.2.4` adds the dedicated `documents` job, `bench-agreement`, `verify_isa`, unpack-verify, and `ci-ok` / `release-ok` gates.
