# Manta Process Migration & Improvement Specification

This document compares Manta's current `v1.2.2` development process (`986b658`, Zig `0.17.1`) against **Rarog** (2026-12-03, post-D.18, `f7ee461`) and **Basilisk** (2026-12-03, `1.11.0` + Phase C), and specifies every change required to match and improve upon their workflow. Execution is staged into clean PR-sized deliverables across Phase A in [PLAN.md](../PLAN.md).

---

## 1. Gap Matrix: Manta v1.2.2 vs. Rarog, Basilisk, and Manta Target

| Dimension | Manta `v1.2.2` (`986b658`) | Rarog (2026-12-03) | Basilisk (2026-12-03) | Manta Target (Phase A) |
|---|---|---|---|---|
| **Agent Rules** | Single monolithic `AGENTS.md` | 14.8 KB core `AGENTS.md` + 6 triggered `docs/rules/*.md` modules; 18 KB cap via `check_rules.py` | 197-line / 18 KB core `AGENTS.md` + 4 `agents/*.md` modules; `check_rules.py` | Single agent-agnostic core `AGENTS.md` (≤18 KB, ≤200 lines) + 6 `docs/rules/*.md` modules (≤18 KB); **no `CLAUDE.md` / `.claude/`**; Gemini + Claude table |
| **Document Layout & Lifecycle** | Root `PLAN.md` (3,207 lines), `GUIDE.md` (hand-kept), `EXPERIMENTS.md`, `REQUIREMENTS.md` (117 frozen rows), `ARCHITECTURE.md`, 70+ ADRs | `docs/PLAN.md` (forward-only, pruned on close), board-only generated `GUIDE.md`, `docs/PROCESS.md`, `docs/HISTORY.md`, split `docs/EXPERIMENTS.md` + `docs/experiments/`, `analysis/` | Same + dedicated `docs/DESIGN.md` ("Four Questions" + invariants) & `tools/texel/HANDBOOK.md`; tracked `docs/archive/` | `docs/PLAN.md` (forward-only), board-only generated `GUIDE.md`, `docs/PROCESS.md`, `docs/DESIGN.md`, `docs/HISTORY.md`, split `docs/EXPERIMENTS.md` + `docs/experiments/MAN-*.md`, `analysis/` |
| **Git vs `local/`** | Raw results/books ignored in `tools/results/`, `artifacts/`, etc.; old ADRs & plans stay in Git | Single untracked `/local/` root mirroring repo tree; `phase_sweep.py` untracks closed phase files into `local/` at phase close; zero foreign code/patches in Git | Raw outputs in `tools/results/` & `hybrid/`; tracked repo grew to 940 files / 21.2 MiB | Single untracked `/local/` root; `phase_sweep.py` at every phase close with parent SHA recorded in `docs/HISTORY.md`; zero foreign code/patches in Git |
| **Workflow & Doc Enforcement** | `tools/policy_check.zig` (hardcodes 73 paths, 117 requirement rows, numeric headings, 37-file reference allowlist) | `check_guide.py`, `check_rules.py`, `check_citations.py`, `check_dispositions.py`, `check_freeze.py`, `phase_sweep.py --links` | Unified `check_roadmap.py` (includes title-max, ordering, changelog fingerprint) + `check_rules.py` | Combined Python doc/roadmap/freeze/citation/disposition/rule checkers + `check_arch.py` in CI `documents` job; retire rigid `policy_check.zig` |
| **Development Cycle** | Step-by-step with ad-hoc research | `RESEARCH -> READY_FOR_IMPLEMENTATION -> IMPLEMENTED -> LOCAL_QUALIFIED -> GAME_GATE -> CLOSED`; clusters; pre-registered predictions (`check_freeze.py`); independent `R2` reviews | Same + explicit false-premise return loop in `AGENTS.md` | Same full lifecycle, hard `READY_FOR_IMPLEMENTATION` boundary, false-premise return loop, independent `R2` reviews, cluster gating |
| **Testing & Benchmarks** | `bench 6` (`355,879`), Debug/ReleaseSafe/ReleaseFast tests, UCI transcripts, differential perft, opt-in Syzygy | `bench 13` (40 FENs + EBF), multi-profile tests, 0-alloc guard (1T & 4T), search-path perft, 41-fixture SEE, committed Syzygy fixture, long-tier KBN-K + WAC | Same + inline-attributing profiler (`-gline-tables-only`), search replay, 3-budget endgame truth | `bench 13` + EBF fingerprint, 0-alloc guard (1T & 4T), search-path perft, 41-fixture SEE, committed Syzygy fixture, KBN-K + WAC release gates |
| **Harnesses, SPRT & SPSA** | `sprt.ps1` (fastchess), `spsa.ps1` (weather-factory), zero adjudication (`natural-v1`) | Primary **Colosseum CLI** (pinned SHA-256, `tools/colosseum.ps1`), fastchess/WF backup, shared `harness_common.ps1`, Rule 7c single-run SPSA + gradient-z stop (`spsa_read.py`), curvature sweeps | Same (originated Rule 7c SPSA & `spsa_read.py`) | Primary **Colosseum CLI** + fastchess/WF backup, shared guards, Rule 7c SPSA, curvature sweep with noise floor, cross-engine measurement pools (SF16/Rarog/Basilisk) |
| **Build & CPU Tiers** | `zig build`, `-Dnative` or `-Dportable` (`x86_64_v2`), no LTO/PGO, 18+ stale `-D` flags | `cargo xtask build` (best portable PGO tier), `base`/`sse42`/`avx2`/`pext`/`native`, 64 B function alignment | CMake presets (`base`/`sse41-popcnt`/`avx2`/`pext`), Clang PGO+LTO, 64 B alignment; proved `-march=native` (`-mtune=znver3`) loses 1% | Clean `zig build` (`-Dtier=base\|sse42\|avx2\|pext\|avx512\|native`), LLVM LTO, evaluated LLVM PGO pipeline, 64 B alignment, zero stale `-D` flags |
| **Universal Binary** | None | 4-tier PGO + post-PGO symbol rename + baseline `universal/dispatch.rs` + `verify-isa` + Intel SDE CI | 4-tier PGO assembly symbol rename + baseline dispatcher + `verify_isa.py` + Intel SDE CI | 4-tier (`base`/`sse42`/`avx2`/`pext`) + baseline `universal/dispatch.zig` (with slow-PEXT AMD guard & `MANTA_ISA`) + `verify_isa.py` + Intel SDE CI |
| **CI, PRs & Releases** | PR-only CI, 6-target matrix, tag-driven `release.yml`, `manta-vX.Y.Z-<os>-<arch>` | PR squash commits (Stockfish shape), `ci-ok`/`release-ok`, `documents` job, `bench-agreement`, unpack-then-verify, `rarog-X.Y.Z-<os>-<arch>` | Same + LLVM pin & ARM64 ISA contract | Squash-only PRs, Stockfish/Linux commit message shape, `ci-ok`/`release-ok`, `documents`, `bench-agreement`, SDE `select`, `manta-X.Y.Z-<os>-<arch>` |
| **Toolchain Upgrades** | Ad-hoc (`zig_version.zig` pin `0.17.1`) | Formal 6-step Rust upgrade protocol: release-note survey, `code_compare.py` instruction diff before timing | LLVM major pin + pooled NPS check | Mandatory latest stable Zig rule + 6-step upgrade workflow (`code_compare.py` instruction diff + pooled NPS check) |
| **Donor Policy** | Strict no-parity, no copied constants | GPL-3.0 donors (`sf_19` search, `sf_11` HCE, Triumviratus methods); AGPL/unlicensed ideas-only; zero foreign code in Git | Same GPL-3.0 chain (never used AGPL) | Primary Stockfish (`sf_19` + `sf_11`), secondary Pawnocchio (GPL-3.0 Zig idioms), AGPL ideas-only, zero foreign code in Git |

