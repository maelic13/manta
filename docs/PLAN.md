# Manta development plan

This is the forward roadmap: what will be done, in what order, why, and what
decides each step. It does not record history or research essays. The
process-migration specification lives in
[PROCESS_MIGRATION.md](PROCESS_MIGRATION.md), the donor and architecture
research lives in
[DONOR_ARCHITECTURE_RESEARCH.md](DONOR_ARCHITECTURE_RESEARCH.md), the
maintainer's status board lives in [GUIDE.md](../GUIDE.md), recurring procedures
live in [PROCESS.md](PROCESS.md), live engine invariants in
[DESIGN.md](DESIGN.md), experiment records in [EXPERIMENTS.md](EXPERIMENTS.md),
closed work in [HISTORY.md](HISTORY.md), and the retired `1.x` roadmap
(`0`–`6.5`) is preserved in Git at `git show 986b658:PLAN.md` and
`git show 986b658:GUIDE.md`.

## 1. Objective and gates

**Objective.** Build the strongest correct chess engine practical in Zig, in
two ordered stages:

1. **Stage 1 — Classical (#1 HCE in the world, Phases A–F).** With a
   hand-crafted evaluation only, beat **Stockfish 16 (`Use NNUE=false`)**
   head-to-head at `3+0.03` and `10+0.1` (95% CI excluding zero), beat the
   strongest contemporary HCE engines (**Rarog** and **Basilisk** classical
   heads) to finish **#1 among HCE-only engines**, and score at least 50%
   head-to-head against **Critter 1.6a, Houdini 3, Rybka 4.1, and Fritz 16**
   at both 1 thread and sibling-free 4 threads (with the pooled four-engine
   95% interval excluding a loss).
2. **Stage 2 — NNUE (own data only, Phases G–I).** Opened only after Stage 1's
   classical #1 goal is reached. Train neural networks exclusively on Manta's
   own games, beat the final classical release at STC, LTC, and 4T, and enter
   **CCRL Top 100** (Phase G) and **CCRL Top 50** (Phase H).

### Starting point (`v1.2.2`, `986b658`, Zig `0.17.1`)

| Metric | Measured Baseline | Notes |
|---|---|---|
| Release / Version | `1.2.2` (`v1.2.2`) | Clean `master`, Zig `0.17.1` pinned |
| Fingerprint | `bench 13` = `16,195,477` / EBF `2.807` | One-thread depth-13 bench is `16,195,477` nodes (re-baselined by `MAN-B01` from `v1.2.2` `40,577,257`) |
| Strength (`1.1.0`–`1.2.1`) | ~`2670` Colosseum (`1.1.0`) + `+57` Elo (`1.2.0`+`1.2.1`) | ~`360` below Rarog `2.4.0` / Basilisk `1.10.0` at `1.1.0` |
| Speed (`5950X`, `bench 11`) | `2.222 M` NPS native (`2.161 M` portable `x86-64-v2`) | No LTO, no PGO, no `avx2`/`pext`/universal tiers |
| Board & SEE (`0.16.0`) | `0.638` geomean vs Basilisk (`0.531` Threshold SEE) | Re-measured under Zig `0.17.1` in `A.5` |
| HCE throughput | `3.45 M eval/s` (`5950X`) | Scalar full-refresh, 16-entry pawn cache, uncalibrated king danger |
| Known defects | KBN-K conversion (issue #4); `Syzygy50MoveRule` root bug; no `MultiPV`/`UCI_ShowWDL` | Fixed in `A.6.1` and `D.3.2` |

## 2. Operating rules

1. **Donor architecture, own Zig implementation.** Stockfish (`GPL-3.0-or-later`)
   is the primary donor (`sf_19` / dated `master` for search, SMP, TM, WDL, and
   NNUE; `sf_11` / `9587eeeb` for classical HCE). **Pawnocchio** (`GPL-3.0`) is
   the secondary donor for Zig structure, hot-path bitboard/SIMD/PEXT idioms,
   build targets, and NUMA; Stockfish governs all chess and search behavior.
   AGPL or unlicensed engines are ideas-only (never code, constants, tables, or
   named donors). Cite exact donor commit SHAs (`git -C <donor> show
   <hash>:<path>`). Keep zero foreign code or patches tracked in Git.
2. **Constants are seeds.** Ported GPL constants sit on the donor's scale and
   tree population. Convert eval-coupled search seeds using the three-column
   rule (scaled `sf_19`, scaled `9587eeeb`, and current Manta value), sweep for
   curvature, fit locally, and gate before adoption. Never mix search and HCE
   coordinates in one SPSA run.
3. **Clusters, not features.** Gate one dependency-complete, co-adapted
   cluster at a time — never isolated coupled sub-features and never a whole
   phase at once.
4. **Compatibility over completeness.** Audit producers, consumers, ordering-to-pruning
   feedback, evaluation-to-margin coupling, TT masking, and history gravity
   before changing any mechanism.
5. **Cluster lifecycle.** Every behavioral cluster follows: *audit -> register
   -> implement -> prove correctness -> explain -> fit -> gate -> record*.
   Default SPRT bracket is `[0,3]` nElo (`[0,10]`/`[3,10]` only for justified
   large priors; `[-1.75, 0.25]` for removals; 3-case repair ladder for bug
   fixes). Never change bounds, cap, book, or adjudication after seeing games.
6. **Two rejected clusters stop a programme** and force a fresh evidence audit
   before building a third.
7. **Match conditions.** Every strength A/B runs with **zero adjudication**
   (game end by the rules of chess only), `3+0.03`, `Hash=64`, 1T, paired/reversed
   UHO openings in random order, pinned physical cores excluding CPU 0 (explicit
   sibling-free physical cores for 4T, never SMT siblings), and standardized
   `10 ms` opponent clock overhead. Never extend or re-score a stopped SPRT.
8. **Rule 7c SPSA and curvature sweeps.** Before any SPSA, run a zero-game
   5-coordinate curvature sweep (`0.5x`, `0.75x`, `1x`, `1.5x`, `2x`) with a
   measured noise floor; all-flat/monotone skips SPSA. Run Rule 7c as one
   continuous run (15 slots, 30 games/iter, 2× room-graded perturbation,
   `r_end = 0.00155`, no fixed fault limit), read checkpoints at 2,000 and
   every +1,000 via exact sign-replay gradient-z test, audit theta before bake,
   and gate theta vs seeds (`6,000` fixed games if tune read ≥ `+10` Elo, else
   `[0,3]` SPRT).
9. **Measurement discipline and cross-engine reads.** Theory truth, conversion,
   tree shape, NPS, and Elo have no fixed exchange rate. Measure speed via
   two-step interleaved reads (`bench 13` + 200-position game cohort; verify
   PGO image determinism before pooling identical copies, and migrate from
   `nps_read.py` to `colosseum-cli nps` on demand once durable `--positions-file`
   ships) on an idle host. Use live Stockfish, Rarog, and Basilisk binaries for
   real differential, board-replay, equal-node, and pool measurements.
10. **Freeze predictions before exposure.** Commit experiment registrations
    before building or running them; append calibration afterwards without
    rewriting the prediction.
11. **Latest stable Zig.** Manta tracks the **latest stable Zig release**
    (`0.17.1` today). Deprecated APIs, compatibility shims, and suboptimal
    patterns are forbidden. New stable Zig releases land as ad-hoc between-units
    PRs following the 6-step upgrade protocol (release-note & minor-feature
    survey, pre-registered ledger row, full multi-profile qualification,
    `code_compare.py` normalized instruction diff across plain and PGO builds,
    conditional NPS read only when instructions differ, and changelog update).
12. **Clean commits, chunked squash PRs, open-PR workflow, and `/local/`.** Deliver
    work in bigger coherent chunks (e.g., a complete parent step or
    dependency-complete cluster per short-lived branch and PR rather than
    micro-PRs). Separate engine, tooling, and documentation commits inside the
    branch, and land via PR as one Stockfish/Linux-style squash commit with zero
    AI attribution. When the maintainer asks to open a PR, clean up/verify
    locally, push, create the PR, and watch/auto-fix CI checks until green. At
    each phase close, run `phase_sweep.py` to archive closed phase text and
    unreferenced study files into `/local/` while keeping the sweep's parent
    commit SHA in `docs/HISTORY.md`.
13. **Expensive jobs are the maintainer's.** Long matches, SPRTs, SPSA, datagen,
    and heavy profiling are prepared and live-wire-verified by agents and
    launched by the maintainer.
14. **Supported platforms and cross-platform Python tooling.** Manta targets
    `windows`/`linux` × `x64`/`arm64` plus `macos-arm64` (Intel macOS dropped).
    Write all new and migrated development, harness, SPSA, NPS, profiling, and
    diagnostic tools in portable Python rather than PowerShell `.ps1` scripts so
    they work across platforms; test on Windows x64 first (current dev host)
    and fix other platforms on demand.
15. **Iterative Texel refit cycles.** Repeat own-game datagen and `k-phase`
    Texel refit cycles in Phase D only under a prospectively registered
    changed-data hypothesis; stop at the first no-gain/failed cycle or once
    weights converge to the same attractor.

### Workflow states and capability classes

`RESEARCH -> READY_FOR_IMPLEMENTATION -> IMPLEMENTED -> LOCAL_QUALIFIED -> GAME_GATE -> CLOSED`

`READY_FOR_IMPLEMENTATION` is the hard contract boundary: mechanism, semantics,
interactions, invariants, falsifiers, and gate rules are fixed in research; if a
premise proves false during implementation, keep instrumentation, log the
contradiction, and return the leaf to `RESEARCH`.

| Class | Required Capability | Typical Scope |
|---|---|---|
| `R3` | Frontier causal / architecture research | Programme investigations, cluster & NNUE architecture design |
| `R2` | Bounded correctness-sensitive reasoning | Audits, contracts, independent reviews, SPSA surfaces |
| `I2` | Difficult implementation | Board/SEE, search clusters, whole HCE rebuild, SIMD, universal binary, NNUE |
| `I1` | Well-specified implementation | Tooling, CI workflows, build tiers, exact-fingerprint refactors, written ports |
| `M` | Mechanical / documentation / provenance | Ledger rows, phase-close sweeps, `HISTORY.md`, `CHANGELOG.md`, release cuts |
| `V` | Verification / measurement | Qualification runs, pooled NPS, gate prep, calibration |

Model recommendations live in [AGENTS.md](../AGENTS.md).

### Active workflow register

| Leaf | Workflow state | Class | Current decision |
|---|---|---|---|
| A.6.3 | RESEARCH | M | Cut optional `1.3.0` consolidation release (or carry `1.3.0-dev` into Phase B) and run Phase A closing sweep. |

### Current checkpoint

| Item | Value |
|---|---|
| Released baseline | `1.2.2` (`v1.2.2`, `bench 13` = `40,577,257`, legacy `bench 6` = `355,879`) |
| Development head | `385f8bf` (`a6-uci-syzygy-baselines`; Zig `0.17.1`; `bench 13` = `16,195,477` / EBF `2.807`; 200-pos PGO NPS `1,875,320`) |
| Active phase | `Phase A` |
| Active experiment | `None` |
| Long job | `None` |
| Next release | `1.3.0` (optional Phase A consolidation) or `1.4.0` (optional Phase C search); `1.5.0` (Phase D own-fitted HCE); `1.6.0` (Phase F Classical #1); `2.0.0` (Phase G NNUE) |

### Holds and obligations

- **Null calibration (`natural-v1`):** Waived by maintainer decision in `A.4.1` (`colosseum-cli 0.5.0` already null-calibrated on this 5950X host in Rarog).
- **KBN-K mate conversion (issue #4):** Tracked defect; resolved in `D.3.2`.

## Phase A — Process, repository, build/tiers, instruments, board rework, and baselines

Implement the full development workflow, native Zig build/tier/universal
infrastructure, measurement harnesses, fast board/movegen/SEE foundation, and
5950X baselines in clean PR-sized chunks.

- **A.1 Agent rules, document architecture, and repository workflow — `R2`, CLOSED 2026-12-04.**
  Split rules under strict 18 KB budgets, establish forward-only document
  ownership, configure `/local/` separation, and align GitHub PR/branch rules.
    - **A.1.1 Single agent-agnostic `AGENTS.md`, modular `docs/rules/`, and `check_rules.py` — `I1`, CLOSED 2026-12-04.**
      Core `AGENTS.md` (≤18,000 B, ≤200 lines, capability-class model table,
      no `CLAUDE.md`/`.claude/`) plus 6 triggered modules (`research`, `engine`,
      `measurement`, `gating`, `documents`, `evidence`) enforced in CI.
    - **A.1.2 Migrate roadmap, ledger, `PROCESS.md`, `DESIGN.md`, and `HISTORY.md` into `docs/` — `M`, CLOSED 2026-12-04.**
      Move `PLAN.md` to `docs/PLAN.md`, add `docs/PROCESS.md`, `docs/DESIGN.md`,
      `docs/HISTORY.md` (with `1.x`–`6.5.x` number map), split `EXPERIMENTS.md`,
      and retire/archive legacy `REQUIREMENTS.md`/`ARCHITECTURE.md` monoliths.
    - **A.1.3 Set up `/local/`, `phase_sweep.py`, doc checkers, and GitHub PR/branch rules — `I1`, CLOSED 2026-12-04.**
      Consolidate `.gitignore` around `/local/`, deploy `check_guide.py`,
      `check_freeze.py`, `check_dispositions.py`, `check_citations.py`,
      `check_arch.py`, `plan_leaf.py`, `phase_sweep.py`, add `.github/pull_request_template.md`,
      wire checkers into CI, and retire legacy `policy_check.zig`.
- **A.2 Build ergonomics, CPU tiers, LTO/PGO, CI, and Zig upgrade pipeline — `I2`, CLOSED 2026-12-04.**
  Delivered single-command Zig builds across portable CPU tiers with 64-byte
  alignment, deterministic bitcode LLVM PGO, static Linux musl CRT, and
  upgraded 5-platform CI/release verification.
    - **A.2.1 Clean stale v1 build flags, bump to `1.3.0-dev`, commit-based `id name` and startup banner — `I1`, CLOSED 2026-12-04.**
      Stripped 20 stale v1 `-D` flags from `build.zig` (keeping `-Dtune`),
      bumped version to `1.3.0-dev`, adopted `Manta dev-<yyyymmdd>-<8hex>`
      (`-m-` when dirty) in `id name` (never tier/kinds), and moved tier/kinds
      to the startup line.
    - **A.2.2 Easy Zig build interface and portable CPU tiers (`base`, `sse42`, `avx2`, `pext`, `avx512`, `arm64`) — `I2`, CLOSED 2026-12-04.**
      Replaced `-Dnative`/`-Dportable`/`-Dprofile` with `-Dtier` (default `auto`
      picking host's best portable tier, never `-mcpu=native`), gated PEXT via
      `tier_options` so `avx2` (`x86_64_v3` minus PEXT) emits zero `pext`/`pdep`
      instructions while `pext`/`avx512` enable hardware PEXT, and verified ISA
      boundaries and exact `bench 6` (`355,879`) across all x86-64 tiers.
    - **A.2.3 LLVM LTO, pure-Zig PGO investigation, 64-byte alignment, and `code_compare.py` — `R2`, CLOSED 2026-12-04.**
      Enabled explicit `-fllvm` single-ZCU unoptimized bitcode
      (`--verbose-llvm-bc`, avoiding `-femit-llvm-bc` double-opt miscompile and
      Zig `0.17.1`'s `windows-gnu` `-flto` + `-lc` linker defect), 64-byte
      function alignment (`-mllvm -align-all-functions=6`) in `ReleaseFast`,
      deterministic `-Dpgo=true` bitcode PGO (`tools/pgo_driver.py`, measured
      `+17.49%` median `bench 13` NPS over aligned plain `pext`: `2,512,057` vs
      `2,138,120` NPS across 3 interleaved cycles on non-idle host — decisive
      adoption for releases and universal builds), and ported
      `tools/diag/code_compare.py`.
    - **A.2.4 Upgrade CI and tag-driven release workflow (5 platforms, `ci-ok`, `release-ok`, `documents`, `verify_isa`, unpack-verify) — `I1`, CLOSED 2026-12-04.**
      Added `-Dstatic=true` (static musl CRT on Linux with zero `PT_INTERP`)
      and pinned macOS `11.0` `minos` in `build.zig`/`artifact.zig`,
      implemented `tools/diag/verify_isa.py` (all 5 x86-64 tiers + ARM64) and
      `tools/ci/package_release.py` (`manta-X.Y.Z-<os>-<arch>.{zip,tar.gz}`
      pack/unpack/bundle checks), upgraded `ci.yml` (`documents`, `quality`
      with `-Dtune=true` + 5-tier `verify_isa`, 5-platform `native`,
      `bench-agreement`, `ci-ok`) and `release.yml` (unpack-then-verify ISA,
      static CRT/`minos`, `release_smoke`, `collect`, `publish`, `release-ok`).
- **A.3 Universal x86-64 binary — `I2`, CLOSED 2026-12-04.**
  Shipped one fast x86-64 release binary per OS carrying all four PGO tiers at
  single-tier `pext` parity (`-0.37%` median / `-0.23% ± 1.23%` paired mean).
    - **A.3.1 Multi-tier Zig universal build, symbol isolation, and baseline `universal/dispatch.zig` — `I2`, CLOSED 2026-12-04.**
      Implemented baseline x86-64 CPUID/XGETBV dispatcher
      (`universal/dispatch.zig` with AMD `0x15`/`0x17` slow-PEXT guard,
      `MANTA_ISA` override/refusal, and `c_envp` forwarding), post-PGO
      assembly isolation (`tools/universal_driver.py` redirecting tier code
      into 64-byte-aligned `.mt_base`/`.mt_sse4`/`.mt_avx2`/`.mt_pext`
      sections, renaming `main` to `manta_<tier>_main`, adding tier-local
      vectorized `universal/tier_memops.c` for `memcpy`/`memset`/`memmove`,
      rejecting unexpected globals/initializers/Fathom definitions), and
      `-Dtier=universal` (`[-Dpgo=true]`, `[-Dstatic=true]`) in `build.zig`
      and `artifact.zig`.
    - **A.3.2 ISA contract verification, Intel SDE selection test in CI, and pooled-NPS parity gate — `V`, CLOSED 2026-12-04.**
      Extended `tools/diag/verify_isa.py --tier universal` (per-section ISA
      isolation, `cpuid`/`xgetbv`, 64-byte alignment, single Fathom), added
      `tools/diag/check_universal.py` and wired Intel SDE `select` (`p4p`
      through `adl` + `snb` forced-`pext` refusal) into `release.yml`, and
      passed the idle-5950X 5-cycle pinned ABBA `bench 13` parity gate vs
      single-tier `pext` PGO (`2,440,150` vs `2,449,134` median NPS, `-0.37%`
      median / `-0.23% ± 1.23%` paired mean at exact `40,577,257` nodes after
      moving `memcpy`/`memset`/`memmove` into each tier's `.mt_<tier>`).
- **A.4 Measurement harnesses, SPSA, NPS pools, profiler, and diagnostic instruments — `I1`, CLOSED 2026-12-04.**
  Stood up Colosseum `0.5.0`, Rule 7c SPSA, two-step pooled NPS, inline-attributing
  user-mode profiling, `bench 13` fingerprint migration, and fixed-node/conversion
  diagnostic meters in portable stdlib Python (adapted from Rarog and Basilisk).
    - **A.4.1 Adopt pinned Colosseum CLI (`0.5.0`) in Python (`colosseum.py`) with shared guards and fastchess/weather-factory backup — `I1`, CLOSED 2026-12-04.**
      Pinned `colosseum-cli 0.5.0` (`tools/colosseum/colosseum.pin.json` +
      zero-adjudication TOML profiles), added `tools/harness_common.py`,
      `tools/colosseum.py`, `tools/setup_tools.py`, and
      `tools/diag/colosseum_recount.py`, verified live `--dry-run` + negative
      option guard on Windows x64, and recorded maintainer waiver of the
      30,000-game null calibration (already calibrated on this 5950X host in Rarog).
    - **A.4.2 Rule 7c single-run SPSA pipeline and gradient-z checkpoint reader — `I1`, CLOSED 2026-12-04.**
      Adapted `tools/spsa_config_to_colosseum.py`, `tools/spsa_read.py` (exact
      ChaCha12 sign replay), pure-stdlib `tools/spsa_theta_audit.py`, and
      `tools/spsa_convergence_model.py` from Rarog, and added zero-game
      5-coordinate curvature sweep tooling (`tools/spsa_curvature_sweep.py`).
    - **A.4.3 Two-step NPS reads (`bench 13` + 200-position game cohort) and inline-attributing profiler — `I1`, CLOSED 2026-12-04.**
      Verified empirically that independent Zig `-Dpgo=true` builds produce
      distinct `.profdata` and 5 differing instruction chunks (`code_compare.py`),
      confirming multi-build PGO pooling is required; added `tools/nps_build_pool.py`,
      `tools/nps_read.py`, `tools/nps_positions.py` + frozen 200-position
      `tools/nps_positions_v1.jsonl`, and pure-Python user-mode RIP profiler
      `tools/profile.py` + `tools/diag/profile_regions.py` + `profile_regions.json`
      (verified live on Manta: 82.5% inline chains, 0.00% unresolved, `--no-inlines` refusal).
    - **A.4.4 `bench 13` fingerprint migration, rate probes, WAC/STS/canary runner, and cross-engine meters — `I1`, CLOSED 2026-12-04.**
      Migrated authoritative fingerprint from `bench 6` (`355,879`) to 40-position
      `bench 13` (`40,577,257` nodes, EBF `2.832`) across `src/engine/bench.zig`,
      `tests/bench_qualification.zig`, `tools/ci/release_{smoke,check}.py`,
      `tools/diag/check_universal.py`, `tools/build_test.ps1`, and CI/release
      workflows; added pure-stdlib `tools/diag/conversion_audit.py`,
      `tools/diag/suite_runner.py` (native `colosseum-cli suite` + `canary_v1.epd`),
      and `tools/diag/bench_meters.py`.
- **A.5 Board, move generation, and SEE rework — `R3`, CLOSED 2026-12-06.**
  Eliminate the `0.638` board/SEE deficit so board speed never bottlenecks
  search or HCE.
    - **A.5.1 Board/movegen/SEE audit and real-search replay benchmark vs Stockfish, Basilisk, Rarog, and Pawnocchio — `R3`, CLOSED 2026-12-05.**
      Profiled `bench 13` (`26.91%` `src/chess/` self share), shipped
      `cross-engine-board-v3` (`tools/board_micro.zig`, `board_micro_run.py`)
      and live-wire-verified `bench 13` replay (`223.3M` records, `80.68 ns/node`
      board cost: `SEE +29.50`, `gen +27.91`, `make/unmake 15.76`), refuted
      eager pin/checksq caching (`38.8%` no-gen / `91.8%` unused `checking_squares`),
      found the `Hce.see_values.king = 0` LVA-sort defect, and wrote
      [a5_1_board_movegen_see_audit.md](../analysis/a5_1_board_movegen_see_audit.md)
      with `READY_FOR_IMPLEMENTATION` handoffs for `A.5.2` and `A.5.3`.
    - **A.5.2 Rebuild board state, lazy pin/check cache, Cuckoo repetition, and guarded PEXT vs PDEP — `I2`, CLOSED 2026-12-06.**
      Rebuilt `PositionState` (`72 B`), dropped dead `minor_key`/`non_pawn_key`/`MoveDelta`
      and eager repetition scan, added lazy `pinned`/`check_info` cache and
      comptime `cuckoo.zig` (`upcomingRepetition`). Verified exact `bench 13`
      (`40,577,257`), `223.3M`-record `bench13.trace --verify` PASS, idle
      5950X replay `-21.0%` `none` / `-10.0%` `gen` (`-4.30 ns/node`),
      `make_unmake` `17.20 -> 15.09 ns/op` (`-12.3%`, beating SF19/SF HCE/Basilisk
      in 7-engine `cross-engine-board-v3`), and retained plain `u64` PEXT after
      compressed `u16` PEXT+PDEP measured `+0.08%` (`NO_CHANGE`, `95% CI -0.59%..+0.75%`)
      on the 200-position game cohort despite `-1.26%` on isolated trace replay.
    - **A.5.3 Fast pin-aware SEE, ray-guarded `isLegal`, staged legal movegen, and `givesCheck` — `I2`, CLOSED 2026-12-06.**
      Rewrote SEE (`src/chess/see.zig`: fixed `.king = 0` LVA sort defect and
      unguarded ReleaseFast `std.debug.assert(isLegal)` call, imported 192
      `tests/data/see_v1.tsv` fixtures passing for `king = 20000` and `king = 0`),
      ray-guarded `isLegal` + zero-PEXT `isPseudoLegal`/`givesDirectCheck`,
      branch-split staged movegen, and added full `givesCheck` (`checking = 657`,
      `14,085/14,085` oracle match). Idle 5950X 7-engine `cross-engine-board-v3`:
      `see_captures` `30.70 -> 10.25 ns/op` (`3.00×`, #1 pin-aware legal SEE,
      beating Basilisk `10.47`, Pawnocchio `12.14`, Rarog `13.89`), `see_quiets`
      `33.79 -> 15.17 ns/op` (`2.23×`, #1 overall), `table_move_test` `6.95 -> 4.43`
      (`1.57×`, beating Basilisk `4.87`), `gives_check` `2.83 ns/op` (beating SF19
      `3.44`, SF HCE `3.22`, Basilisk `6.56`, Rarog `8.01`). Idle 3-way
      `bench13.trace` replay (`9af05ca -> A.5.2 -> A.5.3`): `see` marginal board
      cost `28.81 -> 9.22 ns/node` (`3.12×`), total `all` board cost
      `78.46 -> 57.53 ns/node` (`-20.93 ns/node`, `-26.7%`). Passed lint, fuzz,
      all 19 Debug test roots + 27 UCI cases, and 200-pos depth-3 differential
      perft vs Stockfish (`4,766,391` leaves); `bench 13 = 16,195,477` (EBF `2.807`)
      awaits `A.5.4` Case-3 SPRT re-baseline.
    - **A.5.4 Full correctness/fuzz/perft/41-SEE-fixture verification and pooled-NPS gate — `V`, CLOSED 2026-12-06.**
      Passed `1,000`-position depth-3 differential perft vs Stockfish (`24,908,218`
      leaves), `zig build fuzz`, `192/192` `tests/data/see_v1.tsv` fixtures,
      Case-3 `[-5, 5]` SPRT ([MAN-B01](experiments/MAN-B01.md): `H1` after
      `3,612` games, `+6.83 ± 7.76` Elo / `+9.97 ± 11.33` nElo, `LLR +2.98`, `0`
      faults, PGN recount exact), and 4-build PGO `pext` pooled-NPS gate on the
      frozen 200-position game cohort (`1,706,942 -> 1,757,058 NPS`, **`+2.94%`**,
      `95% CI +2.64%..+3.23%`, `accepted by step 1`). Re-baselined `bench 13` to
      `16,195,477` (EBF `2.807`) across `tests/bench_qualification.zig`,
      `docs/rules/engine.md`, `docs/DESIGN.md`, `docs/PLAN.md`, and `README.md`.
- **A.6 UCI protocol robustness, lifecycle hardening, and Phase A baselines — `I2`.**
  Fix open protocol/tablebase bugs, add essential search/analysis options, and
  record clean 5950X baselines.
    - **A.6.1 Fix `Syzygy50MoveRule`, negative clock clamp, `MultiPV`, `UCI_ShowWDL` plumbing, and 0-alloc guard — `I2` — CLOSED 2026-12-06.**
      Wired `limits.tablebase_use_rule_fifty` into `syzygy.Handle.probeRootMoves`
      (both DTZ and WDL Fathom calls, preserving `tb_score` on `RankedRootMove`),
      clamped negative `wtime`/`btime`/`winc`/`binc` values to `0` while keeping
      non-clock limits strictly positive, implemented outlined `MultiPV` (`1..256`)
      with pre-allocated worker scratch and score-sorted distinct legal lines
      (bypassing root TB filtering when `MultiPV > 1`), added Stockfish-form
      material-dependent cubic `UCI_ShowWDL` plumbing (`src/score.zig`) with
      provisional pre-`D.5.2` classical defaults, and added 1T & 4T zero-allocation
      per-node guard tests (`tests/search_substrate.zig`) plus real-Fathom rule-50
      and UCI transcript coverage. Qualified across `Debug`, `ReleaseSafe`, and
      `ReleaseFast` (including local Syzygy 3-4-5-6 tables) at exact `bench 13` =
      `16,195,477` (EBF `2.807`).
    - **A.6.2 Measure 5950X baselines (pooled NPS, 1T/4T pool vs SF16 HCE/Rarog/Basilisk/targets, deficit meters) — `V` — CLOSED 2026-12-07.**
      Recorded clean 5950X pre-Phase-B/C anchors across `MAN-A01`, `MAN-A02`,
      and `MAN-A03` (`5,400` zero-adjudication games, `0` Manta faults, `0` time
      losses): 4-build pooled PGO `pext` NPS `1,875,320` on the 200-position
      game cohort (`+2.79%`, `95% CI +2.39%..+3.19%` vs pre-`A.5` `9af05ca`, `0`
      disturbed cycles) and `2,075,723` on `bench 13` (`2.01×` faster
      time-to-depth); HCE `5.128M eval/s`; `canary_v1` `15/16` (`93.8%`).
      1T 7-engine pool (`MAN-A01`, `3+0.03`, `1.59M` NPS, `11.14` non-mate
      depth): `1.03%` clean (`6-45-2720`, `2/8` conversion throws; `Rybka-4.1`
      had `29` setup timeouts at 14 slots, `3.1%` / `-598` Elo over `371` clean
      games; `-619` vs `Fritz-16`, `-822` vs `Houdini-3`, `-1040` vs
      `Critter-1.6a`/`Rarog-2.8.0`, `-1161` vs `Basilisk-1.11.0`, `0-0-400` vs
      `SF16-HCE`). Sibling-free 4T 7-engine pool (`MAN-A02`, `3+0.03`, `6.40M`
      NPS = `4.03×` 1T, `12.49` depth, `0` faults): `4.39%` (`23-77-1300`,
      `5.69%` vs 4 classical targets, `7/30 = 23.3%` conversion throws; `-463`
      vs `Rybka-4.1`/`Fritz-16`, `-470` vs `Basilisk-1.11.0`, `-494` vs
      `Critter-1.6a`, `-541` vs `Houdini-3`, `-798` vs `SF16-HCE`, `-849` vs
      `Rarog-2.8.0`). Fixed-node `50k` deficit (`MAN-A03`, `0` faults, PGN
      recounts exact): `-676` Elo / `-4.72` plies vs `SF16-HCE`, `-646` / `-2.67`
      plies vs `Rarog-2.8.0`, and `-507` / `-3.39` plies vs `Basilisk-1.11.0`
      (confirming per-node search tree + HCE accounts for `> 80%` of the Stage 1
      gap).
    - **A.6.3 Optional consolidation cut (`1.3.0`) and Phase A closing sweep — `M`.**
      Cut `1.3.0` if warranted by Phase A board/build gains, then close Phase A
      with `phase_sweep.py` and `docs/HISTORY.md` record.

## Phase B — HCE structural rebuild and speed (donor seeds, zero Texel)

Rebuild Manta's classical evaluator structure whole in `sf_11` (`9587eeeb`) form
at exact parity with donor seed weights (zero Texel fitting yet) and eliminate
evaluation throughput bottlenecks before Phase C fits the search.

- **B.0 HCE structural rebuild investigation and `sf_11` (`9587eeeb`) parity handoff — `R3`.**
  Measure same-search HCE deficit vs `sf_11` and `sf_16`, audit `sf_11` tables
  and lazy-eval contract, design `PawnEntry` (keyed by pawn hash, king square,
  and castling rights) and feature-vector schema v2 so Phase D's relational HCE
  terms plug in cleanly without cache redesign, and specify the 10k+ FEN parity
  suite.
- **B.1 Whole HCE rebuild in `sf_11` (`9587eeeb`) form at exact integer parity — `I2`.**
  Port the complete donor classical evaluation as one dependency-complete unit
  using donor seeds so Search can tune directly on Stockfish's classical scale.
    - **B.1.1 Port full `sf_11` HCE behind switch to exact integer parity across 10k+ positions — `I2`.**
      Match every donor family term and trace field to zero discrepancy against
      `9587eeeb` while keeping Manta's endgame safety guards.
    - **B.1.2 Independent review, output-scale check, and seed-value gate — `V`.**
      `R2` review, check output-scale shift vs `MAN-E19`, gate wide SPRT, retire
      legacy `MAN-E19`, and keep donor seeds unreleased/disclosed until Phase D
      replaces all donor weights via own-data fitting.
- **B.2 Evaluation throughput and Zig/SIMD speed pass — `R3`.**
  Close evaluation and whole-node throughput against Stockfish 16 HCE and Basilisk.
    - **B.2.1 Profile rebuilt eval and whole node vs Stockfish 16 HCE, Basilisk, and Rarog — `R3`.**
      Decompose ns/node gap on game cohorts and rank exact speedups.
    - **B.2.2 Incremental material/PST, large pawn+material caches, single-pass blockers, early exit, targeted SIMD — `I2`.**
      Maintain incremental material/PST/phase in board if net-positive, enlarge
      pawn/king-shelter caches (with explicit pawn/king/castling validity ready
      for Phase D relational pawn and king-pawn tables), add material hash, and
      apply `@Vector` SIMD where faster.
    - **B.2.3 Pooled and loaded-cohort NPS read and exact-parity gate — `V`.**
      Verify exact `bench 13` / eval parity and pass pooled NPS + SPRT gate.
- **B.3 Phase B checkpoint and closing sweep — `M`.**
  Freeze `sf_11` HCE structure and speed for Phase C search rebuild, record
  Phase B checkpoint, and close with `phase_sweep.py`.

## Phase C — Search programme (rebuilt HCE frozen)

Rebuild the search whole in `sf_19` shape with a lean quiet move-ordering
stage directly on top of the frozen Phase B `sf_11` HCE, avoiding wasted tuning
on the retired `MAN-E19` evaluator.

- **C.0 Search programme investigation, deficit decomposition, and scale conversion — `R3`.**
  Run matched ablation against Stockfish search on the Phase B HCE, compute the
  three-column seed table (`sf_19`, `9587eeeb`, Manta), audit how Basilisk,
  Rarog, and Stockfish count search nodes vs Manta so we can align node-counting
  semantics in `C.1`, establish a per-node cost (`ns/node`) and NPS budget vs
  Stockfish 16 HCE (avoiding Basilisk's high per-node cost / lower NPS gap), and
  design the search clusters.
- **C.1 Search modularization, fast TT rebuild, and hot-path defect removal — `I2`.**
  Split `baseline.zig` cleanly (`root`, `worker`, `picker`, `history`, `tt`),
  adopt the Basilisk/Rarog/Stockfish node-counting convention audited in `C.0`
  (re-baselining `bench` comparability once), rebuild `tt.zig` (power-of-2/fast-range
  indexing, prefetch across `makeMove`, lock-free low-overhead probes, full-range
  `static_eval`, parallel clear), fix stand-pat order and double SEE
  (`baseline.zig:3362,3387`) in qsearch, replace the `6.01M` (`15.4%`) fake
  `makeMove` pairs (`baseline.zig:2045,3391`) with `givesCheck`, cut search-frame
  `memcpy`/`__chkstk_ms` overhead (`6.02%` of `bench 13`), and amortize node
  stop checks. Track per-node cost (`ns/node`) and pooled NPS vs Stockfish 16 HCE
  across every subsequent Phase C cluster (`C.2`–`C.5`) alongside Elo and EBF.
- **C.2 Cluster 1: Selectivity core, Stockfish 19 histories, and lean quiet stage — `R3`.**
  Adopt templated `Root`/`PV`/`NonPV` PVS, TT-adjusted eval, raw miss-store,
  correction histories, Stockfish history suite, lean `O(1)` quiet picker,
  move-loop pruning, 1024th LMR, RFP, razoring, and hindsight reductions.
    - **C.2.1 Design and implement selectivity core, correction histories, and fast quiet stage — `I2`.**
      Implement behind cluster switch with exact `bench 13` OFF parity and
      lean quiet-scoring fast paths avoiding full-sort waste.
    - **C.2.2 Independent review, diagnostics, curvature sweep, Rule 7c SPSA, and gate — `V`.**
      `R2` review, fixed-node tree/tactical screens, curvature sweep, Rule 7c
      fit, and `[0,10]` final-PGO SPRT.
- **C.3 Cluster 2: Null move, ProbCut, singular extensions, IIR, and Cuckoo repetition — `R3`.**
  Adopt cut-node NMP with verification, ProbCut, graded singular extensions
  (double/triple/negative/multi-cut), IIR, and Cuckoo upcoming repetition.
    - **C.3.1 Implement pruning, extensions, and upcoming-repetition cluster — `I2`.**
      Implement behind cluster switch preserving mate/TB/draw invariants.
    - **C.3.2 Independent review, diagnostics, curvature sweep, Rule 7c SPSA, and gate — `V`.**
      `R2` review, diagnostics, curvature sweep, Rule 7c fit, and `[0,3]` SPRT
      (plus LTC direction read).
- **C.4 Cluster 3: Donor quiescence, SEE integration, and root/aspiration — `R2`.**
  Adopt fail-soft quiescence with recapture/check exemption and mean/mean-square
  aspiration windows with root LMR and fail-high stop discipline.
    - **C.4.1 Implement fail-soft quiescence and mean/mean-square aspiration cluster — `I2`.**
      Implement behind cluster switch and verify tactical/endgame canaries.
    - **C.4.2 Diagnostics, curvature sweep, Rule 7c SPSA, and gate — `V`.**
      Diagnostics, curvature sweep, Rule 7c fit, and `[0,3]` SPRT.
- **C.5 Search audit, speed pass, joint search SPSA, and switch cleanup — `R2`.**
  Verify search-path perft, eliminate hot-path overhead, run a full joint fit
  across all live search coordinates, and strip retired cluster switches.
    - **C.5.1 Search-path perft, independent audit, and profile-driven search speed pass — `I2`.**
      Profile against Stockfish/Rarog/Basilisk, optimize hot per-node search paths,
      and qualify via pooled-PGO + cohort NPS reads.
    - **C.5.2 Joint search Rule 7c SPSA, cluster switch cleanup, and gate — `V`.**
      One joint Rule 7c SPSA over all active search coordinates, gate theta, and
      remove legacy search/cluster OFF arms.
- **C.6 Search checkpoint, deficit re-measurement, and Phase C closing sweep — `V`.**
  Freeze search for Phase D, re-measure search deficit and pool ratings (with
  optional disclosed `1.4.0` interim cut, otherwise cut `1.5.0` after Phase D
  replaces donor seeds), and close Phase C with `phase_sweep.py`.

## Phase D — HCE own-data refit loops, endgames, nonlinear SPSA, and WDL (search frozen)

Using Phase C's strong search to generate clean self-play labels, replace all
donor HCE seeds via iterative `k-phase` Texel refit cycles, fix endgame truth
and KBN-K conversion, tune nonlinear structure constants, and fit WDL/score
calibration.

- **D.0 Own-data fitting and endgame programme investigation — `R3`.**
  Audit Phase B HCE residuals and Phase C self-play label quality (TB win
  error rate, phase distribution, endgame occurrence) and design the D.1–D.5
  programme.
- **D.1 Texel fit pipeline, admissible static objective, and endgame truth bracket — `R3`.**
  Build a trap-free Texel pipeline before modifying any HCE weight.
    - **D.1.1 Upgrade played-score Texel tuner, float64 SVD rank check, contracts, and handbook — `I2`.**
      Model exact lazy checkpoint + endgame + rule-50 damping, exclude hard
      verdicts from K calibration, verify float64 full rank, and guard Adam travel.
    - **D.1.2 Validate `k-phase` / admissible objective against producer bias — `V`.**
      Confirm `k-phase` objective ranks `sf_11` above baseline on middlegame
      bands (avoiding self-play producer bias).
    - **D.1.3 Establish 3-budget (`21k`/`64k`/`190k`) endgame truth and conversion instruments — `I1`.**
      Deploy 2-of-3 budget veto bracket, occurrence counter, and conversion auditor.
- **D.2 Texel refit loop (Cycle 1): replace all donor seeds on strong-search own data — `V`.**
  Generate Manta's first strong-search own-game corpus and replace all `sf_11`
  donor linear weights with Manta's own fitted parameters.
    - **D.2.1 Generate stratified 1M-game unadjudicated corpus on Phase C head — `V`.**
      Produce train/validation/frozen-test splits with start-hash separation
      and verified rules-only game endings.
    - **D.2.2 Run `k-phase` linear refit, margin block if flagged, and gate — `V`.**
      Fit free linear terms, bake own-fitted tables (replacing donor seeds), run
      margin block if static/tree screens flag, and pass SPRT + `10+0.1` check.
- **D.3 Endgame truth, conversion, winnability, and KBN-K — `R3`.**
  Eliminate Syzygy truth defects and raise conversion in high-occurrence endings.
    - **D.3.1 Exhaustive Syzygy hard-verdict audit and occurrence-ranked endgame classification — `R3`.**
      Audit all 3–5/6-man endings for false wins/draws, promotion-closure leaks,
      and search-tree occurrence frequency.
    - **D.3.2 Fix KBN-K (issue #4), generic winnability/floored scaling, and top rook/minor/fortress endings — `I2`.**
      Repair KBN-K drive, apply `SCALE_FLOOR`-guarded scaling, and fix verified
      Group A/B rook and minor-piece endings.
    - **D.3.3 Occurrence-tiered endgame gate and closure — `V`.**
      Verify 2-of-3 truth bracket, conversion rate, and pass `[0,3]` SPRT.
- **D.4 Relational HCE forms and iterative Texel refit loops (Cycle 2+ to convergence) — `R3`.**
  Expand the classical evaluation beyond single-piece tables with interpretable
  relational forms fitted strictly on own-game results, and capture progressive
  own-data Texel Elo gains until data and weights converge.
    - **D.4.1 Second own-data refit cycle on unchanged forms — `V`.**
      Regenerate corpus on the stronger post-`D.2`/`D.3` head, run registered
      `k-phase` refit on a fresh untouched test split, and gate (this corpus
      also doubles the training rows for `D.4.4`).
    - **D.4.2 Relational HCE forms: design, classical boundary, and zero-game screen — `R3`.**
      Design and register interpretable relational families: (1) material-sloped
      tempo beside flat tempo, (2) own and own-vs-enemy pawn-to-pawn pairs by
      file distance and both ranks (`PawnEntry.score`), (3) king-to-pawn
      file/rank offsets and king-wing pawn pairs (`PawnEntry.king_safety`),
      (4) queen-on/off split mobility tables, (5) king-wing piece placement, and
      (6) material-regime PST corrections (queens on/off, piece count). Strict
      classical boundary: human-named chess relations only (no king-square or
      king-zone PSTs, no network-derived indices/groupings, no external
      evaluation labels — own unadjudicated game results only, with
      validation-selected L2 zero prior, minimum cell counts, game-bootstrap
      held-out screen, and per-family NPS cost priced before code). Closes
      `NO_CHANGE` (dropping `D.4.3`–`D.4.4`) if no family clears the screen.
    - **D.4.3 Relational HCE forms: implement admitted families behind switch — `I2`.**
      Build admitted families on feature-vector schema v2 behind one build
      switch with exact `bench 13` OFF parity and tested `PawnEntry` cache
      validity (`pawns`, `king_sq`, `castling_rights`).
    - **D.4.4 Relational HCE forms: fit, NPS cost check, and gate — `V`.**
      Fit admitted families jointly with the full surface on the combined `D.2`
      and `D.4.1` own-game corpora, price NPS cost before games, and gate
      against `D.4.1`'s head (`3+0.03`, `10+0.1`, and Syzygy endgame audit);
      keep switch off on H0.
    - **D.4.5 Further own-data refit cycles to convergence — `V`.**
      Continue registered datagen -> `k-phase` refit -> gate cycles from the
      accepted head while H1 passes, stopping at the first no-gain/failed cycle
      or convergence to the same attractor.
- **D.5 Nonlinear HCE SPSA and Stockfish-form WDL/score calibration — `R2`.**
  Optimize nonlinear structure constants on the final `D.4` HCE surface and
  align UCI score reporting.
    - **D.5.1 Nonlinear HCE SPSA (phase limits, lazy thresholds, king danger, complexity/scale) — `V`.**
      Tune nonlinear structure/king-danger/lazy parameters via Rule 7c SPSA and gate.
    - **D.5.2 Fit Stockfish-form `UCI_ShowWDL` and `+100 cp = 50% win` score normalization — `I1`.**
      Fit `a(m)`/`b(m)` WDL cubics over material on own games and calibrate UCI scores.
- **D.6 Evaluation freeze, checkpoint, release `1.5.0`, and Phase D closing sweep — `V`.**
  Measure eval gap, pool ratings, and SF16 HCE head-to-head; freeze HCE; release
  `1.5.0`; sweep Phase D.

## Phase E — Clock, Lazy SMP, tablebases, and lifecycle robustness

Optimize time allocation, multi-thread scaling, tablebase policy, and long-run
stability before the final push for #1 HCE.

- **E.1 Time management audit, phase 18–24 clock allocation, and external-engine fit — `R2`.**
  Audit clock behavior against `sf_19` (cumulative root-move effort, behind-on-clock
  cut, `increaseDepth`, preserve front-loaded `movestogo`), tune vs external engines
  at `3+0.03` and `10+0.1`, and verify zero forfeits at 1T and 4T.
- **E.2 Lazy SMP scaling (4T/8T), shared histories, LargePages, and TT coherence — `R2`.**
  Measure TTD and sibling-free 4T/8T scaling vs Stockfish 18, Rarog, and Basilisk;
  share correction/pawn/continuation tables where NPS-justified; add LargePages and
  evaluate TT publication coherence under 16B XOR/packed slots.
- **E.3 Tablebase policy, Syzygy probe placement, and Fathom vs Pyrrhic/Stockfish audit — `R2`.**
  Optimize interior/root probe depth, limits, WDL/DTZ alignment with `D.3`
  recognizers, and evaluate Fathom vs Pawnocchio's Pyrrhic / Stockfish `tbprobe`.
- **E.4 Cross-platform UCI/lifecycle stress hardening and Phase E closing sweep — `I2`.**
  Fix any Windows/Linux/macOS pipe, ponder, stop, OOM-Hash, or TSan/ThreadSanitizer
  races, verify release suites, and sweep Phase E.

## Phase F — Classical frontier: World #1 HCE gate and release

Close any remaining gap to Stockfish 16 HCE, Rarog, and Basilisk, prove #1
HCE-only standing at STC, LTC, 1T, and 4T, and ship the milestone classical release.

- **F.1 Frontier gap decomposition vs Stockfish 16 HCE, Rarog, and Basilisk (equal-time and equal-node) — `R3`.**
  Run direct equal-time and equal-node matches plus inline-attributed cohort
  profiling against live Stockfish 16 HCE, Rarog, and Basilisk heads to pinpoint
  every remaining Elo of search, eval, clock, or NPS gap.
- **F.2 Search-side mechanism pricing and whole-node throughput pass on loaded cohorts — `R3`.**
  Price expensive search-side tables/contexts on the clock under the final HCE,
  strip net-negative bookkeeping, and close node-rate parity against SF16 HCE.
- **F.3 Residual-driven classical improvements beyond the donor and closing joint SPSA fit — `R3`.**
  Test targeted classical terms/search ideas targeting measured residual bands
  against SF16 HCE/Rarog/Basilisk, then run closing Rule 7c joint search SPSA
  (plus re-test co-adapted eval/search margin interaction).
- **F.4 World #1 HCE target gate (beat SF16 HCE at STC/LTC, #1 vs Rarog/Basilisk/pool at 1T and 4T) — `V`.**
  Verify statistically positive H2H vs Stockfish 16 HCE at `3+0.03` and `10+0.1`,
  #1 in the HCE frontier field against Rarog and Basilisk, and ≥50% at 1T & 4T
  against Critter 1.6a, Houdini 3, Rybka 4.1, and Fritz 16.
- **F.5 Classical #1 release (`1.6.0`), originality audit, CCRL submission, and Phase F closing sweep — `M`.**
  Run originality/licence scan, cut `1.6.0`, lock it as the classical reference
  for Phase G, submit to public rating lists, and sweep Phase F.

## Phase G — NNUE (own data only)

Open only after Phase F succeeds. Train original NNUE networks exclusively on
Manta's own self-play games, keeping the `1.6.0` classical evaluator as fallback
until NNUE surpasses it cleanly.

- **G.0 NNUE investigation: board events, accumulator, trainer (`net_trainer` vs Bullet), data contract, first architecture — `R3`.**
  Decide accumulator ownership, trainer contract, quantized file format,
  viriformat/skip-in-loader datagen pipeline, and baseline perspective net
  (≥ `768×1024`).
- **G.1 Behaviour-neutral board events and accumulator scaffolding (zero HCE NPS cost) — `I2`.**
  Record dirty piece/square updates cleanly at make sites without bloating `PositionState`
  or slowing HCE; verify exact `bench 13` and pooled NPS parity.
- **G.2 Scalar NNUE integration, quantized format contract, integer-exact conformance, and HCE fallback — `I2`.**
  Implement exact integer scalar inference matching trainer reference on random
  perturbed weights before training any production network.
- **G.3 Trainer hardening on pilot slice and learning curve sizing G.4 — `I2`.**
  Validate deterministic training pipeline on pilot data and measure scaling curve
  to size G.4's corpus.
- **G.4 Unadjudicated own-game data generation at scale — `V`.**
  Generate stratified own-game training/val/test corpus with piece-count shaping,
  soft filtering, and manifest hashes.
    - **G.4.1 Optional classical HCE refit on deep search-visited G.4 data — `V`.**
      Test refitting frozen `1.6.0` HCE on deep search-visited G.4 labels and ship
      a classical patch if H1 passes.
- **G.5 Incremental accumulator updates, Zig SIMD backends (`avx2`/`avx512`/`vnni`/`neon`/`dotprod`), and extended universal binary — `I2`.**
  Add incremental/finny-table accumulator refresh, Pawnocchio-inspired `@Vector`
  SIMD backends with exact scalar parity, and extend the universal binary with
  `avx512`/`avx512vnni` (and ARM64 `dotprod`/`i8mm`) tiers.
- **G.6 Baseline nets at `20+0.2`+ and search/WDL re-fit on the network — `V`.**
  Evaluate baseline nets against a fixed anchor on sibling-free slots, then re-fit
  search margins, correction scales, and `UCI_ShowWDL` for NNUE.
- **G.7 Architecture ladder: output buckets, king buckets, threat/relation inputs (one axis at a time) — `R3`.**
  Explore king buckets/mirroring, output buckets, dual/L1/L2 widths, and Pawnocchio/SF-style
  threat or pair features one validated axis at a time.
- **G.8 Data frontier: on-policy refresh, deduplication, and hard-position mining — `V`.**
  Refresh training data with strongest Manta NNUE generations until gains saturate.
- **G.9 NNUE release `2.0.0` (beat Phase F classical #1 release at STC, LTC, and 4T) — `M`.**
  Qualify across full platform matrix, run originality checks, and release `2.0.0`.
- **G.10 CCRL Top-100 gate — `V`.**
  Submit `2.0.0` to CCRL 40/15 and Blitz and verify Top-100 standing.

## Phase H — High-thread scaling, NUMA, platforms, and CCRL Top 50

Scale memory placement, thread synchronization, platform coverage, and network
capacity toward CCRL Top 50.

- **H.1 High-thread (8/16/32T) and NUMA placement (per-node nets/histories, large pages, affinity) — `R2`.**
  Adopt first-touch `PerNode(T)` NUMA allocation (`numa.zig` pattern), large pages,
  and thread-count-aware history/TT scaling at 8/16/32T.
- **H.2 Platform and product: Chess960 on demand and distributed testing — `I1`.**
  Add `UCI_Chess960` (and FRC perft/UCI tests) and optional distributed runner
  support across the supported platform matrix.
- **H.3 Frontier scaling (larger nets, data scaling, LTC search fit) and CCRL Top-50 gate — `R3`.**
  Scale network capacity and data volume, run an LTC search fit for deep trees,
  and qualify for CCRL Top 50.

## Phase I — Post-NNUE refinements

Triage and test small (≤5 Elo) refinements only after major NNUE and scaling
gains land.

- **I.1 Refinement backlog triage on the network head — `R2`.**
  Re-rank deferred search, clock, and board micro-optimizations against the live
  NNUE head and latest Stockfish `master`.
- **I.2 Search refinements, one at a time — `R2`.**
  Gate small search candidates individually at `[0,3]` without early-stopping lean.
- **I.3 Time-management refinements at LTC against external engines — `R2`.**
  Run cell-by-cell loss analysis on network games and test surprise, defense-window,
  and behind-on-clock refinements at `10+0.1`+.
- **I.4 Identical-tree throughput on the network head — `R2`.**
  Profile the NNUE head and capture ≥0.5% identical-tree speedups via pooled NPS.
- **I.5 High-thread shared search tables and equal-refit donor-form re-reads — `R2`.**
  Test shared continuation/pawn histories at ≥8T and both-arm-refitted donor
  departures.

## 3. Measurement protocols

| Meter | Protocol | Owner |
|---|---|---|
| Deterministic fingerprint | `bench 13` (`16,195,477` nodes / EBF `2.807`, 40 FENs); verified across all OS/arch targets and universal tiers | `A.4.4`, `A.5.4`, CI, `release.yml` |
| Pooled NPS & cohort speed | `tools/nps_read.py` (2-step interleaved `bench 13` + 200-pos game cohort, idle host; `colosseum-cli nps` once `0.6.0`+ ships) | `A.4.3`, `A.5.4`, `B.2.3`, `C.5.1`, `F.2`, `I.4` |
| Cluster acceptance | Colosseum registered final-PGO SPRT (`[0,3]` default, `[0,10]` wide, `[-1.75,0.25]` removal, `[-5,5]` shared repair), zero adjudication | Every behavioral cluster |
| Search & Eval deficits | Matched equal-time / equal-node oracle runs against classical & modern Stockfish, plus direct H2H vs Rarog & Basilisk | `A.6.2`, `B.0`, `C.0`, `C.6`, `D.0`, `D.6`, `F.1` |
| Classical #1 & target gate | Fixed Colosseum pool (`3+0.03` & `10+0.1`, ≥400g/pair, 1T & sibling-free 4T) vs SF16 HCE, Rarog, Basilisk, Critter 1.6a, Houdini 3, Rybka 4.1, Fritz 16 | `F.4` |
| Endgame & conversion | 3-budget (`21k`/`64k`/`190k`) 2-of-3 truth bracket, `conversion_audit.py` on pool PGNs | `D.1.3`, `D.3.3` |

## 4. Release and versioning rules

- Trunk `master` stays on `X.Y.Z-dev` between releases (bumped in the first
  commit after a release) and `X.Y.Z` on release PRs.
- Classical milestone releases advance minor versions (`1.3.0`–`1.6.0`); **`2.0.0`**
  is reserved for the first NNUE release (`G.9`).
- A release is cut only by pushing a `vX.Y.Z` tag on `master` (or descending
  from `vX.Y.0` for patch releases); `.github/workflows/release.yml` validates
  version/changelog/fingerprint parity, builds all assets, runs `verify_isa` +
  Intel SDE + unpacked `bench` checks, and publishes with notes extracted from
  `CHANGELOG.md`.

## 5. Documentation ownership

Target structure established in Phase `A.1`:

| File | Purpose |
|---|---|
| `AGENTS.md`, `docs/rules/` | Single agent-agnostic core (≤18 KB, ≤200 lines) + 6 triggered modules + model mapping |
| `GUIDE.md` | Maintainer's generated status board only (`tools/diag/guide_board.py`) |
| `docs/PLAN.md` | Forward roadmap, operating rules, register, checkpoint, holds, protocols, prompts |
| `docs/PROCESS.md` | Research/registration templates, donor boundary, harness/SPSA/Texel/Zig-upgrade/release procedures |
| `docs/DESIGN.md` | Engine invariants contract, "Four Questions", measurement layers, performance assumptions |
| `docs/EXPERIMENTS.md`, `docs/experiments/` | Experiment index, retry map, frozen predictions, calibrations |
| `docs/HISTORY.md` | Completed phases/steps, `1.x`–`6.5.x` number map, sweep parent SHAs |
| `CHANGELOG.md`, `README.md` | Strictly user-facing release notes and usage/build documentation |
| `local/` | Single untracked root for raw runs, logs, binaries, donor patches, and swept closed-phase archives |

## 6. Working with the agents

### Reusable research prompt

> Investigate `<PLAN leaf>` as research, not implementation. Read `AGENTS.md`,
> triggered rules, `docs/PLAN.md`, `docs/EXPERIMENTS.md`, `docs/DESIGN.md`,
> `docs/HISTORY.md`, linked analyses, and relevant source; measured evidence outranks roadmap assumptions. Read
> Stockfish (primary) and Pawnocchio (secondary Zig structure; AGPL engines for
> ideas only, never code or constants) at named commits for mechanism,
> population, and interaction, never blind transcription. State the exact
> question, competing hypotheses, shared signals/interactions, Zig hot-path
> invariants, and cheapest discriminating test; freeze prediction, falsifier,
> and stop rule before exposure. Spawn concrete implementation/measurement
> sub-steps with capability classes if needed. Finish `READY_FOR_IMPLEMENTATION`,
> `MORE_RESEARCH`, or `NO_CHANGE` with supporting evidence.

### Reusable implementation prompt

> Implement `<PLAN leaf>` from its registered handoff. Treat the research
> decision, semantics, invariants, and experiment design as fixed. Write the
> mechanism in clean, idiomatic Zig 0.17.1+ with zero hot-path allocations or
> deprecated APIs. Use normal engineering judgment for builds, tests, and cheap
> qualification; do not broaden the mechanism, tune unrelated behavior, or pull
> forward later steps. If a premise proves false, preserve useful
> instrumentation, document the contradiction, and return the leaf to
> `RESEARCH`. Prepare but never start maintainer-owned long runs. Report
> outcome, verification, commit, separate findings, and next step opening with
> a one-line recommendation.
