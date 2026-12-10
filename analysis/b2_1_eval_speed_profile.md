# B.2.1 — Rebuilt HCE and whole-node speed profile vs Stockfish 16 HCE, Basilisk, and Rarog

- **Leaf / State / Class:** `B.2.1` -> `CLOSED`; `B.2.2` -> `READY_FOR_IMPLEMENTATION` (`I2`)
- **Work classification:** `research/diagnosis`, `documentation/provenance`
- **Date:** 2026-12-10
- **Head audited:** `c133bda` (`b0-sf11-hce-research`, Zig `0.17.1`, `bench 13` = `23,533,118` / EBF `2.830`, `MAN-E22` 200-pos pooled PGO `pext` NPS = `2,102,454` [`475.6 ns/node`], `bench 13` pooled PGO `pext` NPS = `3,025,814` [`330.5 ns/node`])
- **Donors & references audited:**
  - Stockfish `9587eeeb5ed29f834d4f956b92e0e732877c47a7` (`sf_11`, primary HCE donor: `src/{evaluate,pawns,material,position,types}.{h,cpp}`)
  - Stockfish 16 classical (`Use NNUE=false`, BMI2 PGO, `D:\chess\engines\stockfish-16-x64-bmi2-classical-pgo.exe`)
  - Pawnocchio `bd86090` (secondary Zig donor: `src/{hce,simd}.zig`)
  - Basilisk `1.11.0` (`pext` PGO) and `d74d917` / `76dd5f9` (first-party GPL-3.0 reference)
  - Rarog `2.8.0` (`pext` PGO) and `e4fa8c1` / `192fca1` (first-party GPL-3.0 reference)

Labels: **evidence** is measured directly on binaries or source; **inference** interprets measured evidence; **hypothesis** is prospective; **decision** is fixed for implementation.

---

## 1. Decision needed

Decompose Manta's post-`B.1` whole-node and evaluation `ns/node` gap against Stockfish 16 HCE, Stockfish 11, Basilisk 1.11.0, and Rarog 2.8.0 on the frozen `200`-position game cohort (`tools/nps_positions_v1.jsonl`) and `bench 13`; separate exact `B.2.2` evaluation speedups from Phase `C` search speedups; refute any low-value or harmful candidate (such as oversized `PawnTable` or theatrical wide AVX2 SIMD); and freeze an exact-parity (`bench 13 = 23,533,118`, `12,181/12,181` 42-field parity unchanged) implementation handoff for `B.2.2` (`I2`) and pooled NPS gate handoff for `B.2.3` (`V`).

---

## 2. Measured evidence (Ryzen 9 5950X, idle `1%` CPU, pinned physical CPU 30)

### 2.1 Cross-engine `200`-position game cohort (`tools/nps_positions_v1.jsonl`, `go nodes 186000`, `Hash=64`, 1T)

| Engine (1T, `Hash=64`, CPU 30) | Agg NPS | `ns/node` | vs `SF16-HCE` | Mean Depth | Search Time (`s`) |
|---|---:|---:|---:|---:|---:|
| **SF16-HCE-PGO** (`Use NNUE=false`, BMI2) | `3,100,187` | **`322.6`** | **`1.000×`** | `16.36` | `12.01` |
| **SF11-9587eeeb** (BMI2) | `3,039,246` | **`329.0`** | **`0.980×`** | `14.73` | `12.25` |
| **Manta `B.1.2` PGO (`pext`, scalar `sf_11`)** | **`2,016,610`** | **`495.9`** | **`0.650×`** | `12.02` | `18.45` |
| **Basilisk 1.11.0 PGO (`pext`)** | `1,813,167` | **`551.5`** | `0.585×` | `16.53` | `15.79` |
| **Manta `MAN-E19` PGO (`pext`, retired)** | `1,809,603` | **`552.6`** | `0.584×` | `11.96` | `20.56` |
| **Rarog 2.8.0 PGO (`pext`)** | `1,733,458` | **`576.9`** | `0.559×` | `16.14` | `16.22` |