---

## 2. Agent Operating Rules & Model Tier Recommendations

### 2.1 Core + Triggered Module Architecture (`A.1.1`)
Rarog discovered on 2026-11-25 that monolithic rule files exceeding ~24 KB are silently truncated by agent harnesses, dropping late critical sections (gating, documentation, sequencing, and reporting). Manta will split [AGENTS.md](../AGENTS.md) into:

- **Core `AGENTS.md` (strict cap: <= 18,000 bytes and <= 200 lines):** Always loaded. Holds only universal invariants: mission, rule-module trigger table, work classification & workflow states, verification discipline ("verify mechanically, never by eyeballing"), commit/squash/no-AI-attribution rules, token-efficient orientation (`tools/diag/plan_leaf.py`), one-line opening recommendation rule, and the capability-class model mapping.
- **Six modular rule files under `docs/rules/` (strict cap: <= 18,000 bytes each):**
  1. `docs/rules/research.md` — Readiness (`READY_FOR_IMPLEMENTATION`), research packets, activity/interaction audits, GPL-3.0 vs AGPL donor boundary, frozen predictions.
  2. `docs/rules/engine.md` — Research-vs-implementation boundary, per-node zero-allocation/no-copy/no-lock/no-I/O contracts, Zig 0.17.1+ idiom/deprecation ban, multi-mode verification, latest-Zig upgrade triggers, concise invariant comments.
  3. `docs/rules/measurement.md` — Purpose-first reads, Colosseum primary vs fastchess/WF backup, idle-host guard, committed-tree binary identity, counter-unit discipline, live-wire checks.
  4. `docs/rules/gating.md` — Dependency-complete cluster gating, brackets (`[0,3]` default, `[0,10]`/`[3,10]` wide, `[-1.75, 0.25]` removal, 3-case repair ladder), measured exposure, GSPRT discipline, conditional SPSA.
  5. `docs/rules/documents.md` — `GUIDE.md` board-only ownership, `docs/PLAN.md` forward-only rule, `docs/DESIGN.md` invariants, `docs/HISTORY.md`, user-facing `CHANGELOG.md` / `README.md` rules.
  6. `docs/rules/evidence.md` — `/local/` mirror layout, `phase_sweep.py`, zero foreign code/patches in Git, recipe preservation, `check_citations.py`, and permanent PR refspec.
