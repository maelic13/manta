# Manta development guide

<!-- board: generated from PLAN.md by `python tools/diag/guide_board.py`; edit PLAN, never this block -->
**Now: A.1.1** (`I1`): Single agent-agnostic `AGENTS.md`, modular `docs/rules/`, and `check_rules.py`.

## Phase A — Process, repository, build/tiers, instruments, board rework, and baselines

- [ ] **A.1** Agent rules, document architecture, and repository workflow — **R2**
    - [ ] **A.1.1** Single agent-agnostic `AGENTS.md`, modular `docs/rules/`, and `check_rules.py` — **READY_FOR_IMPLEMENTATION / I1**
    - [ ] **A.1.2** Migrate roadmap, ledger, `PROCESS.md`, `DESIGN.md`, and `HISTORY.md` into `docs/` — **RESEARCH / M**
    - [ ] **A.1.3** Set up `/local/`, `phase_sweep.py`, doc checkers, and GitHub PR/branch rules — **RESEARCH / I1**
- [ ] **A.2** Build ergonomics, CPU tiers, LTO/PGO, CI, and Zig upgrade pipeline — **I2**
    - [ ] **A.2.1** Clean stale v1 build flags, bump to `1.3.0-dev`, commit-based `id name` and startup banner — **RESEARCH / I1**
    - [ ] **A.2.2** Easy Zig build interface and portable CPU tiers (`base`, `sse42`, `avx2`, `pext`, `avx512`, `arm64`) — **RESEARCH / I2**
    - [ ] **A.2.3** LLVM LTO, pure-Zig PGO investigation, 64-byte alignment, and `code_compare.py` — **RESEARCH / R2**
    - [ ] **A.2.4** Upgrade CI and tag-driven release workflow (5 primary platforms, `ci-ok`, `release-ok`, `documents`, `verify_isa`, unpack-verify) — **RESEARCH / I1**
- [ ] **A.3** Universal x86-64 binary — **I2**
    - [ ] **A.3.1** Multi-tier Zig universal build, symbol isolation, and baseline `universal/dispatch.zig` — **RESEARCH / I2**
    - [ ] **A.3.2** ISA contract verification, Intel SDE selection test in CI, and pooled-NPS parity gate — **RESEARCH / V**
- [ ] **A.4** Measurement harnesses, SPSA, NPS pools, profiler, and diagnostic instruments — **I1**
    - [ ] **A.4.1** Adopt pinned Colosseum CLI in Python (`colosseum.py`) with shared guards and fastchess/weather-factory backup — **RESEARCH / I1**
    - [ ] **A.4.2** Rule 7c single-run SPSA pipeline and gradient-z checkpoint reader — **RESEARCH / I1**
    - [ ] **A.4.3** Two-step pooled-NPS (`bench 13` + 200-position game cohort) and inline-attributing profiler — **RESEARCH / I1**
    - [ ] **A.4.4** `bench 13` fingerprint migration, rate probes, WAC/STS/canary runner, and cross-engine meters — **RESEARCH / I1**
- [ ] **A.5** Board, move generation, and SEE rework — **R3**
    - [ ] **A.5.1** Board/movegen/SEE audit and real-search replay benchmark vs Stockfish, Basilisk, Rarog, and Pawnocchio — **RESEARCH / R3**
    - [ ] **A.5.2** Rebuild board state, cached pins/checks, Cuckoo repetition, and guarded PEXT vs PDEP — **RESEARCH / I2**
    - [ ] **A.5.3** Fast pin-aware SEE and staged legal move generation without duplicate work — **RESEARCH / I2**
    - [ ] **A.5.4** Full correctness/fuzz/perft/41-SEE-fixture verification and pooled-NPS gate — **RESEARCH / V**
- [ ] **A.6** UCI protocol robustness, lifecycle hardening, and Phase A baselines — **I2**
    - [ ] **A.6.1** Fix `Syzygy50MoveRule`, negative clock clamp, `MultiPV`, `UCI_ShowWDL` plumbing, and 0-alloc guard — **RESEARCH / I2**
    - [ ] **A.6.2** Measure 5950X baselines (pooled NPS, 1T/4T pool vs SF16 HCE/Rarog/Basilisk/targets, deficit meters) — **RESEARCH / V**
    - [ ] **A.6.3** Optional consolidation cut (`1.3.0`) and Phase A closing sweep — **RESEARCH / M**

