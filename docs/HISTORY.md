# Manta history

> **THIS FILE IS HISTORY. It does not tell you what to do next.**
> Read [PLAN.md](PLAN.md) (`### Active workflow register` and `### Current checkpoint`)
> for active work and [GUIDE.md](../GUIDE.md) for the generated board view.

## 1. Retired numbering map (`0`–`11` -> `A`–`I`)

The retired `1.x` roadmap (`0`–`6.5` completed/paused and `7`–`11` planned) is
preserved verbatim in Git at `git show 986b658:PLAN.md` and
`git show 986b658:GUIDE.md`, and legacy `REQUIREMENTS.md` / `ARCHITECTURE.md`
monoliths are preserved at `git show 986b658:REQUIREMENTS.md` and
`git show 986b658:ARCHITECTURE.md` (and `4a067ad`).

| Retired v1 phase / step | Current roadmap | Notes |
|---|---|---|
| Phases `0`–`6` (`v1.0.0` baseline) | Completed (`v1.0.0`–`v1.2.2`) | Board, UCI, initial search/HCE, SMP, clock (`MAN-E19`, `MAN-S29`, `MAN-T05`, `MAN-R03`) |
| `6.5.1`–`6.5.3`, `6.5.7`–`6.5.10` | Completed in `v1.1.0`–`v1.2.2` | Live-history picker (`MAN-S30`), tactical qsearch (`MAN-S34`), mate windows (`MAN-S35`), selective core (`MAN-S36`), PV refusal (`MAN-S37`) |
| `6.5.4`–`6.5.6`, `6.5.14.4` (board/SEE) | `Phase A` (`A.5`) | Rebuilding board state, cached pins/checks, Cuckoo repetition, and pin-aware SEE |
| `6.5.11`–`6.5.14` (search/eval speed & fit) | `Phase B`–`Phase D` | Replaced ad-hoc v1 tuning with structural `sf_11` HCE (`B`), `sf_19` search clusters (`C`), and iterative own-data `k-phase` Texel fits (`D`) |
| `6.5.15` (pre-NNUE targets & pools) | `A.6.2`, `F.4` | Cross-engine baselines (`A.6.2`) and World #1 HCE target gate (`F.4`) |
| Phases `7`–`9` (NNUE runway, baseline, frontier) | `Phase G` (`G.0`–`G.10`) | Opened only after Stage 1 Classical #1 succeeds; own-data NNUE only (`2.0.0`) |
| Phase `10` (ISA dispatch, platforms, scaling, maturity) | `A.2`–`A.3`, `Phase E`, `Phase H` | CPU tiers/CI (`A.2`), universal x86-64 binary (`A.3`), TM/SMP/TB hardening (`E`), NUMA/high-thread/Chess960 (`H`) |
| Phase `11` (optional HCE fallback) | Retired | Stage 1 now completes Classical #1 (`Phases B–F`) before opening NNUE (`Phase G`) |

## 2. Manta `1.x` milestone summary (`2026-08-07` to `2026-12-04`)