- **Single agent-agnostic contract:** Unlike Rarog and Basilisk, Manta will create **no `CLAUDE.md` and no `.claude/` directory**. `AGENTS.md` is the sole entry point for all agents.
- **Mechanical enforcement (`tools/diag/check_rules.py`):** Checks byte/line budgets (using worst-case CRLF byte count), word-for-word parity between `AGENTS.md`'s trigger table and each module's header, valid `Paths:` globs/prefixes, and provides `--triggered` so agents verify every triggered module was read in full before reporting work as done.

### 2.2 Capability Classes & Model Mapping (Gemini + Claude Reference)
`docs/PLAN.md` and `GUIDE.md` record **only stable capability classes** (`R3`, `R2`, `I2`, `I1`, `M`, `V`), never vendor model names or version numbers. The model recommendation mapping lives solely in `AGENTS.md`. Because independent benchmarks often show **Gemini 4 Neon** outperforming **Carbon**, Manta adopts Neon as the primary reasoning/coding tier while retaining Carbon as an optional second-opinion reasoning angle and listing equivalent Claude tiers for maintainer comparison:

| Class | Required Capability | Typical Scope | Primary Gemini Recommendation | Claude Equivalent (Maintainer Ref) |
|---|---|---|---|---|
| `R3` | Frontier causal / architecture research | Programme investigations (`B.0`, `C.0`, `E.1`, `F.0`), cluster & NNUE design | **Gemini 4 Neon — XHigh** *(Carbon — XHigh as optional second opinion)* | `Claude: Fable — High` |
| `R2` | Bounded correctness-sensitive reasoning | Subsystem audits, contract definition, independent reviews, SPSA surface design | **Gemini 4 Neon — High** *(or Carbon — High)* | `Claude: Opus — High` |
| `I2` | Difficult implementation | Board/SEE rework, search clusters, whole HCE rebuild, SIMD/universal binary, NNUE runtime | **Gemini 4 Neon — High** | `Claude: Opus — High` |
| `I1` | Well-specified implementation | Tooling scripts, CI workflows, build profiles, exact-fingerprint refactors, ports from written handoffs | **Gemini 4 Neon — Medium** *(Flash — High for simple scripts)* | `Claude: Sonnet — Medium` |
| `M` | Mechanical / documentation / provenance | Ledger rows, phase-close sweeps, `HISTORY.md`, `CHANGELOG.md`, release cuts | **Gemini Flash — Medium** *(or Neon — Low)* | `Claude: Sonnet — Medium` |
| `V` | Verification / measurement | Qualification suites, pooled NPS reads, gate command preparation, calibration | **Gemini 4 Neon — Medium** *(or Flash — High)* | `Claude: Sonnet — High` |

Every non-trivial report opens with a **one-line recommendation** (what to do next and why, stated plainly before evidence and runnable commands — adopted from Basilisk) and ends with the exact next open leaf, its capability class, recommended model, and modules read.

---

## 3. Document Architecture, Ownership & Phase-Close Archival

