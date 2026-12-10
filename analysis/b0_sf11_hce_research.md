# B.0 — HCE structural rebuild investigation and `sf_11` (`9587eeeb`) parity handoff

- **Leaf / State / Class:** `B.0` -> `CLOSED`; `B.1.1` -> `READY_FOR_IMPLEMENTATION` (`I2`)
- **Work classification:** `research/diagnosis`, `experiment design`, `documentation/provenance`
- **Date:** 2026-12-07
- **Head audited:** `8ed0325` (`master` / `b0-sf11-hce-research`, Zig `0.17.1`, `bench 13` = `16,195,477` / EBF `2.807`, 200-pos PGO NPS `1,875,320`)
- **Primary donor audited:** Stockfish `9587eeeb5ed29f834d4f956b92e0e732877c47a7` (`sf_11`, final pre-NNUE classical master) vs `6a8767a0` (`sf_16`, final classical HCE commit before removal)

Labels: **evidence** is measured directly on binaries or source; **inference** interprets measured evidence; **hypothesis** is prospective; **decision** is fixed for implementation.

---

## 1. Decision needed

Fix the complete engineering, mathematical, cache, schema, and parity contract required to open `B.1.1` (`I2`, whole `sf_11` `9587eeeb` classical HCE rebuild behind a compile/build switch at exact integer parity, zero Texel) and `B.1.2` (`V`, independent `R2` review, output-scale check, and wide seed-value SPRT), while designing `PawnEntry`, `MaterialInfo`, and feature-vector schema v2 so Phase D's six interpretable relational HCE families (`D.4.2`–`D.4.4`) and multi-cycle refit controls plug in cleanly without cache invalidation bugs or schema redesign.

---

## 2. Known evidence

### 2.1 Existing Manta Phase A baselines and predecessor evidence
- **Manta `A.6.2` baselines (`MAN-A01`–`MAN-A03`, 5950X, 0 Manta faults):**
  - Equal-time 1T 7-engine pool (`3+0.03`, 2,800g): `1.03%` clean (`6-45-2720`), 200-pos pooled PGO `pext` NPS `1,875,320`, HCE microbenchmark `5.128M eval/s`.
  - Fixed-node `50k` deficit (`MAN-A03`, 1,200g): **`-676.1 ± 120.4` Elo** (`-4.72` plies) vs `SF16-HCE`, **`-645.6 ± 84.5` Elo** (`-2.67` plies) vs `Rarog-2.8.0`, **`-507.0 ± 69.3` Elo** (`-3.39` plies) vs `Basilisk-1.11.0`.
- **Predecessor `sf_11` vs `sf_16` equal-node parity (`docs/DONOR_ARCHITECTURE_RESEARCH.md` §1.2–§1.3):**
  - Dual-host equal-node test (Basilisk `BAS-O09`, 3,000g per search): `sf_16` vs `9587eeeb` = `-3.7 [-10.9, +3.5]` Elo in `sf_16`'s search and `-1.6 [-9.4, +6.1]` in `9587eeeb`'s search (statistically indistinguishable).
  - Compact-kernel test (Rarog `RAR-O13`, 186k nodes): `sf_16` `+80.3 ± 10.8` vs `sf_11` `+74.4 ± 10.6` Elo, with `sf_11` running `~4%` faster NPS (`1.114M` vs `1.068M`).
  - Whole-unit synergy (Basilisk `BAS-O14`): individual classical families summed to `+39.6` Elo while all 7 jointly gained `+162.8 ± 13.9` Elo; donor seeds inside Basilisk's search gained `+99.8 [+91.5, +108.3]` Elo (`BAS-M25`).

### 2.2 New B.0 empirical measurements on Manta's own game population
Measured locally (untracked `/local/` reference binaries built from unmodified `9587eeeb` and local `SF16-HCE` with `Use NNUE=false`, paired against Manta head `8ed0325` `MAN-E19`) over:
- **Dataset A:** `tools/nps_positions_v1.jsonl` (`200` frozen game positions, `191` non-check, `184` non-specialized).
- **Dataset B:** `23,811` quiet non-check positions sampled from all `3,612` zero-adjudication Manta self-play games (`MAN-B01`, `local/tools/results/man-b01-sprt/games.pgn`), spanning `1,806` unique opening `start_id`s (`45+`: `6,305`; `25-44`: `6,666`; `10-24`: `6,391`; `0-9`: `4,449`; `22,004` general non-specialized rows).
- **Dataset B3 (three-way subsample):** `2,400` stratified rows (`2,164` general non-specialized) evaluated across `MAN-E19`, `sf_11` (`9587eeeb`), and `sf_16` (`6a8767a0`, `Use NNUE=false`), all at `rule50 = 0`, `Contempt = 0`.

1. **Cross-entropy deficit (`nats`, `start_id`-clustered 1,000-resample 95% CI, negative = better):**
   - Full `MAN-B01` general set (`n = 22,004`):
     - `MAN-E19`: `0.485127` (`one-K`) / `0.482153` (`k-phase`).
     - `sf_11` (`9587eeeb`): `0.469165` (`one-K`) / `0.464519` (`k-phase`).
     - **`sf_11 - MAN-E19` (`one-K`):** **`-159.62e-4 nats`** `[-195.68, -125.98]e-4`.
     - **`sf_11 - MAN-E19` (`k-phase`):** **`-176.34e-4 nats`** `[-207.31, -145.07]e-4` (`> 11σ`).
     - Per-band `k-phase` deficit (`sf_11 - MAN-E19`):
       - `45+` (`n = 6,305`): **`-239.23e-4`** `[-304.54, -173.04]e-4`
       - `25-44` (`n = 6,666`): **`-125.11e-4`** `[-181.42, -62.58]e-4`
       - `10-24` (`n = 6,094`): **`-154.99e-4`** `[-201.03, -112.57]e-4`
       - `0-9` (`n = 2,939`): **`-201.87e-4`** `[-276.38, -136.44]e-4`
   - Three-way stratified set (`n = 2,164`):
     - `MAN-E19` `k-phase`: `0.476135`
     - `sf_11` (`9587eeeb`) `k-phase`: `0.461454` (`-146.81 [-219.62, -72.34]e-4` vs `MAN-E19`)
     - `sf_16` (`6a8767a0`) `k-phase`: `0.460957` (`-151.78 [-226.85, -75.97]e-4` vs `MAN-E19`)
     - **`sf_16` vs `sf_11` (`k-phase`):** **`-4.98 [-22.29, +11.68]e-4` nats — statistically indistinguishable (`p > 0.5`).**
   - Correlation and disagreement (`|v| <= 1000 cp`, `n = 2,018`):
     - `r(sf_11, sf_16) = 0.9929` (`0.00%` opposite-sign disagreements `>= 50 cp`; `r = 0.9911` on `nps_positions_v1`). Note `sf_16` UCI display normalizes by `~328` units (`a(m)`) vs `sf_11`'s `PawnValueEg = 206`, creating pure scale display shift (`MAE = 75.6 cp` before re-normalization).
     - `r(MAN-E19, sf_11) = 0.9196` (`2.08%` opposite-sign disagreements `>= 50 cp`; only `r = 0.8580` on `nps_positions_v1`, with `300–350 cp` middlegame king-safety/structure swings).
   - **Root structural cause found in `src/eval/hce_params.zig`:** Step 5.3.12 seeded several raw `9587eeeb`-scale constants (`~206 units/pawn`: `threat_by_safe_pawn = {171, 93}`, `pawnless_flank = {-17, -95}`, `trapped_rook = {-54, -13}`, `weak_queen = {-54, -15}`, `king_blocker_danger = 98`) directly into Manta's `100 cp/pawn` evaluator alongside `MAN-E19`'s unfitted nonlinear king-danger curve (`king_danger_divisor = 640`), missing material imbalance (`MAN-E07` rejected), flat `space_bonus = 1`, and `mob_q_eg` reaching `+324`.

2. **Output-scale calibration (`sf_11` internal units -> Manta search centipawns, `n = 22,004` general rows):**
   - `MAN-E19` `one-K`: `k = 0.006521` (`K400 = 2.6085`); `sf_11` `one-K`: `k = 0.003664` (`K400 = 1.4657`, `K206 = 0.7548`).
   - Phase slope confirmation (mirrors `BAS-E63` single-K trap): `sf_11` `k-phase` steepens `1.98×` from MG (`K206 = 0.4936`) to EG (`K206 = 0.9753`), whereas `MAN-E19` steepens `1.74×` (`K400`: `1.8307` MG -> `3.1826` EG).
   - Candidate fixed conversion gauges (`cp = @divTrunc(v * S, 1024)`):

   | Gauge `S / 1024` | Basis | `TT [-255,+255]` coverage | `med\|v\|` (cp) | `p90\|v\|` (cp) | `1 EG Pawn` (`206`) | `Tempo` (`28`) |
   |---|---|---:|---:|---:|---:|---:|
   | `MAN-E19` (current) | Production baseline | `68.7%` | `150.0` | `706.0` | `100` | `15` |
   | `471 / 1024` (`0.460`) | Trimmed OLS slope | `70.5%` | `130.6` | `601.5` | `94` | `12` |
   | `497 / 1024` (`0.485`) | Canonical `100 / 206` (`score.zig`) | `69.6%` | `137.0` | `634.0` | `100` | `13` |
   | **`512 / 1024` (`0.500`)** | **Selected fixed gauge (`B.1.1`)** | **`68.7%`** | **`142.0`** | **`654.0`** | **`103`** | **`14`** |
   | `575 / 1024` (`0.562`) | Unattenuated `k_sf11 / k_man` | `65.4%` | `159.0` | `734.0` | `115` | `15` |
   | `1024 / 1024` (`1.000`) | Unscaled raw `sf_11` units | `46.0%` | `284.0` | `1308.0` | `206` | `28` |

   - **Inference:** Unscaled `sf_11` (`S = 1024`) drops Manta's current 9-bit TT `static_eval` (`src/search/tt.zig:292`, `[-255, +255]`) coverage from `68.7%` to `46.0%` and doubles effective scores against frozen `MAN-S29` pruning margins (`reverse_futility_margin = 68`, `probcut_margin = 103`, `quiet_futility_unit = 100`, `qsearch_delta_cushion = 122`). Conversely, `k_sf11 / k_man = 0.562` (`S = 575`) is biased upward by errors-in-variables attenuation on noisier `MAN-E19` (`r = 0.92`) and pushes a queen advantage (`1,506 cp`) above Manta's `endgame_kbnk` (`1,450 cp`). **`S = 512 / 1024` (`0.500`)** matches `MAN-E19`'s exact `68.7%` TT cache coverage, keeps `med|v|` (`142` vs `150`) and `Tempo` (`14` vs `15`) aligned, keeps `1 EG pawn = 103 cp` aligned with `src/score.zig` (`units_per_pawn = 100`) and `src/eval/endgame.zig` tiers, and sits cleanly within `3%` of Stockfish's canonical `100/206`.