## Phase B — Search programme (evaluation frozen)

- [ ] **B.0** Search programme investigation, deficit decomposition, and scale conversion — **R3**
- [ ] **B.1** Search modularization, fast TT rebuild, and hot-path defect removal — **I2**
- [ ] **B.2** Cluster 1: Selectivity core, Stockfish 19 histories, and lean quiet stage — **R3**
    - [ ] **B.2.1** Design and implement selectivity core, correction histories, and fast quiet stage — **I2**
    - [ ] **B.2.2** Independent review, diagnostics, curvature sweep, Rule 7c SPSA, and gate — **V**
- [ ] **B.3** Cluster 2: Null move, ProbCut, singular extensions, IIR, and Cuckoo repetition — **R3**
    - [ ] **B.3.1** Implement pruning, extensions, and upcoming-repetition cluster — **I2**
    - [ ] **B.3.2** Independent review, diagnostics, curvature sweep, Rule 7c SPSA, and gate — **V**
- [ ] **B.4** Cluster 3: Donor quiescence, SEE integration, and root/aspiration — **R2**
    - [ ] **B.4.1** Implement fail-soft quiescence and mean/mean-square aspiration cluster — **I2**
    - [ ] **B.4.2** Diagnostics, curvature sweep, Rule 7c SPSA, and gate — **V**
- [ ] **B.5** Search audit, speed pass, joint search SPSA, and switch cleanup — **R2**
    - [ ] **B.5.1** Search-path perft, independent audit, and profile-driven search speed pass — **I2**
    - [ ] **B.5.2** Joint search Rule 7c SPSA, cluster switch cleanup, and gate — **V**
- [ ] **B.6** Search checkpoint, deficit re-measurement, release `1.4.0`, and Phase B closing sweep — **V**

## Phase C — Classical evaluation (HCE) programme (search frozen)

- [ ] **C.0** Evaluation programme investigation and `sf_11` (`9587eeeb`) rebuild handoff — **R3**
- [ ] **C.1** Texel fit pipeline, admissible static objective, own-game corpus, and endgame bracket — **R3**
    - [ ] **C.1.1** Upgrade played-score Texel tuner, float64 SVD rank check, contracts, and handbook — **I2**
    - [ ] **C.1.2** Validate `k-phase` / admissible objective against producer bias and generate corpus — **V**
    - [ ] **C.1.3** Establish 3-budget (`21k`/`64k`/`190k`) endgame truth and conversion instruments — **I1**
- [ ] **C.2** Whole HCE rebuild in `sf_11` (`9587eeeb`) form at exact parity — **I2**
    - [ ] **C.2.1** Port full `sf_11` HCE behind switch to exact integer parity across 10k+ positions — **I2**
    - [ ] **C.2.2** Independent review, seed-value/tree read, `k-phase` fit, margin block if flagged, and gate — **V**
- [ ] **C.3** Evaluation throughput and Zig/SIMD speed pass — **R3**
    - [ ] **C.3.1** Profile eval and whole node vs SF16 HCE, Basilisk, and Rarog; design speed pass — **R3**
    - [ ] **C.3.2** Incremental material/PST, large pawn+material caches, single-pass blockers, early exit, targeted SIMD — **I2**
    - [ ] **C.3.3** Pooled and loaded-cohort NPS read and gate — **V**