### 3.1 Document Ownership (`A.1.2`)
1. `docs/PLAN.md` (migrated from root [PLAN.md](../PLAN.md) in `A.1.2`): Strictly forward-facing roadmap, operating rules, `### Active workflow register` (sole agent orientation source via `python tools/diag/plan_leaf.py`), `### Current checkpoint` (sole authoritative declaration of `Development head` fingerprint and `Released baseline`), `### Holds and obligations`, open phases, 1–2 sentence closed-phase summaries, protocols, release rules, and reusable research/implementation prompts.
2. `GUIDE.md`: Maintainer's human status board **and nothing else** (adopted from Rarog 2026-11-29). Entirely generated between markers by `tools/diag/guide_board.py`; agents never edit it manually and never orient from it.
3. `docs/PROCESS.md`: Research packet template, experiment registration template, step lifecycle, donor independence boundary, harness/adjudication/toolchain/NPS/Texel/SPSA/branch/PR/phase-close/release procedures, and runnable commands.
4. `docs/DESIGN.md` *(adopted from Basilisk)*: Compact engine invariants contract ("The Four Questions" required before any mechanism diff, score/perspective/mate/TB-band definitions, TT contract & concurrency model, endgame scaling & promotion-closure blast radius, bench fingerprint contract, 4 measurement layers, and performance assumptions).
5. `docs/HISTORY.md`: Completed phases/steps with close dates and verdicts, retired v1 numbering table (`1.x`–`6.5.x` -> `A`–`H`), and phase-close sweep parent commit SHAs. Never a source of next steps.
6. `docs/EXPERIMENTS.md` + `docs/experiments/MAN-<area><N>.md`: Split index keeping every row permanently, repeated calibration lessons, open retry map; active entries live in individual files so sessions never load a monolith.
7. `CHANGELOG.md` & `README.md`: Strictly user-facing (short, plain, one rounded Elo line at release opening; no game counts, error bars, node counts, parameter counts, or internal IDs). `[Unreleased]` grows as user-visible work lands.
8. **Legacy v1 cleanup (`A.1.2` / `A.1.3`):** Retire [REQUIREMENTS.md](../REQUIREMENTS.md)'s rigid 117-row freeze and fold [ARCHITECTURE.md](../ARCHITECTURE.md)'s dependency DAG into `docs/DESIGN.md` + `tools/diag/check_arch.py`. Move closed v1 plans/ADRs no longer needed by active contracts to `local/` via `phase_sweep.py` while keeping them accessible in Git history (`986b658`).

### 3.2 `/local/` Boundary & Phase-Close Sweep (`A.1.3`)
- **Single untracked root:** Add `/local/` to `.gitignore`, mirroring the tracked tree layout (`local/docs/archive/`, `local/analysis/artifacts/`, `local/tools/results/`, `local/hybrid/`, `local/refs/`). Consolidate raw run outputs (`tools/results/`, `artifacts/`, etc.) into `local/` so stray tool writes surface in `git status`.
- **Zero foreign code in Git:** Neither donor snapshots nor patches against foreign engines are tracked in Git. Donor bridges and patches live under `local/` with SHA-256 verification in the tools that apply them. Nothing tracked and no CI job may depend on `local/`.
- **Phase-close sweep (`tools/diag/phase_sweep.py`):** While a phase is open, all its registrations, analyses, recipes, and study scripts stay tracked. When the phase's last leaf closes:
  1. Mark `## Phase X — ... — CLOSED YYYY-MM-DD` in `docs/PLAN.md` over a 1–2 sentence summary, and move the phase text + cut checkpoint/holds verbatim to `local/docs/archive/PLAN-phase-<X>-<date>.md`.
  2. Append the phase's closed steps and outcomes to `docs/HISTORY.md`.
  3. Run `python tools/diag/phase_sweep.py --apply`: sweeps unreferenced `docs/experiments/`, `analysis/`, and `tools/` study artifacts via `git rm --cached` into `local/` at identical paths, converts kept-doc markdown links to swept files into plain text, and prunes foreign citations (`check_citations.py --prune`).
  4. Commit the sweep alone and record its parent commit SHA in `docs/HISTORY.md` so every swept file remains permanently readable via `git show <parent>:<path>` even without `local/`.

---

## 4. Development Cycle, Mechanical Guards & Testing

### 4.1 Research–Implementation Loop & Independent Reviews
- **Workflow states:** `RESEARCH -> READY_FOR_IMPLEMENTATION -> IMPLEMENTED -> LOCAL_QUALIFIED -> GAME_GATE -> CLOSED`.
- **`READY_FOR_IMPLEMENTATION` is a hard contract boundary:** Implementation owns Zig engineering, local tests, and cheap qualification inside the frozen contract; it never invents chess research or rescues a broken hypothesis by tweaking adjacent parameters. If a research premise proves false, implementation keeps useful instrumentation, logs the contradiction, and returns the leaf to `RESEARCH` with a numbered amendment.
- **Dependency-complete clusters:** Gate one cohesive, co-adapted cluster at a time (neither isolated uncoupled sub-features nor whole multi-month phases). Two failed coherent clusters in one programme stop the programme for a fresh evidence audit.
- **Independent reviews:** Run dedicated `R2` reviews before diagnosing/gating major rewrites (board rebuild, search clusters, whole HCE rebuild).

