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

## 4. Phase-close sweep parent commit SHAs

| Phase | Close Date | Sweep Commit | Parent SHA (`git show <parent>:<path>`) |
|---|---|---|---|
| — | — | — | *(Populated when `Phase A` closes in `A.6.3`)* |
