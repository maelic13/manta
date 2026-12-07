# Manta development guide

<!-- board: generated from docs/PLAN.md by `python tools/diag/guide_board.py`; edit docs/PLAN.md, never this block -->
**Now: A.6.2** (`V`): Measure 5950X baselines (pooled NPS, 1T/4T pool vs SF16 HCE/Rarog/Basilisk/targets, deficit meters).

## Phase A — Process, repository, build/tiers, instruments, board rework, and baselines

- [x] **A.1** Agent rules, document architecture, and repository workflow — CLOSED 2026-12-04
    - [x] **A.1.1** Single agent-agnostic `AGENTS.md`, modular `docs/rules/`, and `check_rules.py` — CLOSED 2026-12-04
    - [x] **A.1.2** Migrate roadmap, ledger, `PROCESS.md`, `DESIGN.md`, and `HISTORY.md` into `docs/` — CLOSED 2026-12-04
    - [x] **A.1.3** Set up `/local/`, `phase_sweep.py`, doc checkers, and GitHub PR/branch rules — CLOSED 2026-12-04
- [x] **A.2** Build ergonomics, CPU tiers, LTO/PGO, CI, and Zig upgrade pipeline — CLOSED 2026-12-04
    - [x] **A.2.1** Clean stale v1 build flags, bump to `1.3.0-dev`, commit-based `id name` and startup banner — CLOSED 2026-12-04
    - [x] **A.2.2** Easy Zig build interface and portable CPU tiers (`base`, `sse42`, `avx2`, `pext`, `avx512`, `arm64`) — CLOSED 2026-12-04
    - [x] **A.2.3** LLVM LTO, pure-Zig PGO investigation, 64-byte alignment, and `code_compare.py` — CLOSED 2026-12-04
    - [x] **A.2.4** Upgrade CI and tag-driven release workflow (5 platforms, `ci-ok`, `release-ok`, `documents`, `verify_isa`, unpack-verify) — CLOSED 2026-12-04
- [x] **A.3** Universal x86-64 binary — CLOSED 2026-12-04
    - [x] **A.3.1** Multi-tier Zig universal build, symbol isolation, and baseline `universal/dispatch.zig` — CLOSED 2026-12-04
    - [x] **A.3.2** ISA contract verification, Intel SDE selection test in CI, and pooled-NPS parity gate — CLOSED 2026-12-04
- [x] **A.4** Measurement harnesses, SPSA, NPS pools, profiler, and diagnostic instruments — CLOSED 2026-12-04
    - [x] **A.4.1** Adopt pinned Colosseum CLI (`0.5.0`) in Python (`colosseum.py`) with shared guards and fastchess/weather-factory backup — CLOSED 2026-12-04
    - [x] **A.4.2** Rule 7c single-run SPSA pipeline and gradient-z checkpoint reader — CLOSED 2026-12-04
    - [x] **A.4.3** Two-step NPS reads (`bench 13` + 200-position game cohort) and inline-attributing profiler — CLOSED 2026-12-04
    - [x] **A.4.4** `bench 13` fingerprint migration, rate probes, WAC/STS/canary runner, and cross-engine meters — CLOSED 2026-12-04
- [x] **A.5** Board, move generation, and SEE rework — CLOSED 2026-12-06
    - [x] **A.5.1** Board/movegen/SEE audit and real-search replay benchmark vs Stockfish, Basilisk, Rarog, and Pawnocchio — CLOSED 2026-12-05
    - [x] **A.5.2** Rebuild board state, lazy pin/check cache, Cuckoo repetition, and guarded PEXT vs PDEP — CLOSED 2026-12-06
    - [x] **A.5.3** Fast pin-aware SEE, ray-guarded `isLegal`, staged legal movegen, and `givesCheck` — CLOSED 2026-12-06
    - [x] **A.5.4** Full correctness/fuzz/perft/41-SEE-fixture verification and pooled-NPS gate — CLOSED 2026-12-06
- [ ] **A.6** UCI protocol robustness, lifecycle hardening, and Phase A baselines — **I2**
    - [x] **A.6.1** Fix `Syzygy50MoveRule`, negative clock clamp, `MultiPV`, `UCI_ShowWDL` plumbing, and 0-alloc guard — CLOSED 2026-12-06
    - [ ] **A.6.2** Measure 5950X baselines (pooled NPS, 1T/4T pool vs SF16 HCE/Rarog/Basilisk/targets, deficit meters) — **GAME_GATE / V**
    - [ ] **A.6.3** Optional consolidation cut (`1.3.0`) and Phase A closing sweep — **RESEARCH / M**