### 4.2 Automated Document & Provenance Checkers (`A.1.3`)
Replace rigid [tools/policy_check.zig](../tools/policy_check.zig) in Phase A.1 with modular Python checks run in CI's `documents` job and locally before PRs:
1. `check_guide.py` — combines Rarog's board-only `GUIDE.md`, dead-path, indentation, and `Development head` fingerprint sync checks with Basilisk's 64-char title cap, strict ordering (`(ANY TIME)`/`(REOPENED)`/`(EXTENDED)`), parent-tick consistency, and `CHANGELOG.md [Unreleased]` moved-fingerprint enforcement.
2. `check_rules.py` — enforces 18 KB / 200-line budgets, trigger parity, and `--triggered`.
3. `check_freeze.py` — walks commits on the branch above `master` and fails if an experiment registration adds a prediction and a non-`open` disposition in the same commit, or mixes registration and result in one `analysis/` commit.
4. `check_dispositions.py` — enforces matching leading disposition words between `docs/EXPERIMENTS.md` and `docs/experiments/MAN-*.md`.
5. `check_citations.py` — verifies every cited commit SHA is reachable on `master`, `refs/remotes/origin/pr/*`, a release tag, or the current branch (or listed in `citation_foreign.tsv`).
6. `check_arch.py` — preserves Manta's strict inward dependency boundary (`chess -> score -> eval -> search -> engine -> uci -> main`) in Zig imports.

### 4.3 Testing, Benchmarks & Fingerprints (`A.4.3`, `A.4.4`, `A.5.4`, `A.6.1`)
- **Multi-mode Zig suite:** `Debug`, `ReleaseSafe`, `ReleaseFast` across all 6 native OS/arch runners; `uci_runner` transcript tests; `differential_perft`; 41-fixture SEE contract (`tests/data/see-*.tsv`); **0-allocation per-node guard** at 1T & 4T; **search-path perft**; committed small Syzygy fixture (KQvK/KRvK) in CI; long-tier release checks (KBN-K mate drive + WAC band).
- **`bench 13` fingerprint migration (`A.4.4`):** Migrate Manta's deterministic fingerprint from `bench 6` (`355,879`) to **`bench 13`** over 40 fixed positions + EBF (matching Rarog and Basilisk) once Phase A.4/A.5 stabilizes depth-13 speed. Declared once in `docs/PLAN.md` (`Development head`), verified across all OS/arch targets in CI and across all release assets + universal tiers in `release.yml`.
- **Two-step pooled NPS + game-position read (`A.4.3`):** `tools/nps_read.py` runs interleaved cycles over 4 clean PGO (or ReleaseFast) builds per arm with a cross-platform idle-host guard (`<=15%` CPU via `GetSystemTimes` on Windows, `/proc/stat` on Linux, `psutil`/OS APIs on macOS) and antivirus warmup:
  - Step 1: 2 cycles (±0.4%), accept ≥ +0.9% / `NO_CHANGE` ≤ +0.1%.
  - Step 2: 6 cycles (±0.3%), accept ≥ +0.5% with CI > 0; reject cycles >1% from arm median.
  - Run on **both** `bench 13` AND a frozen 200-position game cohort (`tools/nps_positions_v1.jsonl` at matched node budget) so memory/prefetch gains hidden by L3-resident `bench 13` (like Basilisk `B.8.10`) are measured accurately.
- **Inline-attributing user-mode profiler (`A.4.3`):** Adopt Basilisk's approach (debug line tables + `llvm-symbolizer`) instead of uncalibrated ETW/PMC counters (which failed null validation twice in Basilisk `B.16.4`/`B.7.9`).

---

## 5. Harnesses, SPRT, Rule 7c SPSA & Live Cross-Engine Measurement

