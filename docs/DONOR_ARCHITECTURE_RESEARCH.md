# Donor & Zig Architecture Research

This report documents the technical foundation behind Manta's Phase A–I roadmap in [PLAN.md](../PLAN.md): donor selection (primary and secondary), an audit of Manta's `v1.2.2` baseline (`986b658`), and the technical strategy to reach **#1 in the world among HCE-only chess engines** (surpassing Stockfish 16 HCE, Rarog, and Basilisk) before transitioning to NNUE.

---

## 1. Primary Donor: Stockfish (`GPL-3.0-or-later`)

Stockfish shares Manta's `GPL-3.0-or-later` licence and serves as the primary chess-algorithm donor across search, classical evaluation, time management, WDL/score calibration, and NNUE runtime/training contracts. All donor readings must cite an exact commit hash (`git -C <donor> show <hash>:<path>`), convert constants into Manta's units as seeds, and validate every cluster via native Manta games.

### 1.1 Search, SMP, Time Management & NNUE Runtime: `sf_19` (+ dated master)
- **Role:** Modern alpha-beta selectivity stack (templated `Root`/`PV`/`NonPV`, TT-adjusted static eval, raw miss-store, pawn/minor/non-pawn/continuation correction histories, butterfly + low-ply + capture + pawn + 6-ply continuation histories, staged move picker, move-loop pruning, 1024th-scale LMR, hindsight reductions, NMP with verification, ProbCut, graded singular extensions with double/triple/negative/multi-cut, IIR, Cuckoo upcoming repetition, fail-soft quiescence with recapture/check handling, mean/mean-square aspiration, node-effort time management, Lazy SMP diversity, and `UCI_ShowWDL` cubic calibration).
- **Critical Scaling Lesson — The Three-Column Seed Rule:** Basilisk B.0 (`BAS-O05`) showed that `sf_19`'s NNUE evaluation scale differs sharply from classical HCE (`~0.28×` in Basilisk, with search-minus-static residual >50% of `|eval|`). Blindly scaling `sf_19` cp margins by average `|eval|` causes RFP and razoring to over-prune in classical eval. Therefore, every eval-coupled search seed is converted using three reference columns: converted `sf_19`, converted classical Stockfish (`9587eeeb`), and Manta's own current parameter value, followed by a zero-game curvature sweep and Rule 7c SPSA fit.