## Phase B — HCE structural rebuild and speed (donor seeds, zero Texel)

- [ ] **B.0** HCE structural rebuild investigation and `sf_11` (`9587eeeb`) parity handoff — **R3**
- [ ] **B.1** Whole HCE rebuild in `sf_11` (`9587eeeb`) form at exact integer parity — **I2**
    - [ ] **B.1.1** Port full `sf_11` HCE behind switch to exact integer parity across 10k+ positions — **I2**
    - [ ] **B.1.2** Independent review, output-scale check, and seed-value gate — **V**
- [ ] **B.2** Evaluation throughput and Zig/SIMD speed pass — **R3**
    - [ ] **B.2.1** Profile rebuilt eval and whole node vs Stockfish 16 HCE, Basilisk, and Rarog — **R3**
    - [ ] **B.2.2** Incremental material/PST, large pawn+material caches, single-pass blockers, early exit, targeted SIMD — **I2**
    - [ ] **B.2.3** Pooled and loaded-cohort NPS read and exact-parity gate — **V**
- [ ] **B.3** Phase B checkpoint and closing sweep — **M**

## Phase C — Search programme (rebuilt HCE frozen)

- [ ] **C.0** Search programme investigation, deficit decomposition, and scale conversion — **R3**
- [ ] **C.1** Search modularization, fast TT rebuild, and hot-path defect removal — **I2**
- [ ] **C.2** Cluster 1: Selectivity core, Stockfish 19 histories, and lean quiet stage — **R3**
    - [ ] **C.2.1** Design and implement selectivity core, correction histories, and fast quiet stage — **I2**
    - [ ] **C.2.2** Independent review, diagnostics, curvature sweep, Rule 7c SPSA, and gate — **V**
- [ ] **C.3** Cluster 2: Null move, ProbCut, singular extensions, IIR, and Cuckoo repetition — **R3**
    - [ ] **C.3.1** Implement pruning, extensions, and upcoming-repetition cluster — **I2**
    - [ ] **C.3.2** Independent review, diagnostics, curvature sweep, Rule 7c SPSA, and gate — **V**
- [ ] **C.4** Cluster 3: Donor quiescence, SEE integration, and root/aspiration — **R2**
    - [ ] **C.4.1** Implement fail-soft quiescence and mean/mean-square aspiration cluster — **I2**
    - [ ] **C.4.2** Diagnostics, curvature sweep, Rule 7c SPSA, and gate — **V**
- [ ] **C.5** Search audit, speed pass, joint search SPSA, and switch cleanup — **R2**
    - [ ] **C.5.1** Search-path perft, independent audit, and profile-driven search speed pass — **I2**
    - [ ] **C.5.2** Joint search Rule 7c SPSA, cluster switch cleanup, and gate — **V**
- [ ] **C.6** Search checkpoint, deficit re-measurement, and Phase C closing sweep — **V**

## Phase D — HCE own-data refit loops, endgames, nonlinear SPSA, and WDL (search frozen)

- [ ] **D.0** Own-data fitting and endgame programme investigation — **R3**
- [ ] **D.1** Texel fit pipeline, admissible static objective, and endgame truth bracket — **R3**
    - [ ] **D.1.1** Upgrade played-score Texel tuner, float64 SVD rank check, contracts, and handbook — **I2**
    - [ ] **D.1.2** Validate `k-phase` / admissible objective against producer bias — **V**
    - [ ] **D.1.3** Establish 3-budget (`21k`/`64k`/`190k`) endgame truth and conversion instruments — **I1**
- [ ] **D.2** Texel refit loop (Cycle 1): replace all donor seeds on strong-search own data — **V**
    - [ ] **D.2.1** Generate stratified 1M-game unadjudicated corpus on Phase C head — **V**
    - [ ] **D.2.2** Run `k-phase` linear refit, margin block if flagged, and gate — **V**
