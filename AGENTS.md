# Manta coding-agent instructions

Single agent-agnostic entry point for all agents working in Manta. Do not create `CLAUDE.md`, `CLAUDE.local.md`, `GEMINI.md`, `AGENTS.override.md`, `.claude/`, `.agents/`, `.agent/rules/`, or nested rule files.

## 1. Mission

Build the strongest correct chess engine practical in Zig:
- **Stage 1 (Classical, Phases A–F):** Beat Stockfish 16 (`Use NNUE=false`) at `3+0.03` and `10+0.1`, finish #1 among HCE-only engines (vs Rarog and Basilisk), and score >= 50% at 1T and sibling-free 4T against Critter 1.6a, Houdini 3, Rybka 4.1, and Fritz 16.
- **Stage 2 (NNUE, Phases G–I):** Open only after Stage 1 succeeds; train exclusively on Manta's own games; beat final classical release and enter CCRL Top 100 and Top 50.
- One-thread behavior is the first-class deterministic baseline; multi-thread correctness, time safety, strength, and scaling are separate gates.

## 2. Orientation & state

- Orient from `docs/PLAN.md` `### Active workflow register` and `### Current checkpoint` via `python tools/diag/plan_leaf.py`.
- Never orient from `GUIDE.md` (generated human status board) or historical summaries.
- Read only active slices and bounded `rg` hits; never reread whole historical documents unnecessarily.

## 3. Rule modules (triggered)

Read every triggered module in full before acting in its scope; when unsure whether a module applies, read it. Skip a module only because no trigger fired, never to save time. If a rule conflicts with the task or another rule, stop and ask; do not choose silently. Before reporting work done, run `python tools/diag/check_rules.py --triggered` (checks `Paths` against `master` and the working tree), check each module's `Trigger` (activity) column by hand, read any missed module in full, and list the modules read.

| Module | Trigger | Paths |
|---|---|---|
| [research.md](docs/rules/research.md) | Investigating a leaf, auditing donors, designing mechanisms or clusters, or proposing experiments. | `src/**`, `analysis/**`, `docs/DONOR_ARCHITECTURE_RESEARCH.md`, `docs/HCE_*.md`, `docs/SEARCH_*.md`, `config/**` |
| [engine.md](docs/rules/engine.md) | Editing Zig source, build files, tests, or upgrading the Zig toolchain. | `src/**`, `tests/**`, `build.zig`, `build.zig.zon`, `build_support/**`, `zlint.json` |
| [measurement.md](docs/rules/measurement.md) | Running, configuring, or auditing benchmarks, profiling, pooled NPS, SPSA, or match harnesses. | `tools/**`, `config/**` |
| [gating.md](docs/rules/gating.md) | Designing, registering, sizing, running, or judging SPRTs, SPSA fits, or release strength gates. | `src/**`, `docs/EXPERIMENTS.md`, `docs/experiments/**`, `tools/spsa*`, `tools/spsa_configs/**`, `tools/sprt*`, `tools/colosseum*`, `tools/colosseum/**` |
| [documents.md](docs/rules/documents.md) | Updating the roadmap, status board, process/design docs, history, changelog, README, or cutting a release. | `GUIDE.md`, `CHANGELOG.md`, `README.md`, `AGENTS.md`, `docs/**` |
| [evidence.md](docs/rules/evidence.md) | Recording experiment registrations or verdicts, archiving closed phases, handling external/donor files, or managing PR/CI provenance. | `docs/EXPERIMENTS.md`, `docs/experiments/**`, `analysis/**`, `.gitignore`, `.github/**`, `tools/diag/**` |

## 4. Work classification, scope & workflow states