### 1.2 Classical HCE Donor Selection: Why `sf_11` (`9587eeeb`) Beats `sf_16` (`6a8767a0`)
Both **Rarog** (`E.4.0`, `RAR-O13`, `RAR-E74`, 2026-11-24) and **Basilisk** (`C.0` -> `C.3.1`, `BAS-O08`/`BAS-O09`, 2026-11-17 to 2026-11-25) independently tested Stockfish 11 (`9587eeeb`, 2020-07-30) against Stockfish 16 (`6a8767a0`, Stockfish's final HCE commit before removal) and reached the **exact same decision**:

1. **Equal-node playing parity:**
   - In Basilisk's dual-host equal-node test (`BAS-O09`, 3,000 games inside each search), `sf_16` vs `9587eeeb` measured `-3.7 [-10.9, +3.5]` Elo in `sf_16`'s search and `-1.6 [-9.4, +6.1]` in `9587eeeb`'s search — **statistically indistinguishable**.
   - In Rarog's compact search kernel (`RAR-O13`), `sf_16` read `+80.3 ± 10.8` Elo and `sf_11` read `+74.4 ± 10.6` Elo at 186k equal nodes (difference `+5.9 ± 15.1`, within noise).
2. **Speed & clock advantage:** Inside Rarog's kernel, `sf_11` ran **~4% faster per node** than `sf_16` (`1.114 M` vs `1.068 M` NPS, worth ~+7 Elo on the clock), erasing `sf_16`'s point estimate lead.
3. **Static fit & architectural cleanliness:** `sf_11` achieved lower cross-entropy loss on Rarog's corpora (`+0.341%` to `+0.462%`), is a pure function of position (`sf_16`'s lazy eval reads the search's root score and omits tempo, while its halfmove damping duplicates the search wrapper), and was never co-tuned with NNUE active.

### 1.3 Whole-Unit Parity Rebuild vs. Incremental Family Porting
Both predecessor projects also converged on **how** `sf_11` must be adopted:
- **Incremental family porting underperforms:** Rarog Phase C ported `sf_11` terms family by family and closed only `82.5 ± 25.2` of its `181.7` equal-node evaluation deficit (`RAR-O07`).
- **Coupled synergy dominates individual terms:** Basilisk `C.2.10` (`BAS-O14`) ablated all 7 classical families inside Stockfish's search: individual families summed to only `+39.6` Elo (`Passers +125.4`, `King +43.1`, `Space -2.1`, `Threats -9.9`, `Pawn structure -33.2`, `Pieces -37.7`, `Mobility -46.0`), whereas all 7 jointly gained **`+162.8 ± 13.9` Elo** — and static screens had completely inverted that order (ranking Space and Mobility at the top!).
- **Conclusion for Manta Phase B:** Port the complete `sf_11` (`9587eeeb`) evaluation as **one dependency-complete unit verified to exact integer parity** across 10,000+ diverse positions (using donor seeds, zero Texel) before Phase C fits the search.

### 1.4 Why HCE Structure Precedes Search, While Iterative Texel Refit Loops Follow Search
Separating HCE's **structural rebuild** (Phase B) from **own-data Texel fitting** (Phase D) breaks the apparent HCE ↔ Search dependency loop:
1. **Structural rebuild + speed first (`Phase B`, zero Texel):** Exact integer parity against `9587eeeb` requires zero game data, and donor seed weights already play strongly (`+99.8` Elo in Basilisk `BAS-M25`). Putting `sf_11` structure and speed in place *before* Search (`Phase C`) avoids spending hundreds of thousands of SPSA games tuning search margins on legacy `MAN-E19` only to throw them away when changing evaluators.
2. **Iterative Texel refit loops after Search (`Phase D`):** Waiting until Phase C's search is rebuilt produces clean self-play labels on the first corpus (Basilisk's clean TB win error fell from `19.77%` to `2.54%` after its search rebuild). Even with search frozen, progressive own-game datagen → `k-phase` Texel refit cycles continue gaining Elo until weights converge to the same attractor (`BAS-E66` `+14.3` Elo, Rarog `RAR-E08`/`RAR-E12`), stopping cleanly at the first no-gain or converged cycle without needing a full search rebuild between cycles.

### 1.5 Known Texel & Endgame Fitting Traps to Design Around
1. **Single-K distortion (`BAS-E63`/`BAS-E64`):** A single global logistic scale `K` reduced static loss by `-3.58%` yet **lost `-25.8` Elo** in games because endgames have a steeper outcome slope (`K ≈ 2.33` vs `2.01` opening), inflating endgame piece weights by 12%–35% and lazy-eval firing by 27%. Fitting `K` linearly in game phase (`k-phase`) eliminated the regression.
2. **Self-play producer bias (`RAR-E74`):** Corpora generated by a weaker engine can rank that weaker engine ahead of `sf_11` in heavy-material middlegames (`45+` NPM, the exact band where `sf_11` wins +75 Elo). Phase D.1 must validate an **admissible static objective** that correctly orders known engines (`sf_11` > baseline) before running static refits on rebuilt weights.
3. **Pipeline integrity guards:** Exclude hard endgame overrides/verdicts from K calibration and linear fits; compute feature support across the full training split (not a 30k sample); check float64 SVD full rank (catches exact collinearities hidden in float32); enforce Adam travel-cap guards; protect bare-king Q/R conversion tiers from free PST fits; use a **3-budget (`21k`/`64k`/`190k`) 2-of-3 endgame veto bracket** (single budgets flip dozens of positions from search noise).

---

## 2. Secondary Donor: Pawnocchio (`GPL-3.0`)

**Repository:** `https://github.com/JonathanHallstrom/pawnocchio` (by Jonathan Hallström / `SwedishChef`).