3. **Operational census of `sf_11` vs Manta `endgame.zig` on `MAN-B01` (`n = 23,811`):**
   - `sf_11` `LazyThreshold1` (`1400`) fires: `1,577` (`6.62%`; `2/191 = 1.0%` on `nps_positions_v1`).
   - `sf_11` specialized eval (`spec = 1`): `1,807` (`7.59%`).
   - Manta `endgame.zig` `.value`: `945` (`3.97%`) — **100% subset of `sf_11` `spec = 1`**. The `862` rows where `sf_11` fires `spec = 1` and Manta `endgame.zig` returns `null` are **100% `is_KXK` with pawns on the strong side** (`842` with `<= 7` men, `20` with `> 7` men), because `src/eval/endgame.zig:88,168` restricts `kxkMaterial` to `strong.pawn == 0` and `<= 7` men whereas `9587eeeb:src/material.cpp:144` fires `is_KXK` whenever `!more_than_one(their_pieces) && npm(us) >= RookValueMg`.
   - `sf_11` registered specialized scaling functions (`KRPKR`, `KRPKB`, `KBPKB`, `KBPKN`, `KBPPKB`, `KRPPKRP` — where `9587eeeb:src/material.cpp:236-240` returns early leaving `imbalance = 0`): `283` (`1.19%`).
   - Manta `endgame.zig` `.scale`: `318` (`1.34%`).
   - `sf_11` `Material::Entry` pawnless scale factors (`0 / 4 / 14`, `material.cpp:280-286`): `1,204` (`5.06%`).
   - Strictly silent rows excluding `entry_sf != 64`: `20,482` (`86.02%`). Including `Material::Entry`'s 2-line pawnless scale factors (`0 / 4 / 14`) inside the rebuilt evaluator pushes layer-silent whole-value parity to **`~91.1%`** (`> 90%` floor).

### 2.3 Same-search HCE deficit decision (Value of Information)
- **Decision:** Do **not** build a throwaway C++-calls-Zig Stockfish FFI bridge before `B.1.1`.
  - **Evidence & rationale:** (1) `sf_11` vs `sf_16` equal-node parity is already established in `BAS-O09` (`-1.6` / `-3.7` Elo), `RAR-O13` (`+74.4` vs `+80.3`, `sf_11` `4%` faster), and our three-way `MAN-B01` static read (`-4.98 [-22.29, +11.68]e-4` nats, `r = 0.9929`). (2) `MAN-E19`'s static deficit against `sf_11` (`-176.34e-4` nats, `4×` larger than Basilisk's `-44e-4` where `sf_11` seeds won `+99.8` Elo in Basilisk's own search) leaves no plausible regime in which a bridge run changes `B.1.1`'s decision. (3) In `B.1.2`, gating the completed `-Deval-rebuild=true` binary against `MAN-E19` inside **Manta's exact search** (`3+0.03` wide SPRT + a `50k` fixed-node paired read matching `MAN-A03`'s protocol) measures the exact same-search HCE deficit directly on Manta's own search with zero bridge distortion or wasted code.

---

## 3. Unknowns

1. **Same-search Elo magnitude inside Manta's pre-Phase-C search (`MAN-S29`/`MAN-S36`):** Manta's `MAN-S36` search has `EBF = 2.807` and margins fitted to `MAN-E19`. While static loss predicts a large gain (`+60` to `+160` Elo), the exact realized gain inside `MAN-S36` at `S = 512` is unmeasured until `B.1.2`.
2. **Pre-`B.2` evaluator throughput of scalar `sf_11` in Zig:** `B.1.1` prioritizes exact integer parity before `B.2.1`/`B.2.2` adds incremental material/PST, cache sizing, single-pass `kingBlockers`, and targeted SIMD. Exact `B.1.1` NPS change vs `MAN-E19` (`1,875,320` NPS) is measured in `B.1.2` and profiled in `B.2.1`.
3. **Interaction of `sf_11` `MaterialEntry` pawnless `0/4/14` scaling with `MAN-S36` search and `endgame.zig`:** `B.1.1` carries `sf_11`'s `0/4/14` pawnless factor on layer-silent rows (zeroing only `npm_us < RookValueMg` like `KBK`/`KNK`/`KBKB`/`KNKN` where Manta's `clampUnwinnable` already zeroes, and scaling `KRKB`/`KRKR` etc. by `4/64` or `14/64`). Any conversion shortfall in rare pawnless endings is audited by `conversion_audit.py` in `B.1.2` and resolved systematically under Syzygy truth in `D.3`.

---

## 4. Hypotheses