| Release / Commit | Date | Key milestones & measured baseline |
|---|---|---|
| `3bfa837` (Plan init) | `2026-08-07` | Initialized Phases `0`–`11`, Clean Architecture graph, and requirement contracts |
| `v1.0.0` (`f00f754`) | `2026-09-04` | Complete UCI classical engine (`MAN-E19` HCE, `MAN-S29` search, `MAN-T05` clock, `MAN-R03` 4T SMP) |
| `v1.1.0` (`bff6d33`) | `2026-09-13` | `MAN-S30`, `MAN-S34`, `MAN-S35`, `MAN-S36` (`+108.7 ± 17.9` Elo over `MAN-S35`; ~`2670` Colosseum, ~`360` Elo below Rarog `2.4.0` / Basilisk `1.10.0`) |
| `v1.1.1` / `v1.2.0` (`04b3e30`) | `2026-09-16` | Issue #4 repairs + `MAN-S37` PV table refusal (`+16.38 ± 9.09` Elo over `1.1.0`; `bench 6` = `355,879`) |
| `v1.2.1` (`191d856`) | `2026-10-09` | Zig `0.17.0` speed-up (`+40.52 ± 15.59` Elo over `1.2.0`, `bench 6` = `355,879`) |
| `v1.2.2` (`986b658`) | `2026-11-24` | Tag-driven release and PR-only CI delivery system on Zig `0.17.1` (`2.222 M` NPS native `5950X`) |
| Roadmap reset (`4a067ad`) | `2026-12-04` | Reset forward roadmap to Stage 1 Classical #1 (`Phases A–F`) + Stage 2 NNUE (`Phases G–I`) per `PROCESS_MIGRATION.md` and `DONOR_ARCHITECTURE_RESEARCH.md` |

## 3. Completed current-roadmap work (Phase A)

- **2026-12-04 — `A.1.1` CLOSED:** Split monolithic `AGENTS.md` into an
  agent-agnostic core (`<=18 KB`, `<=200` lines) plus six triggered
  modules (`docs/rules/{research,engine,measurement,gating,documents,evidence}.md`),
  added `tools/diag/check_rules.py` (budgets, stub/import/register guards,
  `--triggered` git diff union), and wired rule + board checks into CI.
- **2026-12-04 — `A.1.2` CLOSED:** Migrated `PLAN.md` to `docs/PLAN.md`, created
  `docs/PROCESS.md`, `docs/DESIGN.md` (folding `ARCHITECTURE.md`'s DAG and live
  `src/` invariants), `docs/HISTORY.md`, split `EXPERIMENTS.md` into
  `docs/EXPERIMENTS.md` + `docs/experiments/`, and retired legacy root
  `REQUIREMENTS.md` and `ARCHITECTURE.md` (preserved at `986b658` / `4a067ad`).
- **2026-12-04 — `A.1.3` / `A.1` CLOSED:** Added `/local/` to `.gitignore`,
  `analysis/README.md`, `.github/pull_request_template.md`, and modular Python
  checkers (`plan_leaf.py`, `check_guide.py`, `check_freeze.py`,
  `check_dispositions.py`, `check_citations.py`, `check_arch.py`,
  `phase_sweep.py` with unit tests), wired them into CI, and retired legacy
  `tools/policy_check.zig`.
- **2026-12-04 — `A.2.1` CLOSED:** Stripped 20 stale v1 experiment/ablation
  `-D` flags from `build.zig` (keeping `-Dtune` and dropping
  `hce_build_options`), bumped trunk version to `1.3.0-dev`, adopted
  commit-based UCI `id name` (`Manta dev-<yyyymmdd>-<8hex>` clean /
  `Manta dev-<yyyymmdd>-m-<8hex>` dirty on dev builds; `Manta X.Y.Z` on
  releases, never tier/kinds), moved `<tier>, <kinds>` onto the startup banner,
  and updated UCI transcripts, `tools/ci/release_smoke.py`, and `docs/UCI.md`
  (`bench 6` unchanged at `355,879`).
- **2026-12-04 — `A.2.2` CLOSED:** Replaced `-Dnative`/`-Dportable`/`-Dprofile`
  with `-Dtier=auto|base|sse42|avx2|pext|avx512|native|arm64` in `build.zig`
  and `build_support/artifact.zig` (defaulting `zig build` to the host's best
  portable tier with AMD Family 15h/17h slow-PEXT guard, never `-mcpu=native`),
  gated `src/chess/attacks.zig` PEXT behind `tier_options.use_pext`, updated
  CI/release workflows and harness scripts, and mechanically verified ISA
  boundaries (`llvm-objdump`) and exact `bench 6` (`355,879`) across all x86-64
  tiers.