- **Classify the work first:** name its primary kind (`research/diagnosis`, `experiment design`, `implementation`, `deterministic qualification`, `performance qualification`, `playing-strength gate`, or `documentation/provenance`). A roadmap leaf is not automatically an instruction to write code.
- **Workflow states:** `RESEARCH -> READY_FOR_IMPLEMENTATION -> IMPLEMENTED -> LOCAL_QUALIFIED -> GAME_GATE -> CLOSED`. Documentation closes without games, research can close `NO_CHANGE`, neutral performance closes on deterministic and performance qualification, and a playing-strength change never bypasses `GAME_GATE`.
- `READY_FOR_IMPLEMENTATION` is a hard contract boundary: implementation never invents chess research or rescues a broken hypothesis by tweaking adjacent parameters. If a premise proves false, keep useful instrumentation, log the contradiction, and return the leaf to `RESEARCH`.
- Work only on the open, maintainer-approved leaf (a prepared step is not started; sub-ticket approval does not cover the next one; do not start the first step of a new phase without separate maintainer approval; rejected, parked, or inconclusive candidates stay off).
- Before the first edit, state a short worklist: requested outcome, expected files/areas, and verification gate. Approval covers only that list and its direct consequences: read-only inspection, direct implementation and focused tests, minimal compile/format/policy repairs caused by those edits, and owning-document updates. Everything else is a scope change requiring explicit approval.
- Do not create plans, artifacts, experiment registrations, or run configurations beyond what was approved. No games, pilots, tuning, datagen, or PGO runs unless the current plan requests them and the maintainer approves.
- If new evidence invalidates the approach or exposes another defect, stop before editing that scope; report the evidence, blocking status, smallest proposed change, expected files/gate, and whether approved work can finish without it.
- Report non-blocking out-of-scope findings separately at the end without implementing them. On maintainer interruption with a correction, qualify it cheaply, report, and return control.

## 5. Capability classes & model mapping

`docs/PLAN.md` and `GUIDE.md` record only capability classes, never model names. This file owns the model mapping:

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

- `master` is the sole trunk. Deliver work in bigger coherent chunks (e.g., a complete parent step or dependency-complete cluster per short-lived branch and PR rather than micro-PRs per sub-leaf). Merge `master` in before PR if it moved, commit in small verified steps without asking, and separate engine commits from tooling or documentation commits.
- Never amend, push, delete a remote branch, open or merge a PR, or rewrite history unless explicitly asked.
- **Standing "Open PR" 4-step workflow** (when the maintainer asks to open or do a PR, execute all four steps without asking):
  1. **Clean-up:** check `git status`, merge `origin/master` if `master` moved, run scoped local checks (`zig build lint`, doc checks, relevant tests), and remove stray files plus unneeded build artifacts (`zig-out/`, `.zig-cache/`, stray executables).
  2. **Push:** `git push -u origin <branch>`.
  3. **Open PR:** `gh pr create --base master --head <branch>` using the squash contract below.
  4. **Watch & auto-fix CI:** watch PR checks until completion; on failure, inspect logs, fix cleanly on the branch, verify locally, commit, push, and re-watch until green (never merge unless asked).
- **Squash PR message contract** (zero AI attribution anywhere in commits, PRs, or files):
  - Title: short imperative summary of what changed (no Elo results, phase/leaf IDs, or ledger IDs).
  - Body: plain lines explaining what and why, wrapped at 72 columns.
  - Results: one line per test/gate (or `No game test: documentation and tooling only.`), then `Bench: <nodes>` matching `master`'s post-merge fingerprint, separated by empty lines.

## 8. Reporting

- Open nontrivial reports with a **one-line recommendation** (what to do next and why, in one sentence, before evidence and options).
- **Report outcomes faithfully:** a failed gate, skipped check, or unverified claim is stated as such, never smoothed over. Put runnable maintainer commands in their own fenced block and restate them directly rather than referring back.
- Close concisely with: outcome, gates actually run, commit(s), any separate non-blocking findings, and the exact next open leaf (capability class, recommended model, and rule modules read).

## 9. Keeping these rules small

- A new rule goes into the module whose trigger covers the work; only invariants whose breach does damage on any task enter this file.
- **Budgets:** `18,000` bytes (CRLF) and `200` lines for `AGENTS.md`, `18,000` bytes (CRLF) per module, and `18,000` bytes (CRLF) for `docs/PLAN.md`'s `### Active workflow register`. Never import a module from this file (`@path` or Antigravity `@`-includes); reference modules by path only.
- When over budget, move or compress rules first; raising a budget is a maintainer decision recorded here with its reason. Run `python tools/diag/check_rules.py` after any rule edit.