- **H1 (Selected — whole `sf_11` `9587eeeb` parity rebuild at `S = 512` behind `-Deval-rebuild=true`):** Porting all seven classical `sf_11` families, imbalance, `winnable`, general/pawnless scale factors, and both lazy exits as one exact-parity unit (keeping Manta's `endgame.zig`, `clampUnwinnable`, `scaleByRuleFifty`, and `see_values`) captures `sf_11`'s coupled positional synergy, keeps `MAN-S29` search margins and `TT [-255,+255]` well-calibrated, passes a wide `[0, 10]` SPRT decisively in `B.1.2`, and establishes Stockfish's classical scale ahead of Phase C.
- **H2 (Rejected — incremental family porting on `MAN-E19`):** Refuted by `BAS-O14` (`+39.6` sum vs `+162.8` joint), `BAS-O15`, `RAR-O07`, and our finding that `MAN-E19` already mixes incompatible `100 cp` and `206 u` scales across families.
- **H3 (Rejected — direct `sf_16` `6a8767a0` parity target):** `sf_16` breaks position purity via search-coupled `bestValue` lazy thresholds (`evaluate.cpp`), removes `Tempo`, damps through an NNUE-shared wrapper, runs `~4%` slower, and reads statistically level with `sf_11` (`-4.98 [-22.29, +11.68]e-4` nats, `r = 0.9929`). Its three classical additions (`DoubledEarly`, `KingOnFile`, two-phase imbalance) remain clean Phase D/F candidates.
- **H4 (Rejected — unscaled `sf_11` internal units `S = 1024` into `MAN-S29`):** Collapses `TT [-255,+255]` coverage from `68.7%` to `46.0%` and doubles eval relative to frozen `MAN-S29` margins, risking severe over-pruning in `B.1.2`.

---

## 5. Mandatory chess-domain reasoning & The Four Questions

1. **Chess / evaluation mechanism:** Classical chess evaluation relies on tightly co-adapted interactions between piece-square tables, second-degree material imbalance, pawn-structure/king-shelter caches, mobility areas (excluding blocked/low-rank pawns, king/queen, pinned king blockers, and enemy pawn attacks), square-law king danger moderated directly by signed middlegame shelter (`-6 * mg(shelter) / 8`), threat maps, king-proximity and path-safety passed pawns, occupancy-weighted central space, and `winnable` complexity + endgame scale factors. Replacing `MAN-E19` whole eliminates internal scale mismatch (`100 cp` vs raw `206 u` constants) and captures these cross-family synergies.
2. **Producers, state, and consumers (verified against `src/`):**
   - **Board facts (`src/chess/position.zig`, `src/chess/state.zig`, `src/chess/queries.zig`):** `PhysicalPosition` (`board`, `by_type`, `by_color`, `piece_count`, `king_square`) and `PositionState` (`72 B`: `pawn_key`, `castling_rights`, `rule50`, `checkers`, lazy `pinned`/`blockers_for_enemy_king`). Note: `PositionState` currently caches `pinned` only for `side_to_move` (`src/chess/state.zig:86`), whereas `sf_11` reads `blockers_for_king(WHITE)` and `blockers_for_king(BLACK)` (sliders of `Them` pinned/blocking `Us`'s king, regardless of blocker color! Verify carefully: `9587eeeb:src/position.cpp` `blockers_for_king(c)` includes BOTH own and enemy pieces blocking enemy sliders against `c`'s king, used in `mobilityArea[Us]`, `pieces()`, and `king()`!). `B.1.1` MUST compute `sliderBlockers(pos, enemy_sliders, king_sq)` matching `9587eeeb` identically (NOT reusing `queries.pinnedPieces` which filters to own pieces only!).
   - **Evaluator state & worker lifecycle (`src/eval/hce.zig`, `src/engine/runtime.zig:847-851`, `src/engine/bench.zig:177-181`, `tools/eval_bench.zig:47`):** Currently `var evaluator_state: eval.hce.Hce.State = .{};` is **stack-allocated per `go` / per bench position**! Moving to a full `PawnTable` requires worker-owned heap storage (`WorkerState` / `Helper` in `runtime.zig`, `bench.zig` outer loop) with a small inline fallback (`16` entries, `2 KiB`) inside `Hce.State` so stack-only unit tests never overflow Windows' `1 MiB` thread stack and per-node search allocates **zero** bytes (`A.6.1` guard).
   - **Search consumers (`src/search/baseline.zig`, `src/search/tt.zig`, `src/search/params.zig`, `src/search/ordering.zig`):**
     - `baseline.zig:434,1255,1516,3423,5341` call `binding.evaluate(value).raw()` (never in check in search, though standalone `evaluate()` callers/tests may pass in-check positions -> `B.1.1` handles in-check safely outside the parity fixture or asserts/falls back cleanly; see §8.1).
     - `baseline.zig:5341-5368` stores `table_eval` in `tt.zig` (9-bit `[-255, +255]`, `tt.zig:292`), computes `improving = table_eval > static_evals[ply - 2]`, and applies `MAN-S29` pruning margins (`params.zig`).
     - `baseline.zig:2188,2261,3576,3594,3619` and `ordering.zig:938` call `binding.seeAtLeast(value, move, threshold)` reading `Evaluator.see_values`. Keeping `see_values` unchanged at `MAN-E19`'s centipawn values (`84, 323, 364, 514, 1085, 0`) in `B.1.1` keeps search SEE pruning isolated from the evaluator swap.
   - **Endgame, score & WDL consumers (`src/eval/endgame.zig`, `src/score.zig`, `src/uci/session.zig`):** `endgame.zig` owns 17 exact-signature recognizers; `score.zig` owns `ordinary_max_raw = 31,487` and `WdlModel`; `src/eval/hce.zig` owns `clampUnwinnable` and `scaleByRuleFifty(60..100)`.
   - **Offline fitting & diagnostics (`src/eval/fit.zig`, `src/eval/trace.zig`, `tools/hce_fit.zig`, `tools/eval_residual.zig`, `tools/eval_bench.zig`, `tests/eval_invariants.zig`, `tests/eval_reference.zig`).**
3. **Legal-position, terminal, draw/history, and special-move consequences:**
   - Static evaluation remains a pure function of board + side to move + castling rights (plus `rule50 > 60` damping at the final boundary); never reads search root score, contempt, or repetition history.
   - Never returns mate, tablebase, or proven-draw verdicts (`|raw| <= 9,999` on general paths; `|raw| <= ordinary_max_raw` on `endgame.zig` `.value` paths).
   - Castling rights affect both `PawnEntry.king_safety` shelter lookahead (`SQ_G1`/`SQ_C1` relative) and `TrappedRook` (`1 + !castling_rights(Us)`).
   - En passant square is ignored by static eval (as in both `MAN-E19` and `9587eeeb`).
   - Exact color+rank mirror symmetry holds on 100% of positions, including `t == 0`, overrides, and unwinnable clamps.
4. **Score, bound, and provenance assumptions:**
   - All internal arithmetic runs in exact `sf_11` (`9587eeeb`) `i32` integer units (`mg`, `eg` kept as separate `i32`, avoiding 16-bit packed-Score wrap on synthetic multi-queen boards) until one explicit conversion `@divTrunc(v * 512, 1024)`.
   - Keeping Manta's `scaleByRuleFifty(60..100)` guarantees `evaluate()` is 100% undamped for `rule50 <= 60`, preserving TT `static_eval` coherence until Phase `C.1` splits `evaluateUndamped` / `evaluate`.
5. **Expected node, branch, cache, allocation, and thread behavior:**
   - Zero heap allocation, locks, I/O, or shared atomics in `evaluate()`.
   - Worker-local `PawnTable` (`8,192` × `128 B` = `1.0 MiB` per worker, 64B-aligned) allocated once at worker/bench initialization; stack-only `Hce.State = .{}` defaults to a `16`-entry inline buffer (`2 KiB`) so unit tests stay stack-safe on Windows.
   - First cache line (`64 B`) of `PawnEntry` holds 100% of Lane A (`key`, `scores`, `passed_pawns`, `pawn_attacks`, `pawn_attacks_span`), so `LazyThreshold1` exits touch one single cache line.
   - Single-threaded determinism (`bench 13`) is preserved identically when `-Deval-rebuild=false` (`16,195,477`) and deterministic per commit when `-Deval-rebuild=true`.
6. **Why the change improves strength:** Eliminates `MAN-E19`'s mixed-scale distortions and captures `sf_11`'s coupled classical structure (`-176.34e-4` nats `k-phase` loss improvement across all four material bands) while putting Manta directly on Stockfish's classical scale ahead of Phase `C` search rebuild.
7. **Falsifiers:**
   - **Hard parity falsifier (`B.1.1`):** Any single differing integer on any of the 38 reference fields across `>= 12,000` fixture rows (outside listed departures), any mirror-symmetry failure, any warm-vs-cold cache mismatch, any `-Deval-rebuild=false` `bench 13` drift from `16,195,477`, or failure of the `+1` seed-mutation check fails `B.1.1`.
   - **Strength falsifier (`B.1.2`):** Wide `[0, 10]` nElo SPRT accepting `H0` (or `50k` fixed-node seed read `< +30` Elo) returns `Phase B` to `RESEARCH` before retiring `MAN-E19`.

---

## 6. Complete `sf_11` (`9587eeeb`) audit and exact composition contract

### 6.1 Donor audit (`9587eeeb` vs `6a8767a0`)
Audited directly via `git -C d:\code\stockfish show 9587eeeb:src/{evaluate.cpp,pawns.cpp,material.cpp,psqt.cpp,types.h,bitboard.h,endgame.cpp}`:

- **Units & phase (`types.h`, `material.cpp`):**
  - `PawnValueMg = 124`, `PawnValueEg = 206`, `KnightValueMg = 781`, `KnightValueEg = 854`, `BishopValueMg = 825`, `BishopValueEg = 915`, `RookValueMg = 1276`, `RookValueEg = 1380`, `QueenValueMg = 2538`, `QueenValueEg = 2682`, `Tempo = 28`.
  - Fixed reference `NPM` weights (`{781, 825, 1276, 2538}`) drive `phase`, `LazyThreshold1/2`, `SpaceThreshold`, `winnable`, `general_scale_factor`, and `MaterialEntry` pawnless scaling — decoupled from fitted material slots in Phase D.
  - `npm = clamp(npm_w + npm_b, 3915, 15258)`; `phase = @divTrunc((npm - 3915) * 128, 15258 - 3915)` (`0..128`).
- **Lazy exits (`evaluate.cpp:120-121,890-895,914-915`):**
  - `lazy_skip(T)`: `@divTrunc(@abs(mg + eg), 2) > T + @divTrunc(npm_w + npm_b, 64)`.
  - Exit 1 (`L1 = 1400`) after `psq + imbalance + pawns`.
  - Exit 2 (`L2 = 1300`) after `pieces + mobility + king + passed`, skipping `threats + space`.
  - Both jump directly to `winnable(score)`.
- **Critical `9587eeeb` subtleties that must match to the bit:**
  1. **`blockers_for_king(Us)`** (`initialize`, `pieces`, `king`): includes **all** pieces (own AND enemy) blocking enemy rook/bishop/queen rays to `king_sq[Us]`, NOT just own pinned pieces! Specifically, `pieces()` checks `if (blockers_for_king(Us) & s) b &= line_bb(ksq[Us], s);` (here `s` is an own piece, so it matches own pins), `mobilityArea[Us]` excludes `blockers_for_king(Us)` (note: own pawns/pieces blocking enemy sliders cannot move off the ray), and `king()` counts `98 * popcount(blockers_for_king(Us))` (counts **both** own pinned defenders and enemy discovered-check blockers in front of `Us`'s king — `9587eeeb:src/position.cpp` `slider_blockers` returns all blockers regardless of color!).
  2. **Bishop/Rook x-ray attacks (`evaluate.cpp:326-328`):** Bishops see through **both** queens (`occupied ^ all_queens`); Rooks see through **both** queens and **own** rooks (`occupied ^ all_queens ^ own_rooks`).
  3. **`kingRing[Us]` (`evaluate.cpp:295-303`):** Clamped `s = (clamp(file, B..G), clamp(rank, 2..7))`, `kingRing[Us] = king_attacks(s) | s`; `kingAttackersCount[Them]` is initialized to `popcount(kingRing[Us] & pawn_attacks[Them])` **BEFORE** removing `dblAttackByPawn` (`kingRing[Us] &= ~dblAttackByPawn`)!
  4. **`Shelter` & `Storm` (`pawns.cpp:292-355`):** Excludes pawns strictly behind `ksq` (`~forward_ranks(Them, ksq)`), excludes own pawns attacked by enemy pawns (`& ~pawnAttacks[Them]`), uses `frontmost_sq(Them, b)` (i.e., **rear-most** pawn from `Us`'s POV, closest to `Us`'s back rank!), starts at `(5, 5)`, compares castled `G1`/`C1` shelter by `mg` strictly (`>`), and subtracts `make_score(0, 16 * minPawnDist)` (default `6`, `1` if adjacent to king).
  5. **Pawn structure (`pawns.cpp:159-259`):** `blockedCount` counts `shift<Up>(ourPawns) & (theirPawns | doubleAttackThem)` summed across both colors; `backward` is `!(neighbours & forward_ranks(Them, s + Up)) && (leverPush | blocked)`; `passed` has 3 clauses (levers only; push-levers outnumbered by phalanx; rank>=5 single front blocker with safe supported push), refined in `passed()` for blocked candidates via `helpers`; `Connected` truncates `v * (r - 2) / 4` toward zero in signed C++ integer division (`@divTrunc`).
  6. **King danger (`evaluate.cpp:451-545`):** `b1`/`b2` rook/bishop check rays from `ksq` x-ray through **own** queen (`occupied ^ own_queens`); `queenChecks` excludes `attackedBy[Us][QUEEN] | rookChecks`; `bishopChecks` excludes `queenChecks`; `kingDanger` subtracts `6 * mg(shelter_score) / 8` (`@divTrunc`) and `4 * kingFlankDefense` and adds `3 * kingFlankAttack * kingFlankAttack / 8` (`@divTrunc`); if `kingDanger > 100`, subtracts `make_score(@divTrunc(kd * kd, 4096), @divTrunc(kd, 16))`.
  7. **Passed pawns (`evaluate.cpp:652-737`):** `king_proximity` capped at `5`; `w = 5 * r - 13`; `((king_proximity(Them, blockSq) * 19) / 4 - king_proximity(Us, blockSq) * 2) * w` (note integer `@divTrunc` BEFORE subtracting `2 * prox_us` and BEFORE multiplying by `w`!); `r != RANK_7` subtracts `king_proximity(Us, blockSq + Up) * w`; `bb = forward_file(Them, s) & (rooks | queens)` (rooks/queens **behind** the passer!).
  8. **Space (`evaluate.cpp:746-776`):** Exits if `npm_w + npm_b < 12222`; `behind` is `ourPawns | shift<Down>(ourPawns) | shift<Down*2>(ourPawns)` (Wait: note `9587eeeb:765-766`: `behind |= shift<Down>(behind); behind |= shift<Down+Down>(behind);` -> that covers `0, 1, 2, AND 3` squares behind our pawns!! Match `9587eeeb`'s exact 2-shift cascade!). `weight = count(Us, ALL_PIECES) - 3 + min(blockedCount, 9)`; `mg = @divTrunc(bonus * weight * weight, 16)`.
  9. **Winnable (`evaluate.cpp:784-860`):** `outflanking` can be negative (signed `file_dist - rank_dist`); `u = sign(mg) * clamp(complexity + 50, -abs(mg), 0)`; `v = sign(eg) * max(complexity, -abs(eg))`; `strongSide = if (eg > 0) .white else .black`; taper uses `@divTrunc(mg * ph + @divTrunc(eg * (128 - ph) * sf, 64), 128)` (note exact C++ precedence: `eg * (128 - ph) * sf / 64` truncates BEFORE adding to `mg * ph`, then final `/ 128` truncates!).
  10. **Imbalance early-return side effect (`material.cpp:234-240`):** `9587eeeb` returns before computing `imbalance` when one of the 6 exact scaling functions (`KRPKR`, `KRPKB`, `KBPKB`, `KBPKN`, `KBPPKB`, `KRPPKRP`) is registered. We explicitly compute the polynomial on **all** material sets (Listed Departure #5 below) and mark those 6 via the fixture's `registered` column.
- **Deferred `sf_16` (`6a8767a0`) classical additions (NOT ported in `B.1.1`; tracked as Phase D/F candidates):** `DoubledEarly`, `KingOnFile`, and two-phase `QuadraticOurs`/`QuadraticTheirs`.

### 6.2 Exact evaluation composition & listed departures (`B.1.1`)
Inside the rebuilt evaluator (`-Deval-rebuild=true`), all arithmetic stays in exact `sf_11` integer units until step 9:

1. **In-check guard:** Search never calls `evaluate()` in check; if a standalone caller passes `pos.current.checkers != 0`, evaluate using the exact same pipeline (note `sf_11` asserts `!pos.checkers()` only as a caller precondition; no function crashes in check except `evaluate` parity fixture excludes in-check rows).
2. **Endgame value override check (`src/eval/endgame.zig`):** If `endgame.recognize(pos)` returns `.value` (`KXK`, `KBNK`, `KNNK`, `KNNKP`, `KPK`, `KQKP`, `KQKR`, `KRKB`, `KRKN`, `KRKP`), skip full HCE and return `known.white_value` (already in Manta cp; turn to STM, apply `clampUnwinnable`, apply `scaleByRuleFifty`, **no** `sf_11` tempo added). *Benefit:* also gives early endgame exit ahead of `B.2.2`!
3. **Start (`MaterialInfo` + `psq`):** Compute `psq` (sum of `material + 64-sq PST`), `imbalance` (always polynomial, even on the 6 registered endings), `phase` (`0..128`), `npm[2]`, and `material_sf[2]` (`0 / 4 / 14 / 64` pawnless rule from `material.cpp:280-286`).
4. **Pawns:** Probe `PawnTable` -> `score += pe.scores[W] - pe.scores[B]`.
5. **Lazy exit 1:** If `lazy_skip(1400)` -> jump to Step 8 (`winnable`).
6. **Main families:** `initialize<W/B>()`, `pieces<W/B, N/B/R/Q>()`, `mobility[W] - mobility[B]`, `king<W>() - king<B>()`, `passed<W>() - passed<B>()`.
7. **Lazy exit 2:** If `lazy_skip(1300)` -> jump to Step 8 (`winnable`). Else add `threats<W/B>() + space<W/B>()`.
8. **Winnable & scale factor:**
   - Compute `complexity`, adjust `mg += u`, `eg += v`.
   - `strong = if (eg > 0) .white else .black`.
   - Check Manta `endgame.recognize(pos)` for `.scale` (`KBPKB`, `KBPKN`, `KBPPKB`, `KPKP`, `KRPKB`, `KRPKR`, `KRPPKRP`):
     - If `.scale` fired and `eg != 0` and (`known.strong_side == null or known.strong_side.? == strong`): `sf = known.factor` (already out of `64`).
     - Else if `material_sf[strong] != 64`: `sf = material_sf[strong]` (`0`, `4`, or `14`).
     - Else: `sf = general_scale_factor(pos, pe, strong)`.
   - Taper in exact `sf_11` integer arithmetic:
     `v = @divTrunc(mg * ph + @divTrunc(eg * (128 - ph) * sf, 64), 128)`.
9. **Scale conversion & Tempo (no grain):**
   - `white_cp = @divTrunc(v * conversion_s, 1024)` (`conversion_s = 512`).
   - `tempo_cp = @divTrunc(@as(i32, params.tempo) * conversion_s, 1024)` (`28 * 512 / 1024 = 14`).
   - `stm_cp = (if (pos.side_to_move == .white) white_cp else -white_cp) + tempo_cp`.
10. **Bounds, unwinnable clamp & rule-50 damping:**
    - Clamp non-override score to `[-9_999, +9_999]` (`general_eval_clamp = 9_999`, strictly inside `ordinary_max_raw = 31,487` and below `KNOWN_WIN = 10,000`).
    - Apply Manta's `clampUnwinnable(pos, stm_cp)` (zeroes any positive advantage held by a side that lacks mating material — runs AFTER tempo so unwinnable positions cannot get `+14 cp`!).
    - Apply Manta's `scaleByRuleFifty(clamped, pos.current.rule50)` (`60..100` linear ramp -> undamped for `rule50 <= 60`).

**Seven explicit listed departures from raw `9587eeeb`:**
1. **No 16-unit grain** on the served search score (parity checks both exact `v` pre-grain and `((v/16)*16)*stm + 28 == sf9587_evalraw`).
2. **Single converted tempo** (`@divTrunc(tempo * 512, 1024) = 14 cp`), omitted on `endgame.zig` `.value` overrides and zeroed by `clampUnwinnable` when unwinnable.
3. **Fixed reference `NPM` piece values** (`{781, 825, 1276, 2538}`) separate from linear material slots.
4. **No Chess960 `CorneredBishop`** (standard chess only until `H.2`; listed as structurally unreached).
5. **Imbalance polynomial computed on all material sets** (does not replicate `material.cpp:236-240`'s early-return zero on the 6 registered scaling functions; fixture `registered` column isolates those 6 from imbalance/total parity).
6. **Manta `endgame.zig` stands in for `endgame.cpp`** (all 10 value + 7 scale recognizers kept, plus `clampUnwinnable`; `MaterialEntry`'s 2-line pawnless `0/4/14` scaling is retained on layer-silent rows).
7. **Manta `scaleByRuleFifty(60..100)`** replaces `9587eeeb`'s `(100 - rule50) / 100` so `rule50 <= 60` stays undamped for TT `static_eval`; both agree identically at `rule50 = 0`.

---

## 7. `PawnEntry`, `MaterialInfo`, and Feature-Vector Schema v2 (Phase D Relational HCE Ready)

To support Phase D's six classical relational HCE families (`D.4.2`–`D.4.4`: material-sloped tempo, own/enemy pawn pairs, own+enemy king-to-pawn & king-wing pawn pairs, queen-split mobility, king-wing piece placement, and material-regime / multi-stage phase PST corrections) with **zero cache redesign and zero schema break**, `B.1.1` builds the following concrete contracts:

### 7.1 `PawnEntry` — 128-byte, 64-byte-aligned, three-lane validity contract
```zig
pub const Tapered16 = struct {
    mg: i16 = 0,
    eg: i16 = 0,
};

pub const PawnEntry = struct {
    // --- Cache Line 0 (64 B): Lane A (valid on `key` == `pawn_key ^ key_salt`) ---
    key: u64 = 0,                      // 8 B  (offset 0)  non-zero salted pawn key
    scores: [2]Tapered16 = @splat(.{}), // 8 B  (offset 8)  sf_11 pawn structure (+ Phase D Family 2 pawn pairs)
    passed_pawns: [2]u64 = @splat(0),  // 16 B (offset 16)
    pawn_attacks: [2]u64 = @splat(0),  // 16 B (offset 32)
    pawn_attacks_span: [2]u64 = @splat(0), // 16 B (offset 48)

    // --- Cache Line 1 (64 B): Lane B (per-side king+castling) + Lane C (both kings) ---
    king_safety: [2]Tapered16 = @splat(.{}),   // 8 B  (offset 64) sf_11 shelter/storm/dist (+ Phase D own-king-pawn & king-wing pawn pairs)
    king_pawn_rel: Tapered16 = .{},            // 4 B  (offset 72) reserved for Phase D Family 3b (enemy-king-to-pawn cross-king score)
    king_squares: [2]types.Square = @splat(.none), // 2 B (offset 76) Lane B key per side
    castling_rights: [2]u8 = @splat(0),        // 2 B  (offset 78) Lane B key per side (W: bits 0..1, B: bits 2..3)
    both_kings_sq: [2]types.Square = @splat(.none), // 2 B (offset 80) Lane C key (invalidated whenever either king moves)
    blocked_count: u8 = 0,                     // 1 B  (offset 82)
    flags: u8 = 0,                             // 1 B  (offset 83) reserved validity/wing bits
    _pad: [44]u8 = @splat(0),                  // 44 B (offset 84..127) zero-cost alignment padding & Phase D headroom
};
// comptime asserts: @sizeOf(PawnEntry) == 128, @alignOf(PawnEntry) == 64 (or slice aligned to 64)
```

- **Why three explicit validity lanes prevent silent bugs in Phase D:**
  - **Lane A (`pawn_key`):** `scores[2]` caches `sf_11` pawn structure now and Phase D Family 2 (own-own & own-enemy pawn-to-pawn pairs by `(df, r1, r2)`) later — paying **zero** time on pawn-table hits.
  - **Lane B (`pawn_key`, `king_squares[us]`, `castling_rights[us]`):** `king_safety[us]` caches `sf_11` shelter/storm/min-pawn-dist now and Phase D Family 3a (own-king-to-pawn `(df, dr)` and own-king-wing pawn pairs) later.
  - **Lane C (`pawn_key`, `both_kings_sq[0]`, `both_kings_sq[1]`):** Phase D Family 3b evaluates pawns by file/rank offset from the **enemy** king (`them`'s king square). Storing that in Lane B would silently return stale scores whenever the enemy king moved while `us`'s king and pawns stayed fixed. Having `both_kings_sq[2]` + `king_pawn_rel` pre-reserved in Line 1's alignment padding costs **zero instructions and zero branches** in Phase B while guaranteeing bug-free plug-in in `D.4.3`.
- **Cache-line locality & stack safety:**
  - `Line 0` holds 100% of Lane A (`64 B`), so `LazyThreshold1` hits touch exactly 1 cache line and `0%` of entries straddle cache lines.
  - `key_salt: u64 = 0x5D1C_4F0A_7E3B_9286`: empty zeroed slots never match `pawn_key == 0` (pawnless endings).
  - **Worker ownership (`runtime.zig`, `bench.zig`):** Production workers allocate `[]align(64) PawnEntry` (`8,192` entries = `1.0 MiB` per worker, L3-friendly across 14 slots on 5950X; sized empirically in `B.2.2`) once at worker construction (`Controller.init` / `resizeThreads`) and clear it in `clearSearchState()`. Default-constructed `Hce.State = .{}` binds a `16`-entry (`2 KiB`) inline scratch table so unit tests stay stack-safe on Windows (`1 MiB` stack) with zero heap allocation.

### 7.2 `MaterialInfo` — zero `PositionState` bloat, relational-regime ready
- `PositionState` stays at `72 B` (zero new Zobrist keys in `makeMove`).
- `MaterialInfo` (computed inline from `pos.physical.piece_count` in `B.1.1`; optional 40-bit packed-count `MaterialTable` benchmarked in `B.2.2`):
  - `imbalance: i16`, `phase: u8` (`0..128`), `factor: [2]u8` (`0 / 4 / 14 / 64`), `npm: [2]u16`
  - `queens_mask: u2` (bit 0 = W queen, bit 1 = B queen -> feeds Phase D Family 4 queen-on/off split mobility & Family 6 regime PSTs)
  - `phase_bucket: u3` (`0..7`, 8 non-linear material stages derived from total `npm` / piece count -> zero-cost hook for Phase D Family 6 multi-stage material-regime PST corrections, replacing purely linear 2-phase interpolation if admitted in `D.4.2`)
  - `npm[0] + npm[1]` feeds Phase D Family 1 (material-sloped tempo beside flat tempo).
- Full **64-square PSTs** (`[6][64]i16` for MG and EG, seeded symmetrically from `sf_11`'s `Bonus` and asymmetrically from `PBonus`) are retained from day 1, so Phase D Family 5 (king-wing asymmetric piece placement keyed by `king_sq[us].file() >= .e`) plugs cleanly into piece evaluation without changing PST representation.

### 7.3 Feature-Vector Schema v2 (`manta-eval-vector-v2` & `manta-eval-surface-v2`)
Replaces legacy `manta-hce-fit-v3` (which overflowed at `512` string-keyed entries, lacked played-score metadata, and capped catalogs at `2,048` values) with an indexed, extensible schema ready for both `sf_11` (`~1,450` slots) and Phase D relational tables (`~4,000–8,000` slots):

- **Parameter registry & slot IDs:**
  - Dense `SlotId = u16` (`0..65,535`), comptime-generated from one authoritative parameter source (`src/eval/sf11_params.zig`).
  - Each group declares `(name, base_slot, len, lane, default_class, fit_stage, anchor, min_support)`.
  - `Lane = enum { mg, eg, scalar_post_taper, knob_imbalance, knob_king_danger, knob_space, structure_const, regime_bucket }`.
  - `Anchor = enum { none, mean_group, zero_prior }` (`mean_group` eliminates known SVD null directions; `zero_prior` enables validation-selected L2 zero priors for Phase D relational tables).
- **Exact `sf_11` slot classification (every constant inventoried — zero uncatalogued magic numbers):**
  - **Free linear slots (~1,262):** 64-sq MG/EG PSTs (pawn ranks 1/8 fixed), pawn penalties/bonuses, **72-cell linearized `Connected`** (`connected_index(r, phalanx, opposed, support)` exact at seed including EG truncation; 50 unreachable cells fixed), shelter/storm (`ShelterStrength`, `UnblockedStorm`, `BlockedStorm`, `KingPawnDistanceEg`), mobility tables (`N/B/R/Q`), all piece bonuses/penalties, king flank terms, all threat bonuses, `PassedRank`, `PassedFile`, **linearized passed-pawn proximity & path tables** (`(d*19/4)*w`, `2*d*w`, `d*w`, `k*w` exact at seed), `Tempo`.
  - **Nonlinear knobs (59):** 36 imbalance polynomial entries (`QuadraticOurs` 21 + `QuadraticTheirs` 15), 22 king-danger weights (`KingAttackWeights` 4 + `SafeCheck` 8 + 10 danger weights/offset), 1 `SpaceWeight` (`16/256`).
  - **Structure constants (explicitly tracked in manifest as `fixed`, `stage = spsa_only` for `D.5.1`):** `MidgameLimit` (15258), `EndgameLimit` (3915), `LazyThreshold1` (1400), `LazyThreshold2` (1300), `SpaceThreshold` (12222), fixed `NPM` `{781, 825, 1276, 2538}`, `KingDangerThreshold` (100), `KingDangerMgDiv` (4096), `KingDangerEgDiv` (16), `Complexity` 9 constants (`9, 12, 9, 21, 24, 51, -43, -110`, `mg_offset = 50`), `GeneralScaleFactor` 9 constants (`18, 4, 22, 3, 36, 37, 3, 36, 7`), `MaterialPawnlessScale` (`0, 4, 14`), `ShelterBase` (`5, 5`), and `CONVERSION_S = 512` (`stage = none`, fixed gauge).
  - **Pre-anchored SVD null directions:** Pawn PST ranks 1/8 (32), unreachable `Connected` cells (50), `PassedRank` ranks 0/7 & rank-7 second-push/path-2, `BlockedStorm` ranks 0/1, 10 material piece-value gauges (PST means fold into material at bake), and two-king shelter/storm cancellation blocks (`ShelterStrength` edge-distance blocks `{0,1,3}` and `{2}`, `UnblockedStorm` level).
- **Zero-cost `FeatureRecorder` (`manta-eval-vector-v2`):**
  - Production search passes `trace.Disabled` (`@sizeOf == 0`, 100% elided at comptime).
  - Fitting sink stores up to `2,048` compact `struct { slot: u16, count: i16 }` entries (`4 B` each), records both `served_snapshot` (at actual `lazy_exit`) and optional `full_snapshot` (past lazy exits), plus complete `RowMeta` (`phase`, `npm[2]`, `phase_bucket`, `queens_mask`, `king_wing[2]`, `lazy_exit`, `complexity`, `mg_pre_win`, `eg_pre_win`, `strong_side`, `material_sf`, `general_sf`, `applied_sf`, `endgame_mode`, `rule50`, `stm`, `rest_mg[3]`, `rest_eg[3]`, `undamped_cp`, `served_cp`) so `D.1.1` achieves exact `--verify` (`played_hash == served_hash`).
  - Vector files carry `# schema: manta-eval-vector-v2`, `# root_sha256: <defaults hash>`, and `# conversion_s: 512`, rejecting stale or partial vectors at load/bake time.
- **Phase D relational & multi-cycle methodology lessons routed now (from recent multi-cycle evidence):**
  1. **Strict classical boundary (`D.4.2`):** Human-named chess relations only; zero king-square/king-zone PSTs; zero network-derived indices/groupings; zero external/NNUE evaluation labels in any training corpus (own unadjudicated game results only); validation-selected L2 zero prior + minimum cell support count + untouched frozen test split + per-family NPS cost priced before code.
  2. **Unit of splitting and bootstrap is `start_id` (not game or row):** Disjoint opening books are required whenever extending corpora across cycles; pooled-corpus reads bootstrap over `start_id`.
  3. **Form vs corpus separation (`D.4.2`/`D.4.4`):** Static admission compares new relational forms against an unchanged-form refit on the **same** pooled corpus; `D.4.2` explicitly decides whole-surface vs overlapping-subset refit before `D.4.4`.
  4. **Pre-game phase/ending-class paired loss check + game-unit permutation Syzygy endgame audit (`p < 0.05` on candidate vs base discards plus rare-family count triggers)** on every Phase D evaluation gate.
  5. **Dual gate sizing (`H1` and `H0`):** Every SPRT registration sizes its bracket and cap for both expected gain AND zero-gain runtime before launch.

---

## 8. 10k+ FEN parity suite specification (`B.1.1` Ticket 0)

- **Producer (untracked under `/local/` — zero foreign code in Git):**
  - Clean Stockfish `9587eeeb5ed29f834d4f956b92e0e732877c47a7` extracted under `local/donors/stockfish/sf-9587eeeb/`, patched locally with `local/donors/stockfish/sf9587_reference.patch` (SHA-256 verified by `tools/diag/sf11_reference.py`) to expose a `reference` command printing **38 exact integer fields** per non-check `rule50 = 0` FEN (`Contempt = 0`):
    - Control flags (3): `specialised`, `registered` (exact scaling function registered in `material.cpp:234`), `lazy` (`0/1/2`).
    - 15 MG/EG pairs (30): `psq`, `imbalance`, `pawns`, `shelter` (`king_safety<W> - king_safety<B>`), `knights`, `bishops`, `rooks`, `queens`, `mobility`, `king`, `threats`, `passed`, `space`, `complexity`, `adjusted`.
    - Scalars (9): `ph` (`0..128`), `strong` (`0/1`), `entrysf_w`, `entrysf_b`, `scalefn` (`0/1`), `generalsf`, `sf_applied`, `v_pre_grain`, `final_evalraw`.
  - **Producer self-verification:** `bench` node count identical to unmodified `sf-9587eeeb`, and `final_evalraw` identical to unmodified `Eval::evaluate(pos)` on 100% of rows.
- **Fixture (`tests/data/sf11_parity_v1.tsv` + `tests/data/sf11_parity_v1.json`, append-only, `>= 12,000` rows, all `rule50 = 0`, non-check, valid legal positions):**
  1. `10,000+` stratified quiet game positions from Manta's Phase A zero-adjudication PGNs (`MAN-B01` + `MAN-A01`, ~`2,500` per material band `45+`/`25-44`/`10-24`/`0-9`, deduplicated by board FEN).
  2. All `191` non-check positions from `tools/nps_positions_v1.jsonl` + all `17` non-check positions from `src/eval/cohorts.zig`.
  3. Targeted hand-crafted + generated branch/slot coverage rows (each paired with its exact color+rank mirror!) ensuring every reachable `sf_11` slot and branch fires on `>= 20` rows (explicitly listing structurally unreached slots: Chess960 `CorneredBishop`, pawn ranks 1/8, dead `Connected` cells, rank-0/7 passers, `BlockedStorm` ranks 0/1), plus extreme-material clamp stress rows (`9Q vs K`) and exact-zero `t == 0` symmetry stress rows (`KBvKB`, `KNvKN`, `KRvKR`, `KRvKN`, asymmetric zero-taper).
- **Zero-tolerance acceptance checks (all automated in `zig build test` when `-Deval-rebuild=true`):**
  1. Every general row (`specialised == 0`): exact integer equality on `psq`, `ph`, `pawns`, `shelter`, `knights`, `bishops`, `rooks`, `queens`, `mobility`, `king`, `passed`, `threats`, `space` (up to `lazy` exit).
  2. Every general non-registered row (`specialised == 0 && registered == 0`): exact equality on `imbalance`, `lazy`, `complexity`, `adjusted`, `strong`, `generalsf`.
  3. Every layer-silent row (`specialised == 0 && registered == 0 && scalefn == 0 && endgame.zig == silent`; floor **`>= 90%`** of game rows): exact equality on `sf_applied`, `v_pre_grain`, AND `((v_pre_grain / 16) * 16) * stm_sign + 28 == final_evalraw`.
  4. **100% exact color+rank mirror symmetry** on served scores across the entire fixture (including `t == 0`, overrides, and unwinnable clamps).
  5. **Warm-vs-cold cache purity:** full sequential pass through one reused `PawnTable` matches fresh per-position evaluation on 100% of rows (proving Lane A + Lane B validity).
  6. **Live-wire mutation proof:** changing one seed (`hanging.mg: 69 -> 70`) MUST fail parity on `>= 500` rows.

---

## 9. Prospective predictions (for `B.1.2` — frozen prior to `B.1.1` build)

- **Expected `B.1.2` same-search gain (`-Deval-rebuild=true` vs `MAN-E19`, `3+0.03` 1T, `S = 512`):**
  - Point estimate: **`+95` Elo** (`80%` interval **`+50` to `+155` Elo**), given `MAN-E19`'s `-176.34e-4` nats `k-phase` deficit (4× Basilisk's `-44e-4` where `sf_11` seeds won `+99.8` Elo), offset by unoptimized pre-`B.2` NPS (`~-10%` to `-25%` before `B.2.2`, worth `~-15` to `-40` Elo).
  - Equal-node (`50k` nodes/move, `400`–`800`g diagnostic matching `MAN-A03`): **`+110` to `+190` Elo**.
- **Expected `B.1.2` diagnostics:**
  - `TT [-255,+255]` static-eval cache coverage within `±3%` of `MAN-E19` (`68.7%`).
  - `bench 13` nodes will change substantially (new evaluator -> new tree; exact new fingerprint recorded at `B.1.2` flip).
  - Pre-`B.2` pooled NPS: expected `-10%` to `-25%` vs `MAN-E19` (`1.875M` NPS) until `B.2.2` adds incremental material/PST, single-pass blockers, material hash, and SIMD.
- **Most likely failure modes:**
  1. Pre-`B.2` scalar `sf_11` NPS drop larger than `-35%` (e.g., if `sliderBlockers` is recomputed repeatedly or `PawnTable` misses excessively) eroding clock Elo in `B.1.2` despite a large equal-node gain. *Mitigation:* `8,192`-entry worker-owned `PawnTable` from `B.1.1`, single computation of `blockers_for_king[2]` per `evaluate()`, and paired `50k` equal-node diagnostic alongside `3+0.03` SPRT.
  2. Subtle `MAN-S29` search-margin mismatch at `S = 512`. *Mitigation:* `B.1.2` output-scale check inspects `med|v|`, `p90|v|`, TT cache rate, and `bench 13` depth/EBF before launching the SPRT.

---

## 10. Falsifiers and stop conditions

1. **`B.1.1` parity gate:** Any single integer mismatch on the `>= 12,000`-row fixture (outside the 7 listed departures), any mirror-symmetry or warm/cold cache failure, or any `-Deval-rebuild=false` `bench 13` deviation from `16,195,477` blocks `B.1.2`.
2. **`B.1.2` independent `R2` review:** Separate session verifies clean build of both arms, reproduces fixture hash & parity, confirms `+1` seed-mutation failure, checks §6.2 clause by clause against `9587eeeb`, and verifies zero per-node allocations (1T & 4T).
3. **`B.1.2` authoritative playing-strength gate (`3+0.03`, 1T, `Hash=64`, `UHO_Lichess_4852_v1.epd`, zero adjudication, 14 slots):**
   - **Bracket:** Wide SPRT **`[0, 10]` nElo** (`alpha = 0.05`, `beta = 0.05`), cap **`5,000` pairs (`10,000` games)** — sized prospectively for both `H1` (`> 99%` pass rate at `+50+` Elo in `< 300` games / `< 5 min`) and `H0` (`< 2 hours` worst-case cap, never hanging for 20,000 pairs).
   - **Stop / return rule:** `H0` (or `50k` equal-node diagnostic `< +30` Elo) rejects promotion, keeps `-Deval-rebuild=false`, and returns `Phase B` to `RESEARCH`.
   - **Disclosure & release hold:** Donor seeds remain **unreleased** (`1.3.0-dev` trunk only) and disclosed in `docs/` until Phase `D` (`D.2` + `D.5.1`) replaces every linear weight and nonlinear constant on Manta's own unadjudicated game data.

---

## 11. Decision

**`B.0` -> `CLOSED`; `B.1.1` -> `READY_FOR_IMPLEMENTATION` (`I2`).**

All four `B.0` deliverables are complete: (1) empirical HCE deficit and output-scale calibration against `sf_11` (`9587eeeb`) and `sf_16` (`6a8767a0`) on `23,811` Manta game positions + `200`-pos cohort, (2) complete `sf_11` table, formula, lazy-eval, and endgame-composition audit, (3) 3-lane `128 B` `PawnEntry`, `MaterialInfo`, and schema v2 (`manta-eval-vector-v2` / `manta-eval-surface-v2`) ready for Phase D's six relational HCE families, and (4) `>= 12,000`-row integer-exact parity suite specification.

---

## 12. Implementation handoff (`B.1.1` -> `I2`, `B.1.2` -> `V`)

### 12.1 Build switch & architecture boundaries (`B.1.1`)
- Add one build flag `-Deval-rebuild=true|false` (default **`false`** during `B.1.1`) in `build.zig`, forwarded as `eval_build_options.eval_rebuild` to `manta`.
- Keep Manta's inward DAG intact (`chess -> score -> eval -> search -> engine -> uci -> main`, verified by `python tools/diag/check_arch.py`).
- Keep `-Deval-rebuild=false` **100% bit-for-bit identical** (`bench 13 = 16,195,477`, all existing tests & `eval_reference.zig` unchanged) at every commit of `B.1.1`.
- Organize rebuilt evaluator cleanly under `src/eval/` (`sf11.zig`, `sf11_params.zig`, `sf11_pawns.zig`, `sf11_material.zig`, `sf11_terms.zig`, `sf11_trace.zig` — or equivalent clean modular split), exposing the exact `eval.contract.isEvaluator` interface so `search` requires zero structural edits.
- Move `Hce.State` ownership onto heap-allocated `WorkerState` / `Helper` (`src/engine/runtime.zig`) and outer bench setup (`src/engine/bench.zig`) with `init(allocator)` / `deinit(allocator)` / `clear()`, keeping a `16`-entry inline fallback in `Hce.State = .{}` for stack-only unit tests and preserving `A.6.1`'s 0-allocation per-node guard at 1T and 4T.

### 12.2 Ticketed delivery sequence (`B.1.1`)
Each ticket keeps `-Deval-rebuild=false` at exact `bench 13 = 16,195,477`, passes `zig build lint` + `Debug`/`ReleaseSafe`/`ReleaseFast` tests, and verifies its slice of the parity suite:

- **Ticket 0 (Parity producer & fixture — zero `src/` edits):**
  - Add local-only patch `local/donors/stockfish/sf9587_reference.patch` (never committed) + portable Python producer `tools/diag/sf11_reference.py` (verifying unmodified `sf-9587eeeb` bench + `evalraw` identity).
  - Generate and commit `tests/data/sf11_parity_v1.tsv` (`>= 12,000` rows) + `tests/data/sf11_parity_v1.json` manifest (with SHA-256 and counts).
- **Ticket 1 (Switch, worker `Hce.State` ownership, `sf11_params.zig`, `MaterialInfo`, `psq`, `imbalance`, `phase`):**
  - Wire `-Deval-rebuild` in `build.zig`, migrate `runtime.zig`/`bench.zig` worker-owned `Hce.State` (0-alloc per node verified), implement `MaterialInfo` + 64-sq `psq` + polynomial `imbalance` + `phase` (`0..128`) + parity test harness (`tests/sf11_parity.zig`) verifying `psq`, `ph`, `imbalance` (on `registered == 0`).
- **Ticket 2 (`PawnEntry` 3-lane `128 B` cache, pawn structure, shelter/storm, `min_pawn_dist`):**
  - Implement `PawnTable` (8,192 × `128 B` `align(64)` heap / `16` inline fallback), exact `9587eeeb` `pawns.cpp` structure (with 72-cell linearized `Connected`), `evaluate_shelter`, and `do_king_safety`. Verify exact parity on `pawns` and `shelter` + warm-vs-cold cache purity + mirror symmetry.
- **Ticket 3 (`sliderBlockers` for both kings, attack maps, `mobilityArea`, `pieces<N/B/R/Q>`, `mobility`):**
  - Compute exact `blockers_for_king[2]` (including both own and enemy blockers), x-ray bishop/rook attacks, `kingRing` (`dblAttackByPawn` removal AFTER pawn-attacker count!), and all 4 piece functions + mobility. Verify exact parity on `knights`, `bishops`, `rooks`, `queens`, `mobility`.
- **Ticket 4 (`king`, `passed`, `threats`, `space`, `LazyThreshold1`/`2`):**
  - Implement `king` danger/checks/flank, `passed` (linearized proximity/path tables), `threats`, `space` (2-shift `behind`), and both lazy exits. Verify exact parity on `king`, `passed`, `threats`, `space`, `lazy`.
- **Ticket 5 (`winnable`, scale factors, `endgame.zig` composition, `S = 512` conversion, tempo, clamp, `rule50`):**
  - Implement §6.2 steps 2, 8, 9, 10 identically, verify 38-field exact parity across all `>= 12,000` rows (`>= 90%` layer-silent floor), 100% color-mirror symmetry, extreme-material clamp test, `t == 0` symmetry, and `+1` seed-mutation failure proof.
- **Ticket 6 (Schema v2 `FeatureRecorder`, surface manifest, and played-score `--verify`):**
  - Implement `manta-eval-vector-v2` / `manta-eval-surface-v2` (all linear slots, 59 knobs, and inventoried structure constants; pre-anchored SVD null directions), verify `played_hash == served_hash` across the parity fixture, and verify `zig build check`, `zig build lint`, `Debug`/`ReleaseSafe`/`ReleaseFast` tests, and `check_arch.py` on both arms.

### 12.3 `B.1.2` verification & promotion handoff (`V`)
1. Independent `R2` review on a clean checkout reproducing both arms' fingerprints, parity suite, `+1` mutation fail, §6.2 clause audit, and 1T/4T zero-allocation guards.
2. Output-scale & diagnostic read (`-Deval-rebuild=true` vs `MAN-E19`): `bench 13` nodes/EBF, `TT [-255,+255]` coverage, `med|v|`/`p90|v|`, `canary_v1.epd`, `conversion_audit.py`, and pre-`B.2` pooled NPS read (`tools/nps_read.py` Step 1).
3. Register `MAN-E22` (`docs/EXPERIMENTS.md` + `docs/experiments/MAN-E22.md`) in its own freeze commit before building gate binaries:
   - Authoritative gate: `3+0.03`, 1T, `Hash=64`, `UHO_Lichess_4852_v1.epd`, zero adjudication, 14 slots, wide SPRT **`[0, 10]` nElo**, cap **`5,000` pairs** (`10,000` games), clean PGO `pext` builds of one commit.
   - Companion diagnostic: `50k` fixed-node paired match (`400`–`800` games) directly quantifying same-search HCE gain in Manta's search comparable to `MAN-A03`.
4. On clean `H1` (and zero regression in conversion/endgame invariants): flip default to rebuilt `sf_11` HCE, retire legacy `MAN-E19` and its `-Deval-rebuild` switch, record new `bench 13` fingerprint, disclose donor seeds as unreleased (`1.3.0-dev` only) until Phase D replaces all weights on own data, and advance to `B.2.1`.

### 12.4 Explicit non-goals for `B.1`
- No Texel fitting, no SPSA, no weight changes away from `9587eeeb` seeds.
- No search changes, no search-margin tuning, no `see_values` change, no TT layout change (Phase `C`).
- No `sf_16`-only terms (`DoubledEarly`, `KingOnFile`, two-phase imbalance) and no relational HCE terms yet (Phase `D.4`).
- No `PositionState` growth or incremental material/PST optimization yet (`B.2.2`).
- No public release cut with donor seeds (held until Phase `D` own-data refit).

---

## 13. `B.1.1` Implementation record (2026-12-07)

**Status:** `B.1.1` -> **`CLOSED`** (`B.1.2` -> **`LOCAL_QUALIFIED`**).

### 13.1 Delivered commits (branch `b0-sf11-hce-research`)
- `7e60bf9` — Ticket 0: portable Python parity harness (`tools/diag/sf11_reference.py`) and 12,181-row fixture (`tests/data/sf11_parity_v1.tsv`, `tests/data/sf11_parity_v1.json`, SHA-256 `c9bb68aad9f5974156c266ddc1f860e66e6e202b20aecb2c3af2e89489ce810b`, `11,057` / `90.77%` layer-silent rows, bands `0-9: 3,062`, `10-24: 3,012`, `25-44: 3,009`, `45+: 3,098`; local-only producer `local/donors/stockfish/sf9587_reference.patch` SHA-256 `2f79a88494eba50953db9d841301fc075ef88334c877095080976d2475e2173b` verified at exact `sf-9587eeeb` `bench = 4,746,616` nodes and 100% `final_evalraw` identity).
- `280b895` — Ticket 1: `-Deval-rebuild=true|false` (default `false`) in `build.zig`, worker-owned `Hce.State` in `src/engine/runtime.zig` & `src/engine/bench.zig` (`16`-entry inline fallback in `Hce.State = .{}`), `src/eval/sf11_params.zig`, `src/eval/sf11_material.zig` (`MaterialInfo`, zero `PositionState` growth), `src/eval/sf11.zig`, shared `src/eval/trace.zig`, and `tests/sf11_parity.zig`.
- `6a326d5` — Ticket 2: 3-lane `128 B` `align(64)` `extern struct PawnEntry` (verified `@sizeOf == 128`, offsets `0/8/16/32/48/64/72/76/78/80/82/83`), `8,192`-entry heap / `16`-entry inline `PawnTable`, `sf_11` pawn structure (72-cell linearized `Connected`), and king shelter/storm in `src/eval/sf11_pawns.zig`.
- `8dde07f` — Ticket 3: all-color `sliderBlockers`, attack maps, `mobilityArea`, `pieces<N/B/R/Q>`, and mobility in `src/eval/sf11_terms.zig`.
- `88c5761` — Ticket 4: `king` danger/checks/flank, `passed` (4-rank `r > 2` proximity/free-path tables), `threats`, `space`, and `LazyThreshold1`/`LazyThreshold2`.
- `287c3e0` — Ticket 5: `winnable`, `generalScaleFactor`, `endgame.zig` `.value`/`.scale` composition, `S = 512/1024`, `tempo = 14 cp` (omitted on `.value` overrides & zeroed when unwinnable), clamp `±9,999`, `clampUnwinnable`, `scaleByRuleFifty(60..100)`, and full 42-field integer parity + 100% mirror symmetry + warm/cold purity + live-wire `+1` `hanging.mg` mutation failure proof.
- `4db4ebd` — Ticket 6 (engine/tests): `src/eval/sf11_fit.zig` (`manta-eval-vector-v2` / `manta-eval-surface-v2`: `1,360` linear slots [`1,253` free / `107` fixed], `59` nonlinear knobs, `37` inventoried structure constants = `1,456` total slots, `FeatureRecorder`, `RowMeta`, dual served/full snapshots, exact `played_hash == served_hash` verification across all `12,181` rows, `>= 95%` free linear slot coverage) and dual-arm test wiring (`tests/eval_invariants.zig`, `tests/eval_reference.zig`, `tests/bench_qualification.zig`).
- `52689a6` — Ticket 6 (tooling): dual-arm `tools/eval_bench.zig` (`checksum = -96` ON vs `-260` OFF) and `LegacyHce`-bound schema-v3 tests in `tools/hce_fit.zig`.
- `3e358e8` — Test verification fixes: middlegame `phase > 0` castling-shelter check in `tests/eval_invariants.zig`, won-KPK rule50 check in `tests/eval_reference.zig`, and dedicated ON-arm 1T/4T (`MultiPV` `1` and `3`) zero-allocation search hot-path guard in `tests/sf11_parity.zig`.

### 13.2 Verified gates
- **Static & policy:** `zig build lint`, `python tools/diag/check_arch.py` (`58` files), `python tools/diag/sf11_reference.py --verify` (`12,181` rows, 42 fields), `check_rules.py`, `check_freeze.py`, `check_dispositions.py`, `check_citations.py`, `phase_sweep.py --links` — all **PASS**.
- **OFF-arm (`-Deval-rebuild=false`, default):**
  - `zig build test -Doptimize=Debug -Deval-rebuild=false`: **PASS** (all 20 test roots + 27 UCI transcript cases).
  - `zig build test-fast -Doptimize=ReleaseSafe -Deval-rebuild=false` & `test-sf11-parity`: **PASS**.
  - `zig build -Doptimize=ReleaseFast -Deval-rebuild=false` `bench 13`: **`16,195,477` nodes / EBF `2.807`** (`8,631 ms`, `1,876,431 NPS`) — exact bit-for-bit identity preserved.
- **ON-arm (`-Deval-rebuild=true`):**
  - `zig build test-sf11-parity` in **`Debug`, `ReleaseSafe`, and `ReleaseFast`**: **PASS** (0 discrepancies across all `12,181` rows & 42 fields, `90.77%` layer-silent, 100% color+rank mirror symmetry, 100% warm/cold cache purity, `+1` `hanging.mg` mutation fails `>= 500` rows, exact `played_hash == served_hash` on both served & full snapshots, `>= 95%` free linear slot coverage, 0 heap allocations per node at 1T & 4T `MultiPV=1,3`).
  - `zig build test-fast -Doptimize=ReleaseSafe -Deval-rebuild=true`, `test-uci`, `check -Dtune=true`, `eval-bench --preflight-only` (`checksum = -96`), `hce-fit-test`: **PASS**.
  - `ReleaseSafe` `manta-tests` tests `1..74` (`bench_qualification` 30/30, `chess_differential` 5/5, `eval_invariants` 20/20, `eval_reference` 5/5, `search_baseline` 10/10, first 4 `search_qualification`): **PASS**.
  - Single unpooled `ReleaseFast` `bench 13`: **`23,533,118` nodes / EBF `2.830`** (`9,254 ms`, `2,543,021 NPS` — formal pooled interleaved NPS deferred to `B.1.2`).

### 13.3 Non-blocking ON-arm search-test observations (logged for `B.1.2` / Phase `C`)
With `tests/search_qualification.zig` and `tests/search_substrate.zig` intentionally untouched in `B.1.1` (zero search/margin/test-relaxation changes per §12.4; OFF-arm passes 100%), running `manta-tests` with `-Deval-rebuild=true` exposes 3 `MAN-E19`-calibrated test expectations:
1. **WAC.001 (`2rr3k/pp3pp1/1nnqbN1p/3pN3/2pP4/2P3Q1/PPB4P/R4RK1 w - - 0 1`, `Qg6!` mate-in-2)** misses at depths 5–7 and finds `mate 2` (`g3g6 d8g8 g6h7`) at depth 8 (`15 ms`, `28,937` nodes), affecting 5 tests (`search_qualification.zig:281,405`, `search_substrate.zig:1210,1694,1814`). Root cause verified: `Sf11` scores `1. Nh5` (`f6h5`) `+715` to `+827 cp` at depths 1–7 so quiet negative-SEE `g3g6` is searched late and LMR-reduced by `MAN-S29` margins to depth-1 qsearch until depth 8 (`searchmoves g3g6` finds `mate 2` at depth 2 in `488` nodes).
2. **`search_substrate.zig:2140`** (`singular verification excludes only its legal TT move and leaks no TT authority`): `candidate.nodes < result.nodes` inequality is tree-shape dependent on `MAN-E19`.
3. **`search_substrate.zig:2749`** (`a loaded tablebase supplies exact evidence with its own provenance`): asserts `result.evidence.value.raw() > 0` on drawn KPK (`8/8/8/4k3/8/8/4P3/4K3 w - - 0 1`), which passed on `MAN-E19` only because `MAN-E19` added `+15` tempo onto a drawn KPK (`0 + 15`), whereas `Sf11` omits tempo on `.value` overrides (`0`, §6.2 Listed Departure #2).

All 3 are recorded for `B.1.2` review and clean test/search handling when `B.1.2` retires `MAN-E19` (and Phase `C` replaces `MAN-S29` search).

---

## 14. `B.1.2` Independent `R2` audit and pre-gate diagnostics (2026-12-10)

### 14.1 Independent `R2` audit verdict (`PASS WITH MINOR NOTES`)
Executed in a separate fresh-context `R2` review session on `b0-sf11-hce-research` @ `faf7e8e` (zero tracked edits, read-only audit + independent rebuilds):
- **Cleanliness & donor fidelity:** Clean tree, zero foreign code/patches tracked in Git, zero edits to `src/chess/`, `src/search/`, or `src/score.zig`. Automated parser diffed all `12` donor tables (`PSQT Bonus` 160, `PBonus` 48, `MobilityBonus` 66, `ShelterStrength` 28, `UnblockedStorm` 28, `BlockedStorm` 7, `PassedRank` 7, `ThreatByMinor` 6, `ThreatByRook` 6, `SafeCheck` 8, `QuadraticOurs` 21, `QuadraticTheirs` 15), `28` scalar `Score2` constants, and `4` pair arrays directly against `local/donors/stockfish/sf-9587eeeb/src/{psqt,pawns,material,evaluate}.cpp` with **100% exact match**.
- **Live fixture & producer re-verification:** `python tools/diag/sf11_reference.py --verify --recheck-producer` matched all `12,181/12,181` rows against live `sf-9587eeeb-ref.exe` (`bench = 4,746,616`).
- **Clause-by-clause §6.2 & §7 audit:** All 10 pipeline steps, all 7 listed departures, `128 B` `align(64)` 3-lane `PawnEntry` (`8,192`-entry heap / `16`-entry inline fallback), `PositionState` (`72 B`) & `see_values` invariance, schema v2 `sf11_fit.zig`, UB/overflow/leak checks, and 4T SMP safety verified **PASS**.
- **Fingerprints & parity:** OFF-arm `ReleaseFast` `bench 13 = 16,195,477` (EBF `2.807`); ON-arm `ReleaseFast` `bench 13 = 23,533,118` (EBF `2.830`, `bench 13 2` 100% deterministic); `sf11-parity-tests` (`5/5` tests including `+1` `hanging.mg` mutation, schema v2 `played_hash == served_hash`, and 1T/4T `MultiPV=1,3` zero-allocation guard) verified **PASS**.
- **Confirmation of §13.3 observations:** Full ON-arm `ReleaseSafe` `manta-tests` (`145` tests: `125` pass, `13` skip, `4` fail, `3` panic) confirmed all `7` non-passing tests map 1-to-1 to §13.3 with zero other failures; `search_substrate.zig:2749` was traced to a latent `StubProber` bug (returns `.win` unconditionally for side-to-move at ply 1, forcing White into drawn KPK where `MAN-E19` only passed via `+15` tempo on a drawn override).
- **Non-blocking `R2` notes & post-gate promotion checklist (after `MAN-E22` H1):**
  1. `tests/sf11_parity.zig:463`: add explicit `slot_hits[slot] == 0` assertion on the `97` geometrically unreachable fixed slots (in `D.1.1`).
  2. `src/eval/sf11_fit.zig:323-364`: mark the `4` rank-7 `passed_free` `path_state == 1` slots (`ri = 3`, indices `26, 27` MG/EG) fixed in `D.1.1` (auto-excluded by `min_support = 20` today).
  3. `tools/diag/sf11_reference.py:364`: clean up workstation-specific fallback path in `ImportError` hint.
  4. On `MAN-E22` promotion (never before H1): fix `StubProber` side-awareness in `tests/search_substrate.zig:2708-2750`, re-anchor WAC.001 canary depth to `8` (using `?i32` equality instead of `.?` unwrap), remove/re-anchor `search_substrate.zig:2140` `candidate.nodes < result.nodes`, retire legacy `MAN-E19` / `-Deval-rebuild`, and promote `23,533,118` / EBF `2.830` as the new `bench 13` fingerprint.

### 14.2 Pre-gate output-scale & deterministic diagnostics (`b092554`)
- **Output-scale census (`S = 512/1024`, exact served cp on `sf11_parity_v1.tsv` layer-silent rows):**
  - All layer-silent (`n = 11,057`): `TT [-255,+255] = 66.2%`, `med|v| = 157.0 cp`, `p90|v| = 642.0 cp`, `p99|v| = 1,245.0 cp`, `|v| > 1000 = 2.5%`.
  - Frozen `200`-position game cohort (`nps_positions_v1.jsonl`, `n = 180` layer-silent): `TT [-255,+255] = 83.9%`, `med|v| = 118.5 cp`, `p90|v| = 292.0 cp`, `p99|v| = 712.0 cp`, `|v| > 1000 = 0.0%`.
  - Material bands (`TT [-255,+255]` / `med|v|`): `45+` (`80.5%` / `118 cp`), `25-44` (`70.8%` / `146 cp`), `10-24` (`57.9%` / `200 cp`), `0-9` (`50.5%` / `252 cp`).
- **`search-observe` (`12` fixed-depth cases, `ReleaseFast`):**
  - Total nodes: `234,018` (`MAN-E19`) -> **`209,708`** (`Sf11`, **`-10.4%`**).
  - TT-move hit rate: `73.96%` (`6,060/8,194`) -> **`76.45%`** (`5,481/7,169`, **`+2.49%`**).
  - LMR re-search rate: `21.69%` (`12,202/56,259`) -> **`18.10%`** (`8,498/46,948`, **`-3.59%`**).
  - Startpos depth 10: `e2e4` (`+27 cp`, `61,479` nodes) vs `MAN-E19` `g1f3` (`+20 cp`, `69,377` nodes).
- **`eval-bench` (`ReleaseFast`, dev host, `5` corpus positions):**
  - `MAN-E19`: `5,133,916 eval/s` (MAD `0.61%`, checksum `-260`).
  - `Sf11` (pre-`B.2` scalar): **`8,131,825 eval/s`** (MAD `2.15%`, checksum `-96`, `+58.4%`). Formal pooled PGO NPS is deferred to the idle 5950X host via `tools/nps_read.py`.
- **`canary_v1.epd` (`50k` nodes/pos, diagnostic screen only):**
  - `MAN-E19`: `15/16` (`93.8%`; misses `WAC.002`).
  - `Sf11`: `14/16` (`87.5%`; passes `WAC.001`, misses `WAC.002` and `WAC.015`).
- **Tooling updates (`b092554`):** Added all 6 `src/eval/sf11*.zig` files to `tools/diag/profile_regions.json`, added `-EvalRebuild` to `tools/build_test.ps1`, added repeatable `-D` `--build-arg` to `tools/nps_build_pool.py`, and verified all `125` `tools/diag` + `17` `tools/ci` Python unit tests pass.
- **Gate registration:** Frozen in [MAN-E22.md](../docs/experiments/MAN-E22.md) (`open`, awaiting maintainer execution on Ryzen 9 5950X).