### 2.1 Originality, Strength & Licence Compatibility
- **Originality:** Pawnocchio is an original Zig chess engine built from scratch (structurally inspired by Stormphrax for software organization, using MIT-licensed Pyrrhic for Syzygy and Bullet-trained NNUE nets with Vine MCTS + self-play data). It is **not** a Stockfish port.
- **Strength:** Strongest Zig chess engine (`2.0`: CCRL 40/15 **3615 #4**, CCRL Blitz **3752 #5**), proving Zig/LLVM achieves world-class chess throughput.
- **Licence:** Source code is **GPL-3.0** (100% compatible with Manta's GPL-3.0; network/image assets are CC-BY-ND-4.0, which Manta does not use).
- **Precedence rule:** Pawnocchio is NNUE-only (`src/hce.zig` is a minimal tool fallback). **Stockfish (primary)** governs all chess, search, HCE, time management, WDL, and NNUE behavioral semantics; **Pawnocchio (secondary)** informs Zig software architecture, hot-path bitboard/SIMD/PEXT idioms, `build.zig` target matrices, and NUMA allocation patterns.

### 2.2 Concrete Zig Patterns Worth Adopting from Pawnocchio
| Subsystem | Pawnocchio Pattern (`main`) | Adoption Guidance for Manta |
|---|---|---|
| **Compact Board & Cached State** | `src/Board.zig`: `[8]u64` bitboards (6 piece types + 2 colors) + `[64]u8` mailbox, `pawn_hash`, `major_hash`, `minor_hash`, `nonpawn_hash: [2]u64`, cached `pinned: [2]u64`, `checkers`, `checking_squares: [6]u64` | Adopt cached `pinned`, `checkers`, and `checking_squares` in `A.5` so staged movegen and pruned-move check tests avoid recomputation and fake `makeMove`/`unmakeMove`; drop unused hash keys until Phase B/C/G actually reads them. |
| **O(1) Repetition Lookahead** | `src/cuckoo.zig`: Zobrist XOR difference -> dual-hash Cuckoo table + ray-between empty check | Adopt in `A.5` / `C.3` to replace pointer-chasing repetition walks and enable cheap interior repetition cutoffs. |
| **PEXT & Slow-PEXT Guard** | `src/attacks.zig`, `src/pext.zig`, `src/simd.zig:hasPext`: comptime backend switch (`if (simd.HAS_PEXT) pext else magics`), explicit `znver1`/`znver2` exclusion, `@extern` `llvm.x86.bmi.pext.64` with `@inComptime()` fallback | Adopt `znver1`/`znver2` exclusion and `avx2` vs `pext` tier split (`A.2.2`, `A.3.1`). Note: Pawnocchio enables `u16` PDEP rook compression (`200 KB` vs `800 KB`), whereas Basilisk `BAS-P26` measured `-0.98%` NPS for PDEP on 5950X — benchmark plain vs compressed PEXT in `A.5.2` before deciding. |
| **Zig SIMD Abstraction** | `src/simd.zig` + `src/simd/{avx512,x86,neon,fallback}.zig`: `vecBytes`/`Vector(T)` comptime width selection, `ChunkIter`/`IndexedChunkIter`, `loadMasked` LLVM intrinsic, `@branchHint(.unpredictable)` | Adopt `@branchHint` in hot search/board branches (`A.5`) and clean `@Vector` wrappers in `B.2` (if profiled HCE vectorization pays) and `G.5` (NNUE inference across AVX2/AVX-512/NEON). |
| **Build & NUMA Patterns** | `build/release.zig` explicit `std.Target.Query.parse` tier specs (x86-64 `v2`/`v3`/`v4`/`znver*`, ARM64 `dotprod`/`i8mm`), `use_llvm = true`; `src/numa.zig` `PerNode(T)` first-touch NUMA wrapper | Use explicit target queries for Manta's portable tiers (`A.2.2`) and `PerNode(T)` design for `H.1` (8/16/32T NUMA). |

---

## 3. Audit of Manta `v1.2.2` (`986b658`, Zig `0.17.1`)

### 3.1 Verified Technical Baseline
- **Version & Toolchain:** `1.2.2`, strictly pinned to Zig `0.17.1` (`build_support/zig_version.zig`), GPL-3.0, zero external Zig package dependencies, C dependency limited to vendored Fathom (`third_party/fathom/`).
- **Architecture (`ARCHITECTURE.md`):** Clean inward DAG `chess -> score -> eval -> search -> engine -> uci -> main` (`53` files in `src/`, `30` files in `tests/`).
- **Strength & Speed:**
  - Colosseum 42-engine pool rated `1.1.0` (`MAN-S36`) at **2670 Elo** (~360 below Rarog 2.4.0 / Basilisk 1.10.0, ~586 below Stockfish 5), plus `+16.4` (`1.2.0`) and `+40.5` (`1.2.1`, from Zig `0.17.0` `+21.2%` speedup) -> ~2727 pool Elo estimate.
  - Designated 5950X speed: **`2.222 M` NPS** native (`bench 11`), **`2.161 M` NPS** portable `x86-64-v2`.
  - Deterministic fingerprint: `bench 6 1` = **`355,879`** nodes.
  - Board benchmark (`docs/BOARD_BENCHMARK.md`, Zig 0.16.0 vs Basilisk Clang-22 PEXT): geomean ratio **`0.638`** (SEE **`0.531`**, Perft(4) `0.625`, legal gen `0.636`, make/unmake `0.640`, captures `0.814`).
  - HCE speed (`docs/EVAL_BENCHMARK.md`): **`3.45 M eval/s`**.
  - Tree & open issues: `MAN-S36` reduced branching to `1.775` (workstation), but 5950X `bench 13` re-certification is unmeasured, KBN-K conversion fails (issue #4), and `Syzygy50MoveRule` is ignored in root probing.

### 3.2 Highest-Impact Bottlenecks in `src/`
1. **Qsearch work before stand-pat (`src/search/baseline.zig:3199-3267`):** Generates moves (even generating & discarding quiets to prove stalemate when 0 tacticals exist) and runs SEE in `Picker.init` *before* checking `stand_pat >= beta`.
2. **Fake `makeMove`/`unmakeMove` for `gives_check` on pruned moves (`src/search/baseline.zig:2029-2090, 3365-3405`):** Moves pruned by quiet futility, history, SEE, or delta pruning execute full `makeMove` + `unmakeMove` solely to inspect `current.checkers != 0` instead of calling a fast `givesCheck(move)` query.
3. **TT contention, modulo, and 9-bit eval clamp (`src/search/tt.zig`):** 64-bit `% clusters.len` on every probe/store; **zero prefetching**; 16 B entry with dual-u64 acquire/release handshake causing up to **12 atomic loads per miss** and **~36 atomic loads + 3 atomic stores** on full-cluster replacement; 9-bit `static_eval` clamped to `[-255, +255]` cp (discarding all larger evals); single-threaded clear.
4. **Board, movegen & SEE overhead (`src/chess/`):**
   - `transition.zig` maintains dead `minor_key`, `non_pawn_key[2]`, and `MoveDelta` writes that zero code reads.
   - `makeMove` runs pointer-chasing `repetitionState` and full `attackersToBy` `checkers` recomputation on every move (including qsearch/perft).
   - `movegen.zig` recomputes `pinnedPieces` and king safety per destination on every call, duplicating work across staged `.tacticals` and `.non_tactical_quiets`.
   - `see.zig` runs full legality/pin checks inside the swap loop (`0.531×` ratio).
   - `attacks.zig` checks `.bmi2` without excluding slow-PEXT AMD Zen 1/2 (`znver1`/`znver2`).
5. **HCE overhead & gaps (`src/eval/hce.zig`):** Zero SIMD, 64-square full mailbox loop, tiny **16-entry `PawnCache`** (~3.2 KiB), `kingBlockers()` called **6–8× per `evaluate()`**, duplicate bishop slider lookups, endgame value recognizers run *after* full HCE (`hce.zig:246`), unfitted nonlinear king danger, and weak KBN-K heuristic.
6. **Ordering & stack footprint (`src/search/ordering.zig`):** `O(N^2)` shift in `Picker.takeAt`, duplicate `coreReduction`, ~3.7 KiB/ply stack frames forcing 4 MiB worker stacks, dead ~1.5 MiB capture/correction tables per worker.
7. **Unamortized atomics & thin SMP (`src/engine/time.zig:493`, `runtime.zig:1010`):** `cancel_epoch.load(.acquire)` and `helper_stop.load(.acquire)` run on **every single node**; SMP helpers only stagger initial depth `2 + (idx % 2)` with per-`go` heap copies.
8. **Build & UCI gaps (`build.zig`, `src/uci/`):** No LTO, no PGO, no `avx2`/`pext` portable tiers or universal binary, 18+ dead `-D` flags, no `MultiPV`, no `UCI_ShowWDL`, `parseUnsigned` rejects negative clocks, and `syzygy.zig` hardcodes `use_rule50 = true`.

### 3.3 Starting Strategy: Keep & Rebuild Incrementally
Keep `v1.2.2`'s working UCI task pipeline, test harness, CI matrix, and Fathom integration intact rather than wiping `src/` to zero. Having a working, testable engine from commit 1 lets Phase A replace the board/SEE/UCI/build/universal foundations under continuous perft/transcript/game verification, then rebuild HCE structure & speed (`Phase B`), Search (`Phase C`), and own-data HCE refits/endgames (`Phase D`) cleanly on top.

---

## 4. Strategy to Reach #1 HCE in the World

### 4.1 What the Frontier Evidence Proves
Two measurements from Basilisk and Rarog define the exact path to beating **Stockfish 16 HCE** (`Use NNUE=false`), **Rarog**, and **Basilisk**:
1. **Evaluation + Search ceiling (`BAS-O21`, `BAS-M32`):** A `sf_19`-shaped search paired with a refitted `sf_11` HCE **already leads Stockfish 16 HCE by `+33.2 [+25.3, +41.2]` Elo at equal nodes**. The entire remaining deficit (`-12.9` STC / `-18.9` LTC in Basilisk; `-101` pre-E.4.4 in Rarog) is **node throughput** (`~129–167` Elo per NPS doubling).
2. **Where the speed gap actually lives (`BAS-P69`):** Profiling against SF16 HCE on real game positions showed **80%–88%** of the non-eval speed gap is on the **search side**, and **40% of the entire non-eval gap** comes from the **quiet move-ordering stage** scoring 72% never-delivered quiets (`7.5 ns` vs `3.0 ns`/quiet) plus `see_ge`/per-move check tests/TT store scans.

### 4.2 Manta's Five Competitive Levers in Zig
1. **Zero-fat Zig Board, SEE & TT (`Phase A.5` + `C.1`):** Eliminate dead Zobrist/delta work, cache `pinned`/`checking_squares` and use Cuckoo repetition + fast SEE (`>= 0.95×` Basilisk), prefetch TT across `makeMove`, and adopt compact XOR/packed 64-byte cluster TT with fast-range indexing — targeting ≤60 ns/node board cost.
2. **Whole `sf_11` HCE Structure + Zig Speed Pass Ahead of Search (`Phase B`):** Exact parity port first (donor seeds, zero Texel), followed immediately by incremental material+PST, large pawn+material caches, single-pass `kingBlockers`, early endgame exit, and targeted Zig `@Vector` SIMD where profiled beneficial — putting Search on Stockfish's classical scale and speed from day 1.
3. **`sf_19`-shaped Search Built with a Lean Quiet Stage (`Phase C`):** Instead of hitting Basilisk's 73 ns quiet-stage bottleneck and refactoring later, design MovePicker from `C.2` with fast refutation staging, minimal pre-loop work, `O(1)` selection, and compact per-ply frames so Manta gets `sf_19` tree efficiency at higher NPS directly on the rebuilt HCE.
4. **Own-Data Iterative Texel Refit Loops, Endgames & Clock/SMP (`Phase D`–`E`):** Run `k-phase` + admissible-objective Texel refit cycles on strong Phase C self-play corpora to convergence, fix KBN-K & Syzygy conversion, apply nonlinear HCE SPSA and Stockfish-form WDL/score calibration, calibrate phase 18–24 clock spend, and harden 4T/8T Lazy SMP.
5. **Direct Frontier Decomposition & Beyond-Donor Gains (`Phase F`):** Measure Manta head-to-head and in loaded cohorts directly against **Stockfish 16 HCE, Rarog, and Basilisk** (both equal-time and equal-nodes), price search-side bookkeeping mechanisms on the clock, exploit residual-driven classical additions where data supports them, and close with a final joint SPSA fit — converting the equal-node lead into a clean #1 HCE rank before opening Phase G (NNUE).
