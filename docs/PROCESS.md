# Manta recurring procedures

This document defines how Manta leaves are researched, registered, implemented,
measured, gated, released, and closed. Operating invariants live in
[AGENTS.md](../AGENTS.md) and its triggered modules in `docs/rules/`; the
forward roadmap lives in [PLAN.md](PLAN.md); live engine invariants live in
[DESIGN.md](DESIGN.md).

## 1. Document ownership map

| File | Owns |
|---|---|
| [AGENTS.md](../AGENTS.md), `docs/rules/` | Always-loaded core contract, triggered modules, and capability-class model mapping |
| [PLAN.md](PLAN.md) | Forward roadmap, `### Active workflow register`, `### Current checkpoint`, holds, and protocols |
| [GUIDE.md](../GUIDE.md) | Maintainer's generated status board only (`python tools/diag/guide_board.py`) |
| [DESIGN.md](DESIGN.md) | Engine invariants contract, "The Four Questions", dependency DAG, and score/TT/bench bands |
| [EXPERIMENTS.md](EXPERIMENTS.md), [docs/experiments/](experiments/README.md) | Experiment index, frozen predictions, calibrations, and retry triggers |
| [HISTORY.md](HISTORY.md) | Closed phases, retired v1 numbering map (`0`–`11` -> `A`–`I`), and sweep parent commit SHAs |
| [PROCESS.md](PROCESS.md) | Research/registration templates, donor boundary, harness/SPSA/Texel/Zig/PR/release procedures |
| [CHANGELOG.md](../CHANGELOG.md), [README.md](../README.md) | Strictly user-facing release notes and usage/build documentation |

## 2. Research packet and implementation handoff

Use a packet under `analysis/` whenever a decision would make `docs/PLAN.md`
unwieldy; smaller leaves stay in `docs/PLAN.md`. A packet is a live decision
record, not a second roadmap.

```markdown
# <leaf> — <research question>

## Decision needed
## Known evidence
<!-- Concrete IDs, measurements, and conditions; distinguish fact from inference. -->
## Unknowns
## Hypotheses
<!-- H1 plus credible competitors; omit decorative alternatives. -->
## Interaction map
<!-- Producer -> stored state -> consumers; duplicated signals and lifetimes. -->
## Cheapest discriminating tests
## Prospective prediction
<!-- Expected diagnostic/Elo movement if defensible, confidence, likely failure mode. Freeze before exposure. -->
## Falsifiers and stop conditions
## Decision
<!-- READY_FOR_IMPLEMENTATION / MORE_RESEARCH / NO_CHANGE. -->
## Implementation handoff
<!-- Fill only when READY_FOR_IMPLEMENTATION. -->
```

`READY_FOR_IMPLEMENTATION` is a hard contract boundary: the handoff fixes the
intended semantics, local interactions, invariants, instrumentation, deterministic
tests, cheap qualification, maintainer-owned gate, acceptance/rejection rules,
and explicit non-goals. If a premise proves false during implementation, keep
useful instrumentation, log a numbered amendment in the packet, and return the
leaf to `RESEARCH`.

## 3. Experiment registration, freeze, and disposition sync

Register every playing-strength or tuning run **before** building or launching
games as its own file `docs/experiments/MAN-<area><N>.md`, and add one index row
to [EXPERIMENTS.md](EXPERIMENTS.md). Keep the registration commit separate from
any later result commit (`tools/diag/check_freeze.py`).
The file's `- Disposition:` line and the index row's Disposition cell must open
with the same leading word (`open` until resolved, checked by
`tools/diag/check_dispositions.py`). Append results and
calibration without rewriting the original prediction.

```markdown
# MAN-<area><N> — <short name>

- Date / owner:
- Baseline SHA / candidate SHA / dirty-diff hash:
- Binary / compiler / build tier / PGO identity:
- Research question:
- Hypothesis / proposed mechanism:
- Competing hypotheses:
- Interacting mechanisms / consumers:
- **PRE-REGISTERED PREDICTION (freeze before exposure):**
  - Expected diagnostic movement:
  - Expected Elo sign/range, if defensible:
  - Probability positive/useful and confidence basis:
  - Most likely failure mode:
- Falsification criteria:
- Cheapest prior falsifier:
- Registered gate, verbatim command, and stop rule:
- Full conditions / provenance: flags, manifests, hashes, book/hash, TC,
  threads, Hash, concurrency, affinity, zero-adjudication policy
- Result:
  - Diagnostics: nodes, EBF, NPS, depth, counters, suites (not the verdict)
  - Games/verdict: games, W-D-L, Elo/nElo and CI, LLR
- Disposition: open | accepted | retained | rejected | refuted | inconclusive | observation | no-change | deferred | withdrawn
- **PREDICTION CALIBRATION (append after exposure):**
  - Original prediction (do not rewrite):
  - Observed result; sign and magnitude reasonable?:
  - Proposed causal mechanism supported?:
  - Missed interaction or instrument failure?:
  - Confidence over/under-calibrated?:
- Postmortem:
- Conditional lesson:
- Retry trigger or `closed`:
- Artifacts / commits:
```