- **2026-12-04 — `A.2.3` CLOSED:** Enabled `-fllvm` single-ZCU unoptimized
  bitcode compilation (`--verbose-llvm-bc`, avoiding post-opt `-femit-llvm-bc`
  double-opt miscompile and Zig `0.17.1`'s `windows-gnu` `-flto` + `-lc` linker
  defect) with 64-byte function alignment (`-mllvm -align-all-functions=6`) in
  `ReleaseFast`, implemented deterministic `-Dpgo=true` bitcode LLVM PGO
  (`tools/pgo_driver.py`; 3-cycle interleaved `bench 13` measured `+17.49%`
  median NPS, `2,512,057` vs `2,138,120` NPS, at exact `40,577,257` nodes on a
  non-idle host — decisive adoption for releases and universal builds), and
  ported `tools/diag/code_compare.py` (`0/1,136` instruction diffs across
  repeated PGO rebuilds).
- **2026-12-04 — `A.2.4` / `A.2` CLOSED:** Added Linux static musl CRT support
  (`-Dstatic=true`, verified `PT_INTERP=False PT_DYNAMIC=False` on both
  `x86_64-linux-musl` and `aarch64-linux-musl`) and pinned macOS `11.0`
  deployment target (`LC_BUILD_VERSION` `11.0`) in `build.zig`,
  `build_support/artifact.zig`, and `tools/pgo_driver.py`; added
  `tools/diag/verify_isa.py` (enforcing `base`/`sse42`/`avx2`/`pext`/`avx512`/
  `arm64` ISA contracts) and `tools/ci/package_release.py` (deterministic
  `manta-X.Y.Z-<os>-<arch>.{zip,tar.gz}` pack, safe unpack, 5-archive bundle +
  `SHA256SUMS` verification); upgraded `.github/workflows/ci.yml` (`documents`,
  `quality`, 5-platform `native`, `bench-agreement`, `ci-ok`) and
  `.github/workflows/release.yml` (unpack-then-verify ISA/static CRT/`minos`/
  `release_smoke`, `collect`, `publish`, `release-ok`).
- **2026-12-04 — `A.3.1` CLOSED:** Implemented Manta's 4-tier universal x86-64
  binary (`zig build -Dtier=universal [-Dpgo=true] [-Dstatic=true]`): baseline
  CPUID/XGETBV dispatcher in `universal/dispatch.zig` (with AMD Family
  `15h`/`17h` slow-PEXT guard, `MANTA_ISA` override/refusal, and 6 unit tests),
  post-PGO assembly isolation in `tools/universal_driver.py` placing each tier
  into a dedicated 64-byte-aligned section (`.mt_base`, `.mt_sse4`, `.mt_avx2`,
  `.mt_pext`) with `manta_<tier>_main` entry points and single shared baseline
  Fathom, and live verification of both plain and 4-tier PGO universal builds
  (exact `bench 6` = `355,879` across all 4 forced tiers and clean refusals).
- **2026-12-04 — `A.3.2` / `A.3` CLOSED:** Extended `tools/diag/verify_isa.py`
  with `--tier universal` (per-section ISA isolation across `.text`/`.mt_base`/
  `.mt_sse4`/`.mt_avx2`/`.mt_pext`, `cpuid`/`xgetbv`, 64-byte alignment, single
  shared Fathom), added `tools/diag/check_universal.py` and wired Intel SDE
  `select` (`p4p`–`adl` + `snb` refusal) into `.github/workflows/release.yml`
  (plus `universal` build/verify into `.github/workflows/ci.yml`), diagnosed a
  `-1.53%` universal NPS drop to baseline SSE2 `compiler_rt`
  `memcpy`/`memset`/`memmove` calls from `.mt_pext`, added tier-local
  O(1)/AVX2 `universal/tier_memops.c` inside each `.mt_<tier>`, and passed the
  idle-5950X 5-cycle pinned ABBA `bench 13` parity gate vs single-tier `pext`
  PGO (`2,440,150` vs `2,449,134` median NPS, `-0.37%` median /
  `-0.23% ± 1.23%` paired mean at exact `40,577,257` nodes).
