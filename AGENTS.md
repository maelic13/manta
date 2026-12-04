# Manta coding-agent instructions

Single agent-agnostic entry point for all agents working in Manta. Do not create `CLAUDE.md` or `.claude/`.

## 1. Mission

Build the strongest correct chess engine practical in Zig:
- **Stage 1 (Classical, Phases A–F):** Beat Stockfish 16 (`Use NNUE=false`) at `3+0.03` and `10+0.1`, finish #1 among HCE-only engines (vs Rarog and Basilisk), and score >= 50% at 1T and sibling-free 4T against Critter 1.6a, Houdini 3, Rybka 4.1, and Fritz 16.
- **Stage 2 (NNUE, Phases G–I):** Open only after Stage 1 succeeds; train exclusively on Manta's own games; beat final classical release and enter CCRL Top 100 and Top 50.
- One-thread behavior is the first-class deterministic baseline; multi-thread correctness, time safety, strength, and scaling are separate gates.

## 2. Orientation & state

- Orient from `PLAN.md` (migrating to `docs/PLAN.md` in `A.1.2`) `### Active workflow register` and `### Current checkpoint` (via `python tools/diag/plan_leaf.py` once added in `A.1.3`).
- Never orient from `GUIDE.md` (generated human status board) or historical summaries.
- Read only active slices and bounded `rg` hits; never reread whole historical documents unnecessarily.

## 3. Rule modules (triggered)

Before editing or acting in any listed scope, read every triggered module in full. Before reporting work done, run `python tools/diag/check_rules.py --triggered` and list the modules read.

| Module | Trigger | Paths |
|---|---|---|
| [research.md](docs/rules/research.md) | Investigating a leaf, auditing donors, designing mechanisms or clusters, or proposing experiments. | `analysis/**`, `docs/DONOR_ARCHITECTURE_RESEARCH.md`, `docs/HCE_*.md`, `docs/SEARCH_*.md`, `config/**` |
| [engine.md](docs/rules/engine.md) | Editing Zig source, build files, tests, or upgrading the Zig toolchain. | `src/**`, `tests/**`, `build.zig`, `build.zig.zon`, `build_support/**`, `zlint.json` |
| [measurement.md](docs/rules/measurement.md) | Running, configuring, or auditing benchmarks, profiling, pooled NPS, SPSA, or match harnesses. | `tools/**`, `config/**` |
| [gating.md](docs/rules/gating.md) | Designing, registering, sizing, running, or judging SPRTs, SPSA fits, or release strength gates. | `EXPERIMENTS.md`, `docs/EXPERIMENTS.md`, `docs/experiments/**`, `tools/spsa*`, `tools/sprt*`, `tools/colosseum*` |
| [documents.md](docs/rules/documents.md) | Updating the roadmap, status board, process/design docs, history, changelog, README, or cutting a release. | `PLAN.md`, `GUIDE.md`, `CHANGELOG.md`, `README.md`, `AGENTS.md`, `docs/**` |
| [evidence.md](docs/rules/evidence.md) | Recording experiment registrations or verdicts, archiving closed phases, handling external/donor files, or managing PR/CI provenance. | `EXPERIMENTS.md`, `docs/EXPERIMENTS.md`, `docs/experiments/**`, `analysis/**`, `.gitignore`, `.github/**`, `tools/diag/**` |

## 4. Scope, workflow states & false-premise return

- Workflow states: `RESEARCH -> READY_FOR_IMPLEMENTATION -> IMPLEMENTED -> LOCAL_QUALIFIED -> GAME_GATE -> CLOSED`.
- `READY_FOR_IMPLEMENTATION` is a hard contract boundary: implementation never invents chess research or rescues a broken hypothesis by tweaking adjacent parameters. If a premise proves false, keep useful instrumentation, log the contradiction, and return the leaf to `RESEARCH`.
- Work only on the open, maintainer-approved leaf (a prepared step is not started; sub-ticket approval does not cover the next one; rejected, parked, or inconclusive candidates stay off).
- Before the first edit, state a short worklist: requested outcome, expected files/areas, and verification gate. Stop and wait for explicit approval before any scope change.
- Report non-blocking out-of-scope findings separately at the end without implementing them. On maintainer interruption with a correction, qualify it cheaply, report, and return control.