## 4. Donor boundary and shared vs first-party tooling

- **Primary donor:** Stockfish (`GPL-3.0-or-later`; `sf_19` / dated `master` for
  search, SMP, TM, WDL, and NNUE; `sf_11` commit `9587eeeb` for classical HCE).
- **Secondary donor:** Pawnocchio (`GPL-3.0`; Zig structure, hot-path bitboard,
  SIMD/PEXT idioms, build targets, and NUMA). Stockfish governs chess/search behavior.
- **AGPL or unlicensed engines:** ideas-only — never code, constants, tables, or
  named donors.
- **Zero foreign donor code in Git:** donor trees, bridges, and patches stay
  outside Git (under `/local/`) with SHA-256 verification.
  The sole tracked third-party runtime dependency is the pinned MIT-licensed
  Fathom Syzygy library under `third_party/fathom/`
  ([fathom-vendor.json](../config/fathom-vendor.json)).
- **Shared vs first-party tooling:** `net_trainer` owns engine-agnostic NNUE
  data, training, export, and conformance tooling (never fork or reimplement it).
  Basilisk and Rarog are the maintainer's own engines under the same licence:
  their tooling may be copied into Manta and maintained as first-party code.

## 5. Harnesses, SPRT brackets, Rule 7c SPSA, and pooled NPS

### Cluster lifecycle
Every behavioral cluster follows: *audit -> register -> implement -> prove
correctness -> explain -> fit -> gate -> record*. Two rejected clusters stop a
programme and force a fresh evidence audit before building a third.

### Match conditions and harnesses
- **Primary harness (`A.4.1`):** pinned Colosseum CLI (`0.5.0` initially;
  upgrade to `0.6.0` on demand once released) via portable Python
  (`tools/colosseum.py` + TOML profiles, provisioned by `tools/setup_tools.py`),
  with `fastchess` and `weather-factory` retained as backup cross-checks through
  `tools/harness_common.py`. Use `tools/diag/suite_runner.py`
  (`colosseum-cli suite` + `tools/diag/canary_v1.epd`) for fixed-work EPD/FEN
  suites, `tools/diag/colosseum_recount.py` for independent PGN pentanomial
  recounts, `tools/diag/conversion_audit.py` for endgame conversion audits, and
  `tools/diag/bench_meters.py` for cross-engine `bench 13` / eval / search
  meters.
- **Zero adjudication (ADR-0071 / `natural-v1`):** games end only by the rules
  of chess (no resignation, draw-count, or move-cap adjudication).
- **Shared contract:** `3+0.03`, `Hash=64`, `Threads=1` (explicit sibling-free
  physical cores for 4T, never SMT siblings), `UHO_Lichess_4852_v1.epd`
  paired/reversed in random order, 20 ms margin, kept per-slot processes, 14
  concurrent games on pinned physical cores excluding CPU 0 (15 slots for SPSA),
  standardized `10 ms` opponent clock overhead, `<= 0.5%` fault ceiling, PGN
  pentanomial recount.
- **Brackets:** `[0, 3]` nElo default; `[0, 10]` / `[3, 10]` wide for justified
  large priors; `[-1.75, 0.25]` removal; `[-5, 0]` simplify when registered;
  3-case repair ladder (Case 1 exact/confined -> no games; Case 2 near-zero ->
  2,000-game harm read; Case 3 shared signal -> `[-5, 5]`).

### Rule 7c single-run SPSA (`A.4.2`)
1. Run a zero-game 5-coordinate **curvature sweep** (`0.5x`, `0.75x`, `1x`,
   `1.5x`, `2x`) via `tools/spsa_curvature_sweep.py` with a measured noise floor
   first; all-flat/monotone skips SPSA. Never mix search and HCE coordinates in
   one run.
2. Generate the Colosseum SPSA config via `tools/spsa_config_to_colosseum.py`
   and run one continuous run (15 slots, 30 games/iter) to a registered ceiling
   (default 6,000 iters = 180k games), perturbation = 2 steps graded by rail
   room, `r_end = 0.00155`, no fixed fault limit blocking resume.
3. Read checkpoints at 2,000 and every +1,000 iterations (`tools/spsa_read.py`
   on `0.5.0`, migrating to `colosseum-cli spsa read --json` + thin threshold
   check on demand once `0.6.0` is adopted) via exact sign-replay gradient-z
   test (`z = sum(delta * D) / sqrt(sum(D^2))`), check convergence with
   `tools/spsa_convergence_model.py`, stop when `quiet`, and audit movers/rails
   (`tools/spsa_theta_audit.py`) before baking.