- [ ] **C.4** Endgame truth, conversion, winnability, and KBN-K — **R3**
    - [ ] **C.4.1** Exhaustive Syzygy hard-verdict audit and occurrence-ranked endgame classification — **R3**
    - [ ] **C.4.2** Fix KBN-K (issue #4), generic winnability/floored scaling, and top rook/minor/fortress endings — **I2**
    - [ ] **C.4.3** Occurrence-tiered endgame gate and closure — **V**
- [ ] **C.5** Own-game refit cycles, nonlinear HCE SPSA, and Stockfish-form WDL/score calibration — **R2**
    - [ ] **C.5.1** Fresh corpus on rebuilt head and `k-phase` linear refit — **V**
    - [ ] **C.5.2** Nonlinear HCE SPSA (phase limits, lazy thresholds, king danger, complexity/scale) — **V**
    - [ ] **C.5.3** Fit Stockfish-form `UCI_ShowWDL` and `+100 cp = 50% win` score normalization — **I1**
- [ ] **C.6** Evaluation freeze, checkpoint, release `1.5.0`, and Phase C closing sweep — **V**

## Phase D — Clock, Lazy SMP, tablebases, and lifecycle robustness

- [ ] **D.1** Time management audit, phase 18–24 clock allocation, and external-engine fit — **R2**
- [ ] **D.2** Lazy SMP scaling (4T/8T), shared histories, LargePages, and TT coherence — **R2**
- [ ] **D.3** Tablebase policy, Syzygy probe placement, and Fathom vs Pyrrhic/Stockfish audit — **R2**
- [ ] **D.4** Cross-platform UCI/lifecycle stress hardening and Phase D closing sweep — **I2**

## Phase E — Classical frontier: World #1 HCE gate and release

- [ ] **E.1** Frontier gap decomposition vs Stockfish 16 HCE, Rarog, and Basilisk (equal-time and equal-node) — **R3**
- [ ] **E.2** Search-side mechanism pricing and whole-node throughput pass on loaded cohorts — **R3**
- [ ] **E.3** Residual-driven classical improvements beyond the donor and closing joint SPSA fit — **R3**
- [ ] **E.4** World #1 HCE target gate (beat SF16 HCE at STC/LTC, #1 vs Rarog/Basilisk/pool at 1T and 4T) — **V**
- [ ] **E.5** Classical #1 release (`1.6.0`), originality audit, CCRL submission, and Phase E closing sweep — **M**

## Phase F — NNUE (own data only)

- [ ] **F.0** NNUE investigation: board events, accumulator, trainer (`net_trainer` vs Bullet), data contract, first architecture — **R3**
- [ ] **F.1** Behaviour-neutral board events and accumulator scaffolding (zero HCE NPS cost) — **I2**
- [ ] **F.2** Scalar NNUE integration, quantized format contract, integer-exact conformance, and HCE fallback — **I2**
- [ ] **F.3** Trainer hardening on pilot slice and learning curve sizing F.4 — **I2**
- [ ] **F.4** Unadjudicated own-game data generation at scale — **V**
    - [ ] **F.4.1** Optional classical HCE refit on deep search-visited F.4 data — **V**
- [ ] **F.5** Incremental accumulator updates, Zig SIMD backends (`avx2`/`avx512`/`vnni`/`neon`/`dotprod`), and extended universal binary — **I2**
- [ ] **F.6** Baseline nets at `20+0.2`+ and search/WDL re-fit on the network — **V**
- [ ] **F.7** Architecture ladder: output buckets, king buckets, threat/relation inputs (one axis at a time) — **R3**
- [ ] **F.8** Data frontier: on-policy refresh, deduplication, and hard-position mining — **V**
- [ ] **F.9** NNUE release `2.0.0` (beat Phase E classical #1 release at STC, LTC, and 4T) — **M**
- [ ] **F.10** CCRL Top-100 gate — **V**

## Phase G — High-thread scaling, NUMA, platforms, and CCRL Top 50

- [ ] **G.1** High-thread (8/16/32T) and NUMA placement (per-node nets/histories, large pages, affinity) — **R2**
- [ ] **G.2** Platform and product: Chess960 on demand and distributed testing — **I1**
- [ ] **G.3** Frontier scaling (larger nets, data scaling, LTC search fit) and CCRL Top-50 gate — **R3**

## Phase H — Post-NNUE refinements

- [ ] **H.1** Refinement backlog triage on the network head — **R2**
- [ ] **H.2** Search refinements, one at a time — **R2**
- [ ] **H.3** Time-management refinements at LTC against external engines — **R2**
- [ ] **H.4** Identical-tree throughput on the network head — **R2**
- [ ] **H.5** High-thread shared search tables and equal-refit donor-form re-reads — **R2**
<!-- end of generated board -->