- [ ] **D.3** Endgame truth, conversion, winnability, and KBN-K — **R3**
    - [ ] **D.3.1** Exhaustive Syzygy hard-verdict audit and occurrence-ranked endgame classification — **R3**
    - [ ] **D.3.2** Fix KBN-K (issue #4), generic winnability/floored scaling, and top rook/minor/fortress endings — **I2**
    - [ ] **D.3.3** Occurrence-tiered endgame gate and closure — **V**
- [ ] **D.4** Relational HCE forms and iterative Texel refit loops (Cycle 2+ to convergence) — **R3**
    - [ ] **D.4.1** Second own-data refit cycle on unchanged forms — **V**
    - [ ] **D.4.2** Relational HCE forms: design, classical boundary, and zero-game screen — **R3**
    - [ ] **D.4.3** Relational HCE forms: implement admitted families behind switch — **I2**
    - [ ] **D.4.4** Relational HCE forms: fit, NPS cost check, and gate — **V**
    - [ ] **D.4.5** Further own-data refit cycles to convergence — **V**
- [ ] **D.5** Nonlinear HCE SPSA and Stockfish-form WDL/score calibration — **R2**
    - [ ] **D.5.1** Nonlinear HCE SPSA (phase limits, lazy thresholds, king danger, complexity/scale) — **V**
    - [ ] **D.5.2** Fit Stockfish-form `UCI_ShowWDL` and `+100 cp = 50% win` score normalization — **I1**
- [ ] **D.6** Evaluation freeze, checkpoint, release `1.5.0`, and Phase D closing sweep — **V**

## Phase E — Clock, Lazy SMP, tablebases, and lifecycle robustness

- [ ] **E.1** Time management audit, phase 18–24 clock allocation, and external-engine fit — **R2**
- [ ] **E.2** Lazy SMP scaling (4T/8T), shared histories, LargePages, and TT coherence — **R2**
- [ ] **E.3** Tablebase policy, Syzygy probe placement, and Fathom vs Pyrrhic/Stockfish audit — **R2**
- [ ] **E.4** Cross-platform UCI/lifecycle stress hardening and Phase E closing sweep — **I2**

## Phase F — Classical frontier: World #1 HCE gate and release

- [ ] **F.1** Frontier gap decomposition vs Stockfish 16 HCE, Rarog, and Basilisk (equal-time and equal-node) — **R3**
- [ ] **F.2** Search-side mechanism pricing and whole-node throughput pass on loaded cohorts — **R3**
- [ ] **F.3** Residual-driven classical improvements beyond the donor and closing joint SPSA fit — **R3**
- [ ] **F.4** World #1 HCE target gate (beat SF16 HCE at STC/LTC, #1 vs Rarog/Basilisk/pool at 1T and 4T) — **V**
- [ ] **F.5** Classical #1 release (`1.6.0`), originality audit, CCRL submission, and Phase F closing sweep — **M**

## Phase G — NNUE (own data only)

- [ ] **G.0** NNUE investigation: board events, accumulator, trainer (`net_trainer` vs Bullet), data contract, first architecture — **R3**
- [ ] **G.1** Behaviour-neutral board events and accumulator scaffolding (zero HCE NPS cost) — **I2**
- [ ] **G.2** Scalar NNUE integration, quantized format contract, integer-exact conformance, and HCE fallback — **I2**
- [ ] **G.3** Trainer hardening on pilot slice and learning curve sizing G.4 — **I2**
- [ ] **G.4** Unadjudicated own-game data generation at scale — **V**
    - [ ] **G.4.1** Optional classical HCE refit on deep search-visited G.4 data — **V**
- [ ] **G.5** Incremental accumulator updates, Zig SIMD backends (`avx2`/`avx512`/`vnni`/`neon`/`dotprod`), and extended universal binary — **I2**
- [ ] **G.6** Baseline nets at `20+0.2`+ and search/WDL re-fit on the network — **V**
- [ ] **G.7** Architecture ladder: output buckets, king buckets, threat/relation inputs (one axis at a time) — **R3**
- [ ] **G.8** Data frontier: on-policy refresh, deduplication, and hard-position mining — **V**
- [ ] **G.9** NNUE release `2.0.0` (beat Phase F classical #1 release at STC, LTC, and 4T) — **M**
- [ ] **G.10** CCRL Top-100 gate — **V**

## Phase H — High-thread scaling, NUMA, platforms, and CCRL Top 50

- [ ] **H.1** High-thread (8/16/32T) and NUMA placement (per-node nets/histories, large pages, affinity) — **R2**
- [ ] **H.2** Platform and product: Chess960 on demand and distributed testing — **I1**
- [ ] **H.3** Frontier scaling (larger nets, data scaling, LTC search fit) and CCRL Top-50 gate — **R3**

## Phase I — Post-NNUE refinements

- [ ] **I.1** Refinement backlog triage on the network head — **R2**
- [ ] **I.2** Search refinements, one at a time — **R2**
- [ ] **I.3** Time-management refinements at LTC against external engines — **R2**
- [ ] **I.4** Identical-tree throughput on the network head — **R2**
- [ ] **I.5** High-thread shared search tables and equal-refit donor-form re-reads — **R2**
<!-- end of generated board -->