4. Gate theta vs seeds: 6,000 fixed games if tune gain read `>= +10` Elo with
   CI > 0, else `[0, 3]` SPRT.

### Two-step NPS reads, profiling, board meters, and Texel fits (`A.4.3`, Phase D)
- **Two-step pooled NPS (`tools/nps_build_pool.py` + `tools/nps_read.py` on
  `0.5.0`, migrating to `colosseum-cli nps` + `host-load` on demand once
  `0.6.0`+ ships durable `--positions-file`):** interleaved cycles over 4 clean
  PGO builds per arm on an idle host (`<= 15%` CPU) with antivirus warmup,
  measured on **both** `bench 13` and the frozen 200-position game cohort
  (`tools/nps_positions_v1.jsonl`, built by `tools/nps_positions.py`): Step 1 =
  2 cycles (`+-0.4%`, accept `>= +0.9%` / `NO_CHANGE <= +0.1%`), Step 2 = 6
  cycles (`+-0.3%`, accept `>= +0.5%` with CI > 0; reject cycles `> 1%` from
  arm median).
- **Inline-attributing profiler and board micro/replay benchmarks:** profile
  hot paths with `tools/profile.py` + `tools/diag/profile_regions.py`, and
  measure board/movegen/SEE changes with `tools/diag/board_micro_run.py` and
  `tools/diag/board_replay_run.py`.
- **Texel refits (Phase D, `tools/texel/`):** `k-phase` / admissible static
  objective verified for float64 full rank; repeat registered changed-data
  refit cycles until the first no-gain/failed cycle or attractor convergence.

## 6. Mandatory latest-stable Zig upgrade procedure

Manta tracks the latest stable Zig release (`0.17.1` currently). Each new stable
release lands as an ad-hoc between-units PR:
1. **Survey:** read release notes and LLVM version bump across every release
   crossed; audit `src/`, `tests/`, `build.zig`, `build_support/`, and `tools/`
   for deprecated APIs and new features, recording recommendations in
   `analysis/zig_<ver>_features_<date>.md`.
2. **Register:** record baseline/candidate compilers, fingerprint, and
   instruction-change prediction before building.
3. **Qualify & Pin:** update `build_support/zig_version.zig`, `build.zig.zon`,
   `.github/actions/setup-zig/action.yml`, and `tools/ci/install-zig.{ps1,sh}`
   (verified SHA-256s); pass `zig build lint`, `zig build check`, and
   `Debug`/`ReleaseSafe`/`ReleaseFast` tests at exact fingerprint.
4. **Code Compare (`tools/diag/code_compare.py`):**
   compare normalized disassembly (stripping address shifts and data
   displacements, never raw binary bytes) across both plain and PGO builds; if
   normalized instructions match in both modes, skip timed NPS reads.
5. **Conditional Speed Read:** run a controlled NPS read only when normalized
   instructions differ (typical on Zig minor / LLVM major bumps); compiler
   patch releases with identical instructions owe no timed reads or games.
6. **Record:** update `docs/PLAN.md` checkpoint and one `[Unreleased]` line in
   `CHANGELOG.md` (`Building from source requires Zig <version>.`).

## 7. Branches, PRs, phase-close sweep, and releases

- **Trunk & branches:** `master` stays on `X.Y.Z-dev` between releases (`X.Y.Z`
  on release PRs). Deliver work in bigger coherent chunks (e.g., a complete
  parent step or dependency-complete cluster per short-lived branch and PR
  rather than micro-PRs per sub-leaf), commit in small verified steps (engine
  separate from tooling/docs), and merge via PR as one Stockfish/Linux-style
  squash commit with **zero AI attribution**.
- **Standing "Open PR" 4-step workflow:** when asked to open/do a PR: (1) clean
  up (`git status`, merge `origin/master` if moved, run scoped local checks,
  and remove stray files plus unneeded build artifacts in `zig-out/` and
  `.zig-cache/`), (2) `git push -u origin <branch>`, (3) `gh pr create
  --base master --head <branch>` using the squash contract, (4) watch and
  auto-fix CI until green (never merge unless asked).
- **Phase-close sweep (`tools/diag/phase_sweep.py`):** at
  the close of each phase, archive the phase body + checkpoint/holds verbatim to
  `local/docs/archive/PLAN-phase-<X>-<date>.md`, replace the phase in
  `docs/PLAN.md` with `— CLOSED YYYY-MM-DD` and a 1–2 sentence summary, append
  outcomes to `docs/HISTORY.md`, run `phase_sweep.py --apply` in its own commit,
  and record its parent commit SHA in `docs/HISTORY.md`.
- **Releases:** tag `vX.Y.Z` on `master` (or descending from `vX.Y.0` for patch
  releases); [release.yml](../.github/workflows/release.yml) validates version,
  changelog, and fingerprint parity (`tools/ci/release_check.py`) across the 5
  supported platforms (`windows`/`linux` x `x64`/`arm64` + `macos-arm64`).
