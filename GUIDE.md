# Manta development guide

<!-- board: generated from docs/PLAN.md by `python tools/diag/guide_board.py`; edit docs/PLAN.md, never this block -->
**Now: C.0** (`R3`): Search programme investigation, deficit decomposition, and scale conversion.

## Phase A — Process, repository, build/tiers, instruments, board rework, and baselines — CLOSED 2026-12-07

Delivered the modular rule/doc workflow (`A.1`), portable CPU tiers with 64-byte alignment, deterministic bitcode LLVM PGO, static Linux musl CRT, and a 4-tier universal x86-64 binary at single-tier `pext` parity (`A.2`–`A.3`), Python Colosseum `0.5.0` / Rule 7c SPSA / pooled NPS / inline profiler harnesses (`A.4`), a `3×`-faster pin-aware SEE and `72 B` lazy-cache board rework (`A.5`, `+6.83` Elo / `+2.94%` 200-pos PGO NPS, `bench 13` = `16,195,477`), and `MultiPV` / `UCI_ShowWDL` / `Syzygy50MoveRule` / negative-clock hardening plus clean 5950X baselines (`A.6`: `1.875M` 1T / `6.40M` 4T NPS, `1.03%` 1T / `4.39%` 4T vs the 7-engine pool, `-507` to `-676` Elo at `50k` fixed nodes). Skipped optional `1.3.0` consolidation release by maintainer decision (carrying `1.3.0-dev` straight into Phase B); full record in `docs/HISTORY.md`.

## Phase B — HCE structural rebuild and speed (donor seeds, zero Texel) — CLOSED 2026-12-10

Rebuilt Manta's classical evaluator whole in `sf_11` (`9587eeeb`) form at exact 42-field integer parity (`12,181/12,181` fixture rows, gauge `S = 512/1024`, 3-lane `128 B` `8,192`-entry `PawnTable`, `manta-eval-vector-v2` `1,456`-slot `FeatureRecorder`), passed wide SPRT `MAN-E22` (`+184.53 ± 42.30` Elo / `218`g, `+141.54 ± 21.18` Elo at `50k` fixed nodes, `+10.84%` 200-pos PGO NPS to `2.102M`), retired legacy `MAN-E19`, re-baselined `bench 13 = 23,533,118` / EBF `2.830`, and delivered the `B.2` exact-parity throughput pass (`MAN-E23` Step 1 accepted: `+5.49%` `bench 13` to `3,187,882` NPS and `+3.82%` 200-pos to `2,178,558` NPS / `459.0 ns/node` at `0/3,200` tree/depth mismatches). Donor `sf_11` seed weights remain disclosed and unreleased (`1.3.0-dev` trunk only) until Phase `D` own-data fitting; full record in `docs/HISTORY.md`.

## Phase C — Search programme (rebuilt HCE frozen)

- [ ] **C.0** Search programme investigation, deficit decomposition, and scale conversion — **RESEARCH / R3**
- [ ] **C.1** Search modularization, fast TT rebuild, and hot-path defect removal — **RESEARCH / I2**
- [ ] **C.2** Cluster 1: Selectivity core, Stockfish 19 histories, and lean quiet stage — **R3**
    - [ ] **C.2.1** Design and implement selectivity core, correction histories, and fast quiet stage — **RESEARCH / I2**
    - [ ] **C.2.2** Independent review, diagnostics, curvature sweep, Rule 7c SPSA, and gate — **RESEARCH / V**
- [ ] **C.3** Cluster 2: Null move, ProbCut, singular extensions, IIR, and Cuckoo repetition — **R3**
    - [ ] **C.3.1** Implement pruning, extensions, and upcoming-repetition cluster — **RESEARCH / I2**
    - [ ] **C.3.2** Independent review, diagnostics, curvature sweep, Rule 7c SPSA, and gate — **RESEARCH / V**
- [ ] **C.4** Cluster 3: Donor quiescence, SEE integration, and root/aspiration — **R2**
    - [ ] **C.4.1** Implement fail-soft quiescence and mean/mean-square aspiration cluster — **RESEARCH / I2**
    - [ ] **C.4.2** Diagnostics, curvature sweep, Rule 7c SPSA, and gate — **RESEARCH / V**
- [ ] **C.5** Search audit, speed pass, joint search SPSA, and switch cleanup — **R2**
    - [ ] **C.5.1** Search-path perft, independent audit, and profile-driven search speed pass — **RESEARCH / I2**
    - [ ] **C.5.2** Joint search Rule 7c SPSA, cluster switch cleanup, and gate — **RESEARCH / V**
- [ ] **C.6** Search checkpoint, deficit re-measurement, and Phase C closing sweep — **RESEARCH / V**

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
