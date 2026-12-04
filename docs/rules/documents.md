# Rules: Document Ownership, Releases, and User-Facing Notes

**Trigger:** Updating the roadmap, status board, process/design docs, history, changelog, README, or cutting a release.
**Paths:** `PLAN.md`, `GUIDE.md`, `REQUIREMENTS.md`, `ARCHITECTURE.md`, `CHANGELOG.md`, `README.md`, `AGENTS.md`, `docs/**`

## 1. Single-source document ownership

Keep every fact in one owning document so updates cannot drift:
- `AGENTS.md` + `docs/rules/*.md`: agent contract, rule trigger table, and the sole capability-class-to-model mapping table. Never create `CLAUDE.md` or `.claude/`.
- `PLAN.md` (`docs/PLAN.md` once migrated in `A.1.2`): strictly forward-facing roadmap, operating rules, `### Active workflow register` (sole agent orientation source), `### Current checkpoint` (sole authoritative declaration of `Development head` fingerprint and `Released baseline`), `### Holds and obligations`, open phases, 1–2 sentence closed-phase summaries, protocols, release rules, and reusable prompts. Records **only capability classes** (`R3`, `R2`, `I2`, `I1`, `M`, `V`), never vendor model names.
- `GUIDE.md`: maintainer's human status board **and nothing else**. Regenerated solely between markers by `python tools/diag/guide_board.py`; never edit it by hand and never orient from it.
- `REQUIREMENTS.md` and `ARCHITECTURE.md`: `REQUIREMENTS.md` owns normative behavior and verification IDs, and `ARCHITECTURE.md` + `docs/adr/` own dependency and ownership decisions, until `A.1.2` folds them into `docs/DESIGN.md`; update them whenever their contract changes.
- `docs/PROCESS.md` (`A.1.2`): research/registration templates, donor boundary, harness/SPSA/Texel/Zig-upgrade/release procedures, and runnable commands.
- `docs/DESIGN.md` (`A.1.2`): engine invariants contract, "The Four Questions", score/mate/TB bands, TT/concurrency model, bench fingerprint contract, and performance assumptions.
- `docs/HISTORY.md` (`A.1.2`): completed phases/steps with close dates and verdicts, `1.x`–`6.5.x` -> `A`–`I` map, and phase-close sweep parent commit SHAs. Never a source of next steps.
- `EXPERIMENTS.md` (`docs/EXPERIMENTS.md` + `docs/experiments/MAN-*.md` in `A.1.2`): experiment index, retry map, frozen predictions, calibrations, and concise evidence verdicts.

## 2. User-facing documentation (`CHANGELOG.md`, `README.md`)

- Keep `CHANGELOG.md` and `README.md` strictly user-facing: short, plain language, and free of internal leaf/ledger IDs, game counts, error bars, node counts, or parameter counts.
- At release opening, `CHANGELOG.md` includes at most one rounded Elo line; `[Unreleased]` grows as user-visible changes land.
- Keep public documentation concise and preserve unrelated existing comments and user work.

## 3. Completion reconciliation

- When finishing a step or ticket, update `PLAN.md` (`docs/PLAN.md`), regenerate `GUIDE.md` via `python tools/diag/guide_board.py`, and update `EXPERIMENTS.md`, `docs/DESIGN.md`, or ADRs when their contract or evidence changes.
- Record which verification gates actually ran. Report outcomes faithfully: any failed gate, skipped check, or unverified claim is stated as such, never smoothed over.
- Documentation-only edits require formatting and document/policy checks (`zig build lint`, `check_rules.py`, `guide_board.py --check`, and any applicable doc checkers).

## 4. Versioning and release rules

- Trunk `master` stays on `X.Y.Z-dev` between releases (bumped in the first commit after a release) and `X.Y.Z` on release PRs.
- Classical milestone releases advance minor versions (`1.3.0`–`1.6.0`); **`2.0.0`** is reserved for the first Phase G NNUE release.
- Binary UCI `id name`: `Manta X.Y.Z` on release; `Manta dev-<yyyymmdd>-<8hex>` (`-m-` if dirty) on dev builds — never include CPU tier or build kinds in `id name` (put tier/kinds on the startup info line).
- Releases are cut only by pushing a `vX.Y.Z` tag on `master` (or descending from `vX.Y.0` for patch releases), validated by `.github/workflows/release.yml` across the 5 supported platforms (`windows`/`linux` x `x64`/`arm64` + `macos-arm64`).