*(Note: Basilisk and Rarog stop early on settled mates, searching fewer total nodes than `37.2M`, while `Agg NPS` and `ns/node` normalize exact `total_nodes / total_search_s`. Manta's `MAN-E22` 4-build pooled PGO `pext` 200-pos read on the same cohort measured `2,102,454` NPS = `475.6 ns/node`. Node-counting parity with Stockfish/Basilisk/Rarog is audited separately in `C.0`.)*

**Inference:**
- Even before `B.2`, Manta `B.1.2` already runs **`+11.2%` faster per node than Basilisk 1.11.0** (`495.9` vs `551.5 ns/node`) and **`+16.3%` faster than Rarog 2.8.0** (`576.9 ns/node`), though Manta's current `MAN-S36` search is simpler than their `sf_19`-shaped searches.
- Against **Stockfish 16 HCE (`322.6 ns/node`)**, Manta's gap is **`+173.3 ns/node`** (`+153.0 ns/node` vs pooled `475.6 ns/node`).

### 2.2 Inline-attributed whole-node profile (`tools/profile.py` + `llvm-symbolizer --inlines`, `-Dtier=pext -Dprofile-symbols=true`)

Captured with `0` failed ticks and **`0.00%` unresolved samples** on both `bench 13 x2` (`24,897` samples, `79.7%` inline chains) and the `200`-position game cohort (`22,909` samples, `82.3%` inline chains; active-search share normalizes out `1.75%` `tt.clear` from `ucinewgame`, `1.6%` `system`, and `0.7%` `driver`):

| Region | `bench 13` self | `bench 13` inline-inc | `games200` self | `games200` active share | Implied PGO `ns/node` (`475.6` base) | Owning Phase |
|---|---:|---:|---:|---:|---:|---|
| **`eval`** | `19.6%` | `22.0%` | `20.9%` | **`24.7%` (inc)** | **`~117.5`** (`~103.5` self + `~14.0` callees) | **`B.2` (this pass)** |
| `ordering` | `20.1%` | `21.6%` | `21.1%` | `22.0%` | `~104.6` | `C.1` / `C.2` |
| `search` | `20.6%` | `22.9%` | `18.1%` | `18.9%` | `~89.7` | `C.1` / `C.2` |
| `board` | `12.2%` | `13.0%` | `10.1%` | `10.5%` | `~50.1` | `C.1` (`6.01M` fake makes) |
| `tt` (excl. `clear`) | `6.3%` | `6.3%` | `6.75%` | `7.0%` | `~33.5` | `C.1` (prefetch/compact TT) |
| `movegen` | `7.3%` | `10.4%` | `6.2%` | `6.5%` | `~30.7` | `A.5` (done) / `C.1` |
| `runtime` (`copyBlocks`/`chkstk`) | `7.5%` | `0.0%` | `5.9%` | `6.1%` | `~29.2` | `C.1` (search frames) |
| `see` | `3.2%` | `4.9%` | `3.2%` | `3.3%` | `~15.9` | `C.1` (double qsearch SEE) |
| non-eval `attacks` | `~1.0%` | — | `~0.9%` | `~0.9%` | `~4.4` | — |

**Key structural takeaway:** **`75.3%` (`~358 ns/node`) of Manta's node cost is ALREADY outside `eval`**, matching Basilisk's `BAS-P69` finding (`80%–88%` of the non-eval gap to SF16-HCE is search/ordering/TT). `eval` fell from `29.0%` self (`31.6%` inclusive) in `A.5.1` (`MAN-E19`) to `19.6%`–`20.9%` self (`22.0%`–`23.7%` inclusive) in `B.1.2`.

### 2.3 Inside-`eval` decomposition (`games200` inline-inclusive `eval` = `5,430` samples = `23.70%` raw / `24.7%` active)

| File / Function Group | `games200` samples | `%` of whole | `%` of `eval` | Implied PGO `ns/node` | Root Cause |
|---|---:|---:|---:|---:|---|
| **`sf11_terms.zig` (all)** | **`2,832`** | **`12.36%`** | **`52.2%`** | **`~61.3`** | |
| — `piecesSide` (8 instantiations: N/B/R/Q × W/B) | `~1,210` | `5.28%` | `22.3%` | `~26.2` | PEXT lookups (incl. 2× `bishop(sq, all_pawns)`), unhoisted loop invariants, `weak_queen` full `sliderBlockers` |
| — `kingSide` (W + B) | `601` | `2.62%` | `11.1%` | `~13.0` | Unconditional `attacks.rook` & `attacks.bishop` (`117` samples = `0.51%` whole) before ray guard |
| — `threatsSide` (W + B) | `328` | `1.43%` | `6.0%` | `~7.1` | Dense bitboard threats |
| — `passedSide` (W + B) | `297` | `1.30%` | `5.5%` | `~6.4` | Runtime `chebyshevDist` (3× per passer) + path scans |
| — `initializeSide` (W + B) | `227` | `0.99%` | `4.2%` | `~4.9` | `EvalContext` zero-init + 288 B by-value return |
| — `sliderBlockers` (W + B) | `118` | `0.52%` | `2.2%` | `~2.6` | Ignores `pos.current.pinned` (`57.3%` already cached!) & does not populate it for `isLegal` |
| **`sf11_pawns.zig` (all)** | **`815`** | **`3.56%`** | **`15.0%`** | **`~17.6`** | `evaluateShelter` (`~180` samples, `24.8%` Lane B miss!), `probe`, plus `chebyshevDist` (`138` samples, `0.60%` whole — called by `piecesSide`/`passedSide`) |
| **`sf11_material.zig` (all)** | **`650`** | **`2.84%`** | **`12.0%`** | **`~14.1`** | `computePsq` (`341` = `1.49%` whole) walks 12 bitboards every call; `imbalanceSide` (`227` = `0.99%`) + `computeMaterialInfo` (`82` = `0.36%`) recomputed every call |
| **`sf11.zig` (all)** | **`609`** | **`2.66%`** | **`11.2%`** | **`~13.2`** | `evaluate` (`419` = `1.83%`), `generalScaleFactor`, `winnable`, clamps |
| **`sf11_params.zig` (all)** | **`406`** | **`1.77%`** | **`7.5%`** | **`~8.8`** | `addScore2` (`114`), `addScaled` (`92`), `subScaled` (`90`) operating on separate `2×i32` fields instead of packed `i32` / `@Vector(2, i32)` |
| **`endgame.zig` + `contract.zig`** | **`118`** | **`0.51%`** | **`2.1%`** | **`~2.5`** | `endgame.recognize` runs unconditionally on `91.8%` of evals that have `> 7` pieces |

### 2.4 Standalone `ns/eval` vs Stockfish `9587eeeb` (`12,181` `sf11_parity_v1.tsv` positions, identical LLVM `-O3 -mbmi2 -mavx2`, non-PGO)

- **Stockfish `9587eeeb` (`sf9587_eval_bench`):** **`290.7–313.3 ns/eval`** (`3.19–3.44 M eval/s`, with incremental `psq`, `Material::Table`, `131K` `PawnTable`, packed 32-bit `Score`, pre-set `blockersForKing`, `[64][64]` `distance` table).
- **Manta `Sf11` (`manta_eval_bench`):** **`360.4 ns/eval`** (`2.775 M eval/s`, warm `8K` `PawnTable`, which also takes capacity evictions on `12,181 > 8,192` distinct positions) / **`532.4 ns/eval`** (`1.878 M eval/s`, fully cold).
- **Gap:** Only **`+47` to `+70 ns/eval` (`+15%` to `+24%`)** slower than Stockfish `9587eeeb` before a single `B.2` optimization!

### 2.5 In-search evaluation event & cache hit-rate census (`40` stratified `nps_positions_v1` positions × `186k` nodes = `7,440,000` nodes, `Hash=64`)

- **Call ratios:** **`0.569` evals/node** (`4,232,714` evals); **`1.199` real `makeMove`/node** (`2.107` real `makeMove`/eval); `221,684` `null_makes`.
- **Endgame recognizer:** `<= 7` pieces on **`8.22%`** of evals; `.value` early exit **`3.98%`**, `.scale` **`0.11%`** — **`91.78%` of `endgame.recognize` calls are dead work on `> 7` men!**
- **Lazy exits:** `LazyThreshold1` fires on **`19.03%`** of non-endgame evals; `LazyThreshold2` fires on **`7.05%`** of remaining evals.
- **`PawnTable` Lane A hit rate vs size (KEY REFUTATION):**
  - `8,192` (`1.0 MiB`, current): **`95.15%`**
  - `16,384` (`2.0 MiB`): **`95.59%`** (`+0.44%`)
  - `32,768` (`4.0 MiB`): **`95.78%`** (`+0.63%`)
  - `65,536` (`8.0 MiB`): **`95.89%`** (`+0.74%`)
  - `131,072` (`16.0 MiB`, Stockfish size): **`95.94%`** (`+0.79%` total over `8K` for `16×` RAM!)
  - **Inference:** `4.06%` are compulsory cold misses; enlarging `PawnTable` to `131K` (`16 MiB`/worker, `64 MiB` at 4T) is net harmful to L3 cache. Keep `PawnTable` compact (`8,192` entries `1.0 MiB`; optionally verify `16,384` on the 200-pos cohort).
- **`PawnTable` Lane B (`king_safety` shelter) hit rate:** only **`75.21%`** (`4,949,983 / 6,581,638` probes — **`24.79%` misses!**), caused by two king squares on the same pawn structure thrashing the single Lane B slot. `PawnEntry` already has **`44` unused padding bytes** (`bytes 84..127`), so a 2-slot Lane B shelter micro-cache fits at **zero extra bytes (`@sizeOf(PawnEntry) == 128`)**!
- **`MaterialTable` hit rate (40-bit exact lossless `piece_count` signature, `0` `makeMove` cost, `0` `PositionState` bytes):**
  - `512` (`16 KiB`): **`97.78%`** | `1K` (`32 KiB`): **`98.45%`** | `2K` (`64 KiB`): **`98.99%`** | **`4K` (`96–128 KiB`): `99.40%`** | `8K` (`256 KiB`): **`99.59%`**.
- **Exact PEXT ray-guard skip opportunities:**
  - `kingSide` `b2_rays` (bishop/queen): **`40.27%`** skip `attacks.bishop(ksq, occ ^ own_q)`!
  - `kingSide` `b1_rays` (rook/queen): **`12.02%`** skip `attacks.rook(ksq, occ ^ own_q)`!
  - `piecesSide(.bishop)` `attacks.bishop(sq, all_pawns)`: currently called **2× per bishop**, while **`29.82%`** need **0** calls and **`70.18%`** need at most **1** call!
- **`PositionState.pinned` overlap:** **`57.26%`** of eval calls ALREADY have `pos.current.cache_pinned` populated (by `tt_move` legality checks), while `42.74%` do not (`check_info` is cached on only `0.28%`).

---

## 3. Unknowns

1. **Packed 32-bit `Score` vs `@Vector(2, i32)` in Zig 0.17.1 LLVM codegen:** Both eliminate the `1.77%` `sf11_params` `addScore2`/`addScaled`/`subScaled` overhead; packed `i32` halves GPR pressure while `@Vector(2, i32)` avoids all 16-bit signed-lane range checks and allows single-instruction `paddd`/`psubd`/`pmulld`. `B.2.2` will locally benchmark both on `manta_eval_bench` + `bench 13` and keep the faster exact representation.
2. **Eager `psq_stack` push vs lazy dirty-ply flush in `Sf11.State`:** At `2.107` real `makeMove`/eval, eager `psq_stack[ply]` costs `~1.15 ns/node` with zero eval branching, whereas lazy dirty-ply flush avoids `psq` loads on pruned moves at the cost of a dirty-check branch in `evaluate()`. Both preserve `0` `PositionState` growth and `0` `chess` changes; `B.2.2` will verify eager vs lazy locally before committing.
3. **`8K` vs `16K` `PawnTable` on the 200-pos L3-stressed game cohort:** `16K` gains `+0.44%` Lane A hits (`95.15% -> 95.59%`) at `+1 MiB` L3 footprint; tested only if the 2-slot Lane B micro-cache leaves measurable pawn-miss time.

---

## 4. Hypotheses

- **H1 (Selected — 6 exact-parity `B.2.2` items, zero `PositionState` growth, zero behavior change):** Implementing (1) packed `Score` / `@Vector(2, i32)` + `EvalContext.initInPlace` + `[64][64]u8` `square_distance`, (2) lossless 40-bit `MaterialTable` (`4,096` entries, `99.40%` hit) + `endgame` gate, (3) incremental `psq_stack` in `Sf11.State` via `eval.contract.Update`, (4) exact `kingSide` & `bishop` ray guards + hoisted invariants + slim `weak_queen`, (5) `PositionState.pinned` <-> `eval` `blockers_for_king` reuse when `checkers == 0`, and (6) zero-byte 2-slot Lane B shelter micro-cache + Lane A `winnable` flags recovers **`~24–33 ns/node`** (`+5.3%` to `+7.5%` on the 200-pos PGO cohort, `+6%` to `+10%` on `bench 13`) at **100% exact `bench 13 = 23,533,118` and `12,181/12,181` parity**.
- **H2 (Rejected — oversized `131K` `PawnTable`):** Adding `15 MiB`/worker (`64 MiB` at 4T) buys only `+0.79%` Lane A hits (`95.15% -> 95.94%`) because `4.06%` are compulsory cold misses.
- **H3 (Rejected — wide AVX2 SIMD rewrite of classical `sf_11` HCE):** Classical `sf_11` HCE is bitboard/PEXT/branch dominated (`sf_11` uses zero AVX2 SIMD in `evaluate.cpp`; `imbalanceSide` is `99.4%` eliminated by `MaterialTable`). Only 2-lane paired `(mg, eg)` (`@Vector(2, i32)` vs packed `i32` `Score`) matches the real arithmetic; wide AVX2 SIMD belongs in Phase G NNUE, not `B.2.2`.
- **H4 (Deferred to `C.1`/`C.2` — search/ordering/TT/`runtime` `copyBlocks`):** Those `~358 ns/node` (`75.3%` of whole node) belong strictly to Phase `C` so `B.2` stays pure behavior-identical evaluation speed.

---

## 5. Mandatory chess-domain reasoning & The Four Questions

1. **Chess / evaluation mechanism:** Exact algebraic and memoization speedups over `sf_11` (`9587eeeb`) classical evaluation — eliminating redundant per-call recomputation of position-invariant material/PST sums, material-signature quantities, endgame-dispatch checks, duplicate slider attacks, runtime king-distance arithmetic, repeated king-blocker walks, and Lane B shelter ping-pong — without altering a single centipawn of any legal position.
2. **Producers, state, and consumers:**
   - **Incremental `psq` (`Sf11.State` via `eval.contract.Update`):** `src/search/baseline.zig:362,4090,4104,4121,4125` ALREADY calls `binding.refresh(root)` and balanced `binding.update(pos, change)` on every real `make`/`unmake`/`makeNull`/`unmakeNull`, and NEVER on the `6.01M` fake `makeMove` pairs. `Sf11.State` maintains `psq_stack: [max_ply + 2]Tapered` + `psq_keys: [max_ply + 2]u64` + `ply: u16` (`0` bytes in `PositionState`, `0` imports from `eval` into `chess`, preserving the inward DAG `chess -> score -> eval -> search`). Whenever `psq_keys[ply] != pos.current.key` (standalone tests, `eval_bench`, parity harness, or non-default `params_ptr`), `evaluate()` transparently falls back to `computePsq(pos, p)`.
   - **`MaterialTable` (`Sf11.State` heap-allocated `4,096 × 32 B = 128 KiB`, `16`-entry inline fallback):** Keyed solely from `pos.physical.piece_count[1..12]` (already maintained by `makeMove`), packing all 10 non-king piece counts into a lossless 40-bit signature (`<= 15` per piece type; falls back to inline compute if any synthetic test position has `>= 16` of a piece type). Stores `npm[2]`, `imbalance`, `factor[2]`, `phase`, `queens_mask`, `phase_bucket`, `endgame_eligible` (`total_pieces <= 7` & exact signature match bit), and `generalScaleFactor` piece-count flags (`one_bishop_each`, `bishop_each_only`, `rook_each_only`, `queen_sf`, `total_pawns`).
   - **`PositionState.pinned` <-> `eval` `blockers_for_king`:** When `pos.current.checkers == 0` (always true in search `evaluate()`), no enemy slider has an empty `between(king, sniper)`, so `sliderBlockers(pos, enemy, ksq) & by_color[us]` is mathematically identical to `queries.computeSliderBlockers(pos, us, us)`. Storing all-color `blockers_for_king[stm]` in `PositionState.pinned` (and returning `current.pinned & by_color[stm]` in `queries.pinnedPieces`, or writing `blockers_for_king[stm] & by_color[stm]` on `checkers == 0`) requires `0` extra bytes in `PositionState`. *Caution:* if `PositionState.pinned` stores all-color `blockers_for_king[stm]`, `src/chess/state.zig:86` (`isConsistent`) and `queries.pinnedPieces` must apply `& by_color[stm]` consistently and keep exact behavior when `checkers != 0` (compute `occ` without `^ snipers` when `checkers != 0` so a piece between two collinear enemy sliders when in check is never misclassified!).
   - **`PawnEntry` 2-slot Lane B & Lane A `winnable` flags:** Uses `12 B` of `PawnEntry`'s existing `44 B` `_pad` (`bytes 84..127`) for secondary `(king_square_alt[2], castling_alt[2], king_safety_alt[2])` (exact `@sizeOf(PawnEntry) == 128` preserved!) and stores `pawns_both_flanks` + `passed_count` in Lane A `flags`. Lane A miss invalidates BOTH Lane B slots (`square_none = 64`), preserving 100% cache purity.
3. **Legal-position, terminal, draw/history, and special-move consequences:**
   - Every special move (castling moving king + rook, en passant removing victim on `ep_sq ± 8`, promotion changing pawn to promoted piece, promotion-capture, null move toggling `key` without moving pieces) must update `psq_stack` identically to `computePsq(pos, p)`. Verified in `Debug`/`ReleaseSafe` with `std.debug.assert` on every `evaluate()` AND randomized perft/make-unmake conformance tests!
   - `endgame.recognize` `.value`/`.scale` behavior, `clampUnwinnable`, `scaleByRuleFifty(60..100)`, and `SCORE-001` band isolation remain 100% unchanged.
   - `sf11_fit.zig` (`FeatureRecorder`) continues walking the full linear/knob slots unchanged (`played_hash == served_hash` unaffected).
4. **Score, bound, and provenance assumptions:** Exact integer identity across every legal position — zero score change, zero tree change, exact `bench 13 = 23,533,118` / EBF `2.830`!
5. **Expected node, branch, cache, allocation, and thread behavior:**
   - Per-worker heap footprint grows by only `+128 KiB` (`MaterialTable` `4,096 × 32 B`, initialized once in `WorkerState` / `bench.zig`, `0` per-node allocations at 1T & 4T, `16`-entry inline fallback for stack unit tests).
   - `PositionState` remains exact `72 B`; `PawnEntry` remains exact `128 B` `align(64)`.
   - Zero shared mutable state across threads (4T SMP safe).
6. **Why it improves speed:** Eliminates `~24–33 ns/node` of pure redundant work (`~21%–28%` of `eval`, `+5.3%` to `+7.5%` whole-engine PGO NPS on the 200-pos game cohort) with zero risk to playing strength (`bench 13` identical).
7. **Falsifiers:** Any single discrepancy on the `12,181`-row 42-field parity fixture, any `bench 13 != 23,533,118`, any `Debug`/`ReleaseSafe` incremental-vs-full `psq`/`MaterialInfo`/`pinned` assertion failure, any 1T/4T heap allocation, or pooled 200-pos PGO NPS `< +0.5%` / CI touching zero in `B.2.3`.

---

## 6. Ranked `B.2.2` speedup items & rejected items

### 6.1 Accepted `B.2.2` items (in implementation order)

| Order | Item | Target File(s) | Profiled Stake (`games200` PGO) | Expected Net Saving (`ns/node`) | Expected 200-pos NPS |
|---:|---|---|---:|---:|---:|
| **1** | **Packed 32-bit `Score` (or `@Vector(2, i32)`, A/B tested) + `EvalContext.initInPlace` + `[64][64]u8` `square_distance`** | `sf11_params.zig`, `sf11_pawns.zig`, `sf11_terms.zig`, `sf11.zig` | `~13.8 ns` (`2.9%`) | `~6.0–9.0` | `+1.3%` to `+1.9%` |
| **2** | **Lossless 40-bit `MaterialTable` (`4,096 × 32 B` heap / `16` inline, `99.40%` hit) + `endgame` gate** | `sf11_material.zig`, `sf11.zig`, `runtime.zig`, `bench.zig` | `~8.6 ns` (`1.8%`) | `~6.5–8.0` | `+1.4%` to `+1.7%` |
| **3** | **Incremental `psq_stack` in `Sf11.State` via `eval.contract.Update` (zero `PositionState` growth)** | `sf11_material.zig`, `sf11.zig` | `~7.4 ns` (`1.55%`) | `~5.0–6.2` | `+1.1%` to `+1.3%` |
| **4** | **`kingSide` `b1`/`b2` exact ray guards + single-call `bishop(sq, all_pawns)` + hoisted `piecesSide` invariants + slim `weak_queen`** | `sf11_terms.zig` | `~6.7 ns` (`1.4%`) | `~3.5–5.0` | `+0.7%` to `+1.1%` |
| **5** | **`PositionState.pinned` <-> `eval` `blockers_for_king` reuse (`checkers == 0`)** | `src/chess/queries.zig`, `src/chess/state.zig`, `sf11_terms.zig` | `~4.1 ns` (`0.85%`) | `~1.8–2.8` | `+0.4%` to `+0.6%` |
| **6** | **Zero-byte 2-slot Lane B king-shelter micro-cache inside `PawnEntry._pad` + Lane A `winnable` flags** | `sf11_pawns.zig`, `sf11.zig` | `~4.0 ns` (`0.85%`) | `~1.5–2.5` | `+0.3%` to `+0.5%` |
| **Sum** | **Combined `B.2.2` exact pass** | `src/eval/*`, `src/chess/{queries,state}.zig` | **`~44.6 ns`** | **`~24–33 ns/node`** | **`+5.3%` to `+7.5%`** |

### 6.2 Explicitly rejected or deferred items (do NOT implement in `B.2.2`)
- **`131,072`-entry `PawnTable` (`16 MiB`/worker):** Only `+0.79%` Lane A hits over `8,192` (`95.15% -> 95.94%`) at `16×` L3/RAM cost. *(Optional cheap check in `B.2.2`: compare `8,192` vs `16,384` only if Lane A misses still show `> 1%` in a post-`B.2.2` profile.)*
- **Wide AVX2/AVX-512 SIMD inside classical `sf_11` HCE:** No wide vector loop exists once `MaterialTable` caches `imbalanceSide` (`99.4%` hit). Only 2-lane `@Vector(2, i32)` vs packed `i32` `Score` is tested.
- **Full eval hash table (`evalCache`):** Redundant with TT `static_eval` (and no donor uses one).
- **`ordering` (`105 ns/node`), `search` (`90 ns/node`), `tt` (`34 ns/node`), `runtime` `copyBlocks`/`chkstk` (`29 ns/node`), fake `makeMove`s, double qsearch SEE:** All Phase `C.1`/`C.2` — kept strictly out of `B.2.2` so `B.2` remains pure behavior-identical eval speed.

---

## 7. Prospective predictions (for `B.2.3` — frozen prior to `B.2.2` implementation)

- **Exact determinism & parity:** `bench 13` = **`23,533,118` nodes / EBF `2.830`** (exact bit-for-bit match across all platforms & universal tiers); `12,181/12,181` 42-field integer parity (`0` mismatches); `100%` mirror symmetry & warm/cold cache purity; `0` per-node heap allocations at 1T & 4T.
- **Standalone `ns/eval` (`12,181` positions, non-PGO `pext`):** `360.4 ns/eval` -> **`~260–285 ns/eval`** (`3.5–3.85 M eval/s`, matching or beating Stockfish `9587eeeb`'s `291–313 ns/eval`!).
- **Pooled PGO `pext` NPS (`B.2.3`, idle 5950X, `4+4` independent PGO builds):**
  - **Frozen `200`-position game cohort (`tools/nps_positions_v1.jsonl`, `186k` nodes, `Hash=64`):** **`+5.3%` to `+7.5%`** (`2,102,454` -> **`~2.21M–2.26M` NPS**, `475.6` -> **`~442–452 ns/node`**).
  - **`bench 13`:** **`+6.0%` to `+10.0%`** (`3,025,814` -> **`~3.21M–3.33M` NPS**, `330.5` -> **`~300–312 ns/node`**).
- **Strength / non-regression:** Exact identity (`bench 13 = 23,533,118`, PVs, and every evaluated position integer score unchanged) — zero behavioral change; per `docs/rules/gating.md` §2, an exact speed optimization closes on exact-parity + pooled NPS verification in `B.2.3` without an Elo SPRT (unless any deterministic mismatch occurs, which would reclassify it as a playing candidate).

---

## 8. Implementation handoff (`B.2.2` -> `I2`, `B.2.3` -> `V`)

### 8.1 `B.2.2` ticketed delivery sequence (each commit preserves exact `bench 13 = 23,533,118` and `12,181/12,181` parity)
1. **Ticket 1 (`Score` packing / `@Vector(2, i32)` + `square_distance` + `EvalContext.initInPlace`):**
   - Benchmark packed `i32` `Score` vs `@Vector(2, i32)` locally on `bench 13` + `eval_bench` (keeping outer `total`/`psq` overflow-safe `i32` lanes for 9-queen legal extreme positions); keep the faster exact variant.
   - Add comptime `[64][64]u8` `square_distance` table; replace `chebyshevDist` calls.
   - Switch `EvalContext.init` to `initInPlace` (eliminate 288-byte return-by-value & redundant zero-init).
2. **Ticket 2 (`MaterialTable` `4,096 × 32 B` + `endgame` gate):**
   - Add lossless 40-bit `piece_count` signature and worker-owned `MaterialTable` (`4,096 × 32 B` `align(64)` heap / `16`-entry inline fallback in `Sf11.State`, initialized in `initHeap`/`deinit`/`clear` alongside `PawnTable`).
   - Cache `npm`, `phase`, `imbalance`, `factor[2]`, `queens_mask`, `phase_bucket`, `endgame_dispatch` (`total_pieces <= 7` exact-signature bitmask), and `generalScaleFactor` piece-count flags; skip `endgame.recognize` when `!entry.endgame_dispatch`.
   - Verify warm-vs-cold `MaterialTable` purity across all `12,181` parity rows + `>= 16`-piece synthetic fallback test.
3. **Ticket 3 (Incremental `psq_stack` in `Sf11.State` via `eval.contract.Update`):**
   - Add comptime signed `[13][64]` `psq_table` (White POV: Black negated) and `psq_stack: [chess.types.max_ply + 2]Tapered` + `psq_keys: [chess.types.max_ply + 2]u64` + `ply: u16` in `Sf11.State`.
   - Implement `Sf11.refresh` and `Sf11.update` (handling quiet, capture, castling, en passant, promotion, promotion-capture, null move; `.backward` = `ply -= 1`); guard `evaluate()` with `if (state.psq_keys[state.ply] == pos.current.key)` (and `if (std.debug.runtime_safety)` assert exact equality with `computePsq(pos, p)`!).
   - Add a dedicated randomized make/unmake depth-3/4 incremental-vs-full `psq` test covering all special moves (castling, EP, promotions, underpromotions, captures, null moves, aborts).
4. **Ticket 4 (Exact `kingSide` & `piecesSide` ray guards + hoisted invariants + slim `weak_queen` + `PawnEntry` 2-slot Lane B & `winnable` flags):**
   - Add `rook_rays`/`bishop_rays` guards on `b1_rays`/`b2_rays` in `kingSide`; compute `attacks.bishop(sq, all_pawns)` at most once in `piecesSide(.bishop)` only when `king_ring` or `long_diagonal` can fire; hoist `outpost_bb`/`targets`/`blocked_center`; streamline `weak_queen` snipers.
   - Add 2-slot Lane B king-shelter micro-cache inside `PawnEntry._pad` (`@sizeOf(PawnEntry) == 128` comptime-asserted, offsets `0..83` unchanged!) and cache `pawns_both_flanks` + `passed_count` in Lane A `flags`.
5. **Ticket 5 (`PositionState.pinned` <-> `eval` `blockers_for_king` reuse when `checkers == 0`):**
   - When `pos.current.checkers == 0`: if `cache_pinned` is set and holds all-color `blockers_for_king[stm]`, reuse it directly in `EvalContext.initInPlace`; otherwise compute it and store into `pos.current.pinned` (`cache_pinned`), keeping `queries.pinnedPieces` (`& by_color[stm]`) and `checkers != 0` behavior 100% exact (`state.isConsistent` + `1,000`-pos differential perft verified!).
6. **Ticket 6 (Local qualification & post-`B.2.2` inline profile check):**
   - Verify `zig build lint`, `zig build test` (`Debug`, `ReleaseSafe`, `ReleaseFast`), `test-sf11-parity` (`12,181/12,181` 42-field exact parity, mirror symmetry, warm/cold purity, `played_hash == served_hash`, 1T/4T zero-alloc guard), exact `bench 13 = 23,533,118` / EBF `2.830`, `check_arch.py`, and re-run `tools/profile.py` to confirm `eval` share dropped as predicted!

### 8.2 `B.2.3` verification & gate handoff (`V`)
- Register the `B.2.3` speed-gate experiment (`MAN-E23` / `MAN-P01`) before building `B.2.3` pools.
- Run idle-5950X two-step pooled PGO `pext` NPS (`4+4` clean builds via `tools/nps_build_pool.py` + `tools/nps_read.py`) on **both** `bench 13` AND the frozen `200`-position game cohort (`tools/nps_positions_v1.jsonl`, `186k` nodes, `Hash=64`), plus updated cross-engine `ns/node` comparison vs `SF16-HCE`, `Basilisk`, and `Rarog`.
- Accept on exact `bench 13 = 23,533,118` parity + pooled 200-pos PGO NPS `>= +0.5%` with 95% CI > 0 (expected `+5.3%` to `+7.5%`).