## 5. Capability classes & model mapping

`PLAN.md` (and future `docs/PLAN.md`) and `GUIDE.md` record only capability classes, never model names. This file owns the model mapping:

| Class | Required Capability | Typical Scope | Primary Gemini Recommendation | Claude Equivalent (Maintainer Ref) |
|---|---|---|---|---|
| `R3` | Frontier causal / architecture research | Programme investigations (`B.0`, `C.0`, `D.0`, `F.1`, `G.0`), cluster & NNUE design | **Gemini 4 Neon — XHigh** *(Carbon — XHigh as optional second opinion)* | `Claude: Fable — High` |
| `R2` | Bounded correctness-sensitive reasoning | Subsystem audits, contract definition, independent reviews, SPSA surface design | **Gemini 4 Neon — High** *(or Carbon — High)* | `Claude: Opus — High` |
| `I2` | Difficult implementation | Board/SEE rework, search clusters, whole HCE rebuild, SIMD/universal binary, NNUE runtime | **Gemini 4 Neon — High** | `Claude: Opus — High` |
| `I1` | Well-specified implementation | Tooling scripts, CI workflows, build profiles, exact-fingerprint refactors, ports from written handoffs | **Gemini 4 Neon — Medium** *(Flash — High for simple scripts)* | `Claude: Sonnet — Medium` |
| `M` | Mechanical / documentation / provenance | Ledger rows, phase-close sweeps, `HISTORY.md`, `CHANGELOG.md`, release cuts | **Gemini Flash — Medium** *(or Neon — Low)* | `Claude: Sonnet — Medium` |
| `V` | Verification / measurement | Qualification suites, pooled NPS reads, gate command preparation, calibration | **Gemini 4 Neon — Medium** *(or Flash — High)* | `Claude: Sonnet — High` |

## 6. Verification, tooling & maintainer-owned jobs

- **Verify mechanically, never by eyeballing, and never by assuming a tool did what its name says.** Check exit status directly (never masked through a pipe); test invariants and behavior rather than comment text; never relax a test or update an expected value to hide a failure.
- Expensive jobs (long matches, SPRTs, SPSA, datagen, heavy profiling) are prepared and live-wire-verified by agents and launched by the maintainer on the designated Ryzen 9 5950X host — never started by an agent.
- Write all new and migrated development, harness, SPSA, NPS, profiling, and diagnostic tools in portable Python rather than `.ps1` scripts; test on Windows x64 first and fix other platforms on demand.

## 7. Git, commits, squash PRs & Open PR workflow

- `master` is the sole trunk. Put each coherent unit on a short-lived branch from `master` (merge `master` in before PR if it moved), commit in small verified steps without asking, and separate engine commits from tooling or documentation commits.
- Never amend, push, delete a remote branch, open or merge a PR, or rewrite history unless explicitly asked.
- **Standing "Open PR" 4-step workflow** (when the maintainer asks to open or do a PR, execute all four steps without asking):
  1. **Clean-up:** check `git status`, merge `origin/master` if `master` moved, remove stray files, and run scoped local checks (`zig build lint`, doc checks, relevant tests).
  2. **Push:** `git push -u origin <branch>`.
  3. **Open PR:** `gh pr create --base master --head <branch>` using the squash contract below.
  4. **Watch & auto-fix CI:** watch PR checks until completion; on failure, inspect logs, fix cleanly on the branch, verify locally, commit, push, and re-watch until green (never merge unless asked).
- **Squash PR message contract** (zero AI attribution anywhere in commits, PRs, or files):
  - Title: short imperative summary of what changed (no Elo results, phase/leaf IDs, or ledger IDs).
  - Body: plain lines explaining what and why, wrapped at 72 columns.
  - Results: one line per test/gate (or `No game test: documentation and tooling only.`), then `Bench: <nodes>` matching `master`'s post-merge fingerprint, separated by empty lines.

## 8. Reporting

- Open nontrivial reports with a **one-line recommendation** (what to do next and why, in one sentence, before evidence and options).
- Put runnable maintainer commands in their own fenced block and restate them directly rather than referring back.
- Close concisely with: outcome, gates actually run, commit(s), any separate non-blocking findings, and the exact next open leaf (capability class, recommended model, and rule modules read).