- **2026-12-04 — `A.4.1`–`A.4.4` / `A.4` CLOSED:** Adopted pinned
  `colosseum-cli 0.5.0` via portable Python (`tools/colosseum.py`,
  `tools/harness_common.py`, `tools/setup_tools.py`,
  `tools/diag/colosseum_recount.py`, maintainer waiver of 30k-game null
  calibration already calibrated on this 5950X host in Rarog), stood up Rule 7c
  single-run SPSA (`tools/spsa_{config_to_colosseum,read,theta_audit,convergence_model,curvature_sweep}.py`),
  verified multi-build PGO variance and added two-step pooled NPS
  (`tools/nps_{build_pool,read,positions}.py`, frozen 200-position
  `tools/nps_positions_v1.jsonl`) plus pure-Python inline-attributing RIP
  profiler (`tools/profile.py`, `tools/diag/profile_regions.py`), migrated the
  authoritative fingerprint from `bench 6` (`355,879`) to `bench 13`
  (`40,577,257`, EBF `2.832`), and added `tools/diag/{conversion_audit,suite_runner,bench_meters}.py`
  + `tools/diag/canary_v1.epd`.
- **2026-12-06 — `A.5.1`–`A.5.4` / `A.5` CLOSED:** Audited board/movegen/SEE
  via `cross-engine-board-v3` and `223.3M`-record `bench 13` trace replay
  (`80.68 ns/node` board cost), rebuilt `PositionState` (`72 B`) with lazy
  pin/check cache and comptime `cuckoo.zig` (`make_unmake` `17.20 -> 15.09 ns/op`),
  rewrote pin-aware SEE (`src/chess/see.zig`, fixing `.king = 0` LVA sort
  defect and unguarded ReleaseFast `isLegal` assert: `see_captures`
  `30.70 -> 10.25 ns/op`, #1 pin-aware legal SEE; `see_quiets` `15.17 ns/op`, #1
  overall; total board replay `78.46 -> 57.53 ns/node`, `-26.7%`), retained
  plain `u64` PEXT after compressed `u16` PEXT+PDEP measured `NO_CHANGE`
  (`+0.08%`), verified `1,000`-position depth-3 differential perft vs Stockfish
  (`24,908,218` leaves) and `192/192` `tests/data/see_v1.tsv` fixtures, passed
  Case-3 `[-5, 5]` SPRT (`MAN-B01`: H1 after `3,612`g, `+6.83 ± 7.76` Elo /
  `+9.97 ± 11.33` nElo, `LLR +2.98`, `0` faults) and 4-build pooled PGO NPS
  (`+2.94%` on the 200-position game cohort), and re-baselined `bench 13` to
  `16,195,477` (EBF `2.807`).
- **2026-12-06 — `A.6.1` CLOSED:** Fixed `Syzygy50MoveRule` root probing
  (DTZ/WDL), clamped negative GUI clocks (`wtime`/`btime`/`winc`/`binc`) to
  `0`, implemented outlined `MultiPV` (`1..256`), added Stockfish-form
  material-dependent cubic `UCI_ShowWDL` plumbing with provisional pre-`D.5.2`
  classical defaults, and added 1T & 4T zero-allocation per-node guard tests at
  exact `bench 13` = `16,195,477` (EBF `2.807`).