### 5.1 Colosseum Primary + Fastchess Backup (`A.4.1`)
- Adopt **Colosseum CLI** (pinned revision + SHA-256 in `tools/colosseum/colosseum.pin.json`) via portable Python (`tools/colosseum.py` and committed TOML profiles) as primary harness; keep fastchess and weather-factory working as backup cross-check through unified `tools/harness_common.py` guards (testing on Windows x64 first, fixing other platforms on demand).
- **Cross-Platform Python Tooling Rule:** All new and migrated harness, SPSA, pooled-NPS, profiling, and diagnostic scripts (`tools/colosseum.py`, `tools/harness_common.py`, `tools/nps_build_pool.py`, `tools/nps_read.py`, `tools/spsa_*.py`, `tools/diag/*.py`) are written in portable Python rather than PowerShell `.ps1` scripts so Manta can be developed across every supported platform. Verify locally on Windows x64 first; fix other platforms if and when development runs on them.
- **Shared match contract:** `3+0.03`, Hash 64, 1T, `UHO_Lichess_4852_v1.epd` paired/reversed in random order, **no adjudication** (rules of chess only), 20 ms margin, kept per-slot processes, 14 concurrent games on pinned physical cores excluding CPU 0 (15 slots for SPSA; explicit sibling-free CPU list for 4T — never SMT sibling packing, rejected in Basilisk `B.5.7`), standardized **10 ms opponent clock overhead**, `<=0.5%` fault ceiling, PGN pentanomial recount (`colosseum_recount.py`).
- **Brackets:** `[0,3]` nElo default; `[0,10]`/`[3,10]` wide only for large justified priors; `[-1.75, 0.25]` removal; 3-case repair ladder (1: exact/confined -> no games; 2: near-zero -> 2,000-game harm read; 3: shared signal -> `[-5,5]`), sized via `spsa_convergence_model.py`. Never extend or counterfactually re-score a stopped SPRT.

### 5.2 Rule 7c Single-Run SPSA (`A.4.2`)
Adopt Basilisk/Rarog's Rule 7c SPSA instead of fixed 2,000-iter blocks:
1. Run a zero-game 5-coordinate **curvature sweep** (`0.5×`, `0.75×`, `1×`, `1.5×`, `2×`) with a measured noise floor first; all-flat/monotone skips SPSA.
2. One continuous run on 15 slots × 30 games/iter to a registered ceiling (default 6,000 iters = 180k games), perturbation = 2 steps graded by rail room, `r_end = 0.00155`, **no fixed fault limit** that prevents resume.
3. Checkpoint reads at 2,000 and every +1,000 iterations (`tools/spsa_read.py`): exact sign-replay gradient-z test `z = Σ δ·D / √(Σ D²)`; stop when `quiet`; audit movers/rails via `tools/spsa_theta_audit.py` before bake.
4. Gate theta vs seeds: 6,000-game fixed gate when tune gain read ≥ +10 Elo (95% CI > 0), else `[0,3]` SPRT.

### 5.3 Live Cross-Engine Measurement (`A.5`, `B`, `C`, `E`)
Manta will actively measure against local **Stockfish** (`sf_16` HCE, `sf_11` / `9587eeeb`, `sf_19`), **Rarog**, and **Basilisk** binaries in Colosseum pools, board-replay benchmarks, equal-node/equal-time deficit meters, and `bench`/cohort node-speed profiling (keeping all third-party/reference trees and binaries outside Git).

---

## 6. Build Ergonomics, Fast Executables, Universal Binary & Latest-Zig Policy

### 6.1 Native Zig Build Ergonomics & CPU Tiers (`A.2.2`)
Eliminate Rust-style external `xtask` crates and CMake/Python wrapper sprawl by exposing clean commands directly in [build.zig](../build.zig) + `build_support/`:
- `zig build` — builds host's best portable tier (`pext`, `avx2`, `sse42`, `base`, or `arm64`) with full optimizations (never `-mcpu=native` by default, since Basilisk `BAS-P22`/`BAS-P26` measured `-mtune=znver3` 1.0% slower than portable `pext` on 5950X!).
- `zig build -Dtier=base|sse42|avx2|pext|avx512|native` — explicit single-tier builds (`avx2` targets `x86_64_v3` *without* PEXT for AMD family 15h/17h slow-PEXT CPUs; `pext` enables fast BMI2 PEXT).
- `zig build universal` — builds the 4-tier universal x86-64 binary (`A.3.1`).
- `zig build package`, `zig build verify-isa`, `zig build release-check` — packaging, ISA verification, and release validation.
- Remove all 18+ stale v1 experiment `-D` flags from [build.zig](../build.zig) (`A.2.1`).
- **Supported platforms (5 primary):** `(windows, linux) × (x64, arm64)` plus `macos-arm64`. Keep `macos-x64` (Intel macOS) **only** if it remains cheap and easy; drop it immediately if it adds CI or maintenance cost.