- **2026-12-07 — `A.6.2` CLOSED:** Measured clean 5950X pre-Phase-B/C anchors
  across `MAN-A01`–`MAN-A03` (`5,400` zero-adjudication games, `0` Manta
  faults, `0` time losses): 4-build pooled PGO `pext` NPS `1,875,320` on the
  200-position game cohort (`+2.79%`, `95% CI +2.39%..+3.19%` vs pre-`A.5`
  `9af05ca`) and `2,075,723` on `bench 13` (`2.01×` faster time-to-depth); HCE
  `5.128M eval/s`; `canary_v1` `15/16` (`93.8%`); 1T 7-engine pool `1.03%`
  clean (`6-45-2720`; `Rybka-4.1` had `29` setup timeouts at 14 slots, `371`
  clean games); 4T sibling-free 7-engine pool `4.39%` (`23-77-1300`, `5.69%` vs
  4 classical targets, `6.40M` NPS = `4.03×` 1T, `0` faults, `7/30 = 23.3%`
  conversion throws); fixed-node `50k` deficit `-676` Elo / `-4.72` plies vs
  `SF16-HCE`, `-646` / `-2.67` plies vs `Rarog-2.8.0`, and `-507` / `-3.39`
  plies vs `Basilisk-1.11.0`.
- **2026-12-07 — `A.6.3` / `Phase A` CLOSED:** Skipped optional `1.3.0`
  consolidation release by maintainer decision (carrying `1.3.0-dev` straight
  into Phase B), archived Phase A verbatim to
  `local/docs/archive/PLAN-phase-A-2026-12-07.md`, swept unreferenced Phase A /
  retired v1 artifacts to `local/` via `phase_sweep.py`, and recorded the sweep
  parent commit SHA below.

## 4. Completed current-roadmap work (Phase B)

- **2026-12-07 — `B.0` CLOSED:** Audited `sf_11` (`9587eeeb`) vs `sf_16`
  (`6a8767a0`) and legacy `MAN-E19` across `23,811` quiet `MAN-B01` positions
  and the `200`-position cohort (`-176.34e-4` nats all-band `k-phase` deficit
  vs `sf_11`; `sf_16` statistically level at `-4.98e-4`, `r = 0.9929`), fixed
  output gauge `S = 512/1024`, designed the 3-lane `128 B` `PawnEntry`,
  `MaterialInfo`, and `manta-eval-vector-v2` / `surface-v2` schema for Phase D,
  and froze the `12,181`-position parity handoff in
  `analysis/b0_sf11_hce_research.md`.
- **2026-12-07 — `B.1.1` CLOSED:** Ported the complete `sf_11` (`9587eeeb`)
  classical HCE behind `-Deval-rebuild` (`src/eval/sf11*.zig`, worker-owned
  `8,192`-entry `1.0 MiB` `align(64)` `PawnTable`, zero `PositionState` growth,
  `1,456`-slot `FeatureRecorder`), passing exact 42-field integer parity across
  all `12,181` rows of `tests/data/sf11_parity_v1.tsv` (`90.77%` layer-silent,
  100% mirror symmetry & warm/cold purity, `+1` seed-mutation proof,
  `played_hash == served_hash`, 1T/4T zero-allocation guards) while preserving
  bit-for-bit `-Deval-rebuild=false` `bench 13 = 16,195,477`.
- **2026-12-10 — `B.1.2` / `B.1` CLOSED:** Passed independent `R2` audit
  (`PASS WITH MINOR NOTES`), output-scale alignment (`S = 512/1024`), and
  `MAN-E22` wide `[0, 10]` SPRT (`H1` accepted in `218` games:
  `+184.53 ± 42.30` Elo / `+241.23 ± 46.12` nElo, `LLR +2.95`, `0` faults;
  companion `50k` fixed-node diagnostic `+141.54 ± 21.18` Elo / `800`g;
  conversion throws `3` vs `8`; pre-`B.2` pooled PGO `pext` NPS `+10.84%` to
  `2,102,454` on 200-pos games and `+39.08%` to `3,025,814` on `bench 13`),
  promoted `sf_11` as sole `Hce`, retired legacy `MAN-E19` and `-Deval-rebuild`,
  re-baselined `bench 13 = 23,533,118` / EBF `2.830`, fixed 3 `R2`-audited
  search test preconditions, and recorded the unreleased donor-seed hold
  (`1.3.0-dev` trunk only until Phase `D` own-data fitting).