### 6.2 LLVM LTO, Pure-Zig PGO & 64-Byte Function Alignment (`A.2.3`)
- Enable `-flto` and `-fllvm` for release/tier builds, plus `-C`/`-mllvm -align-all-functions=6` (64-byte function alignment so universal relinking and minor edits cannot shift hot loops off cache lines, avoiding Basilisk `BAS-P20`'s −0.58% shift).
- Investigate pure-Zig LLVM PGO in `A.2.3`: Zig `0.17.1` supports `-femit-llvm-bc` + `-fllvm`, allowing an automated pipeline (emit bitcode -> `clang` `-fprofile-generate` -> train on `bench 13` -> `llvm-profdata merge` -> `clang` `-O3 -fprofile-use` -> link static binary). Benchmark actual pooled NPS gain on 5950X; adopt PGO for releases and universal builds if it beats plain LTO cleanly.

### 6.3 Universal x86-64 Binary (`A.3.1`, `A.3.2`)
- **Four x86-64 tiers:** `base` (`x86_64`), `sse42` (`x86_64_v2`), `avx2` (`x86_64_v3` minus `pext`), and `pext` (`x86_64_v3` + fast BMI2 `pext`) — matching Rarog/Basilisk for HCE (`avx512`/`avx512vnni`/`dotprod`/`i8mm` added in Phase F.5 for NNUE SIMD).
- **Build mechanism:** Compile each tier's optimized object (post-LTO/PGO) with 64-byte function alignment, prefix defined global symbols via `llvm-nm` + `llvm-objcopy --redefine-syms` (`manta_<tier>_*`, sharing value-named COMDAT constants), and link with baseline `universal/dispatch.zig` + one baseline Fathom object + static CRT.
- **Runtime dispatch (`universal/dispatch.zig`):** Reads CPUID/XGETBV OS YMM state, routes AMD family `0x15` and `0x17` to `avx2` (slow-PEXT guard), honors `MANTA_ISA=<tier>` override, and refuses unsupported forced tiers on stdout (`info string ...`) + stderr with exit 1.
- **Verification:** `tools/diag/verify_isa.py` checks per-tier ISA boundaries and 64-byte alignment of hot functions; GitHub Actions `select` job tests Intel SDE (`9.58.0`) auto-selection and forced-tier refusal across Pentium 4, Nehalem, Sandy Bridge, Ivy Bridge, Haswell, Skylake, Ice Lake, and Alder Lake.

### 6.4 Mandatory Latest Stable Zig Policy & Upgrade Procedure
Manta tracks the **latest stable Zig release** (`0.17.1` today). Deprecated Zig APIs, compatibility shims, and suboptimal language patterns are forbidden. Every new stable Zig release triggers an ad-hoc between-units PR following this 6-step protocol:
1. **Survey:** Read the Zig release notes and LLVM version bump across every release crossed; audit `src/`, `tests/`, `build.zig`, `build_support/`, and `tools/` for deprecated APIs and new optimization/language features worth adopting, recording recommendations in `analysis/zig_<ver>_features_<date>.md`. (Feature adoptions land in separate commits *after* the toolchain pin.)
2. **Register:** Record baseline/candidate compilers, fingerprint, and instruction-change prediction before building.
3. **Qualify & Pin:** Update `build_support/zig_version.zig`, `build.zig.zon`, `.github/actions/setup-zig/action.yml`, and `tools/ci/install-zig.{ps1,sh}` (verified SHA-256s); pass `zig build lint`, `check`, and `Debug`/`ReleaseSafe`/`ReleaseFast` tests at the exact fingerprint.
4. **Code Compare (`tools/diag/code_compare.py`):** Disassemble clean builds on both compilers and compare normalized instructions (ignoring address shifts). If instructions match, skip timed NPS reads; if instructions differ, run a pooled-NPS read (and SPRT only if codegen/behavior warrants).
5. **Record:** Update `docs/PLAN.md` checkpoint and one `[Unreleased]` line in `CHANGELOG.md` (`Building from source requires Zig <version>.`).

---

## 7. Git, PRs, CI, Releases & Repository QoL

### 7.1 Branches, PRs, Squash Messages & GitHub Settings (`A.1.3`)
- **Trunk workflow:** `master` is the only long-lived branch, always kept on `X.Y.Z-dev` between releases (`1.3.0-dev` right after Phase A starts) and plain `X.Y.Z` on release PRs. Every feature/unit lives on a short-lived branch, merges `master` into the branch before PR review if `master` moved, lands as **one squash commit**, and is deleted.
- **Standing "Open PR" 4-Step Workflow (to be codified in `AGENTS.md` and `docs/PROCESS.md`):** Whenever the maintainer requests to open or do a PR, execute all four steps automatically without asking:
  1. **Clean-up:** check `git status`, merge `origin/master` into the branch if `master` moved, remove any stray files, and run scoped local checks (`lint`, doc checks, relevant tests).
  2. **Push:** `git push -u origin <branch>`.
  3. **Open PR:** `gh pr create --base master --head <branch>` using the Stockfish/Linux squash title and body contract (zero AI attribution).
  4. **Watch & auto-fix CI:** monitor all PR checks (`CI` and `Release`) until completion; if any check fails, inspect failed logs, fix cleanly on the branch, verify locally, commit, push, and re-watch until green (never squash-merge unless explicitly asked).
- **Squash PR message contract (Stockfish / Linux-kernel shape):**
  - **Title:** Short imperative summary of what changed (e.g., `"Rebuild transposition table with XOR-guarded slots"`), with **no** Elo results, phase/leaf IDs, or ledger IDs.
  - **Body:** Plain lines explaining what and why, wrapped at 72 columns.
  - **Results:** One line per test/gate (e.g., `STC 3+0.03: +42.1 ± 11.4 Elo (1,480 games)` or `No game test: documentation and tooling only.`).
  - **Bench line:** `Bench: <nodes>` matching `master`'s post-merge fingerprint.
  - **Zero AI attribution** anywhere in commits, PR titles/descriptions, or files.
- **Maintainer GitHub & Local Clone Checklist (Phase A.1):**
  1. Local clone refspec so `check_citations.py` retains PR commit history across `git fetch --prune`:
     ```powershell
     git config --add remote.origin.fetch "+refs/pull/*/head:refs/remotes/origin/pr/*"
     ```
  2. GitHub Repo Settings -> Pull Requests: enable **Allow squash merging** only (disable merge commits & rebase merging); set default squash commit message to **Pull request title and description**; enable **Automatically delete head branches**.
  3. GitHub Branch Protection / Ruleset on `master`: require pull request before merging; require linear history; require status checks **`ci-ok`** and **`release-ok`**; block force pushes and deletions.

### 7.2 Versioning & Release Pipeline (`A.2.4`)
- **Version ladder:** `1.3.0` (optional Phase A consolidation), `1.4.0` (Phase B search), `1.5.0` (Phase C HCE), `1.6.0` (Phase E Classical #1 milestone), **`2.0.0`** (first Phase F NNUE release).
- **Binary & UCI naming:**
  - `id name Manta X.Y.Z` on release; `Manta dev-<yyyymmdd>-<8hex>` (`-m-` if dirty, refused by harnesses) on dev builds — **never** include CPU tier or build kinds in `id name`.
  - Startup info line: `Manta <version> by Miloslav Macurek (<tier>, <kinds>)`.
  - Release assets (5 primary archives: `windows-x64`, `windows-arm64`, `linux-x64`, `linux-arm64`, `macos-arm64`; `macos-x64` retained only while cheap and easy): `manta-X.Y.Z-{windows-x64,windows-arm64}.zip` and `manta-X.Y.Z-{linux-x64,linux-arm64,macos-arm64}.tar.gz`, each containing one folder with binary, `LICENSE`, `LICENSE-Fathom`, `README.md`, `CHANGELOG.md`.
- **CI & `release.yml` upgrades:** Keep PR-only CI + tag-driven `release.yml`; add `documents` job, multi-runner `bench-agreement`, `verify-isa`, unpack-then-smoke/bench verification on packaged archives, static CRT verification (`readelf -l` no `INTERP` on Linux), Intel SDE `select` job for universal x86-64 binaries, and single aggregating `ci-ok` / `release-ok` gates.

---

## 8. Synthesis: Improving Beyond Rarog and Basilisk

Manta's Phase A process combines the strongest parts of both predecessors while eliminating their documented pain points:
1. **Rarog's lean-repo discipline + Basilisk's technical contract rigor:** Adopts Rarog's `/local/`, `phase_sweep.py`, `check_freeze.py`, `code_compare.py`, and board-only `GUIDE.md` alongside Basilisk's `docs/DESIGN.md`, `tools/texel/HANDBOOK.md`, changelog-fingerprint check, and clean GPL-3.0-only donor hygiene (avoiding Rarog's AGPL rewrite detour and Basilisk's 940-file remote bloat).
2. **Unified Zig build & cross-platform Python tooling:** Replaces Rust's separate `xtask` crate and Basilisk's CMake+Python glue directly inside `build.zig`, and builds cross-platform Python harness/NPS/SPSA/diagnostic tools from Phase A (tested on Windows x64 first, avoiding Basilisk's Phase H.5 rewrite).
3. **Pre-avoided dead ends:** Never spends time on SMT sibling packing, ETW PMC counters, 2,000-iter SPSA block resets, single-K Texel on rebuilt HCE, `-mcpu=native` release builds, or unaligned universal relinks.