- **2026-12-10 — `B.2.1` CLOSED:** Profiled `c133bda` via `tools/profile.py`
  (`bench 13` `24,897` samples & `games200` `22,909` samples, `0.00%`
  unresolved; active `eval` = `24.7%` / `~117.5 ns/node`, `75.3%`
  search/ordering/TT for Phase `C`), benchmarked 6 engines on the frozen
  `200`-pos cohort (`Hash=64`, `186k` nodes: Manta `495.9 ns/node` vs SF16-HCE
  `322.6`, SF11 `329.0`, Basilisk `1.11.0` `551.5`, Rarog `2.8.0` `576.9`),
  ran a `7.44M`-node cache/skip census refuting oversized `131K` `PawnTable`
  (`95.15% -> 95.94%`) and wide AVX2 SIMD, and froze the `B.2.2` exact-parity
  handoff in `analysis/b2_1_eval_speed_profile.md`.
- **2026-12-10 — `B.2.2` CLOSED:** Delivered 5 verified exact-parity engine
  commits (`5dae6ee`, `ddc5f7d`, `e2825e9`, `5285d58`, `6ba4b69`) at `0`
  `PositionState` growth (`72 B`), `0` per-node allocations, and exact
  `bench 13 = 23,533,118` / `12,181/12,181` parity (`Debug`/`ReleaseSafe`/
  `ReleaseFast`): `@Vector(2, i32)` `Tapered`, `[64][64]u8` `square_distance`
  LUT, `EvalContext.initInPlace`, lossless 40-bit `4,096 × 32 B` `MaterialTable`
  + `endgame.classifyMaterial` dispatch gate + cached `generalScaleFactor`,
  single-loop `occupied()` + `4 KiB` `Score2` `computePsq` (replacing
  net-negative `Sf11.State` `psq_stack`), zero-byte 2-slot Lane B shelter
  micro-cache + Lane A `winnable` flags, branchless single-call bishop pawn
  xray + slim early-exit `weak_queen` (dropping net-negative `40/60%` PEXT ray
  branches), and two-way `PositionState.pinned` <-> `eval` `blockers_for_king`
  reuse (`checkers == 0`). Post-`B.2.2` `games200` `eval` self fell
  `20.9% -> 18.8%` with zero eval functions in the top 15.
- **2026-12-10 — `B.2.3` / `B.2` CLOSED:** Passed `MAN-E23` pooled PGO `pext`
  NPS gate by Step 1 (`4+4` clean builds, `0` disturbed cycles, exact
  `bench 13 = 23,533,118`, `0/3,200` 200-pos tree/depth mismatches): `bench 13`
  `+5.49%` (`+5.04%..+5.94%`, `3,021,982 -> 3,187,882` NPS, `-17.2 ns/node`)
  and frozen `200`-pos game cohort `+3.82%` (`+3.44%..+4.19%`,
  `2,098,454 -> 2,178,558` NPS, `476.5 -> 459.0 ns/node`, `-17.5 ns/node`).
- **2026-12-10 — `B.3` / `Phase B` CLOSED:** Froze `sf_11` HCE structure and
  speed for Phase C, archived Phase B verbatim to
  `local/docs/archive/PLAN-phase-B-2026-12-10.md`, swept unreferenced Phase B
  study artifacts to `local/` via `phase_sweep.py`, and recorded the sweep
  parent commit SHA below.

## 5. Phase-close sweep parent commit SHAs

| Phase | Close Date | Sweep Commit | Parent SHA (`git show <parent>:<path>`) |
|---|---|---|---|
| `Phase A` | `2026-12-07` | `162a638` | `db4427a` |
| `Phase B` | `2026-12-10` | `142d303` | `c7f3cef` |
