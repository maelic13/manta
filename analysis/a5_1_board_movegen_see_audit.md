# A.5.1 — Board, move generation, and SEE audit

## Decision needed

Decide the exact board, move-generation, and static-exchange-evaluation (SEE)
architecture for `A.5.2` and `A.5.3` before touching `src/chess/`:

1. Does the historical Zig `0.16.0` `0.638` board/SEE deficit still exist under
   Zig `0.17.1`, and where does real `bench 13` search time actually go?
2. Should `PositionState` maintain `pinned`, `checking_squares`, and
   `blockers_for_enemy_king` **eagerly** in `makeMove` (Stockfish/Pawnocchio
   pattern) or **lazily** on demand?
3. What exact changes belong in `A.5.2` (state, caching, repetition/Cuckoo,
   PEXT) and `A.5.3` (pin-aware SEE, `isLegal`, staged legal movegen,
   `givesCheck`), and what invariants/falsifiers gate them?

## Known evidence

All measurements were taken on the idle designated host (**AMD Ryzen 9 5950X**,
16C/32T, Windows 11 x64) at Manta HEAD `9af05ca` (Zig `0.17.1`, Clang `23.1.6`
`llvm-symbolizer.exe`), with zero edits to `src/chess/`.

### 1. Live `bench 13` inline-attributed profile (`manta.exe`, `-Dtier=native -Doptimize=ReleaseFast`)

Artifact: `local/tools/results/a51-profile-bench13/{samples.json,report.json}`
(`24,237` samples, `24,232` in-module, `80.87%` inline chains, `0.00%`
unresolved). Unsampled single-run plain native `bench 13`: `40,577,257` nodes
(EBF `2.832`) in `20,102 ms` = `2,018,568 NPS` (`495.4 ns/node`; reference PGO
`pext` from `A.3.2`: `2,449,134 NPS` = `408.3 ns/node`). Reference Basilisk
`8ad0f81` release `bench 13`: `3,525,148` nodes (EBF `2.544`) in `1,630 ms` =
`2,162,667 NPS` (`462.4 ns/node`).

| Region | Self % | 95% Wilson CI | Inline-inclusive % | Samples |
|---|---:|---|---:|---:|
| `eval` | 29.03% | 28.46–29.60% | 31.56% | 7,036 |
| `search` | 16.79% | 16.33–17.27% | 18.74% | 4,070 |
| `ordering` | 14.71% | 14.27–15.16% | 15.64% | 3,566 |
| `board` | 13.96% | 13.53–14.40% | 14.40% | 3,384 |
| `movegen` | 6.50% | 6.19–6.82% | 11.41% | 1,575 |
| `tt` | 6.37% | 6.07–6.68% | 6.44% | 1,544 |
| `runtime` | 6.02% | 5.72–6.32% | 0.00% | 1,458 |
| `see` | 3.46% | 3.23–3.70% | 5.23% | 838 |
| `attacks` | 3.00% | 2.79–3.22% | 3.00% | 726 |
| `driver` + `system` | 0.16% | — | 0.16% | 40 |

- Combined `src/chess/` self share (`board` + `movegen` + `see` + `attacks`) =
  **26.91%** (`6,523` samples; includes `eval`'s calls into `attacks.zig` and
  `position.zig`).
- Top `src/chess/` hotspots by attributed share:
  - `movegen.isLegal` (TT move validation at `src/search/baseline.zig:3737`):
    **~2.7%** of total search (`queries.isAttackedByExcluding <- isLegal`
    `1.21%`, `isLegal` `0.61%`, `isPseudoLegal` `0.61%`, `attacks.forPiece`
    `0.24%`).
  - `transition.makeMove` (`src/chess/transition.zig:13`): **~4.2%+** inclusive
    (`makeMove` `2.01%` self, `repetitionState` `0.76%`, `xorPieceMove`
    `0.41%`, `movePiece` `0.38%`, `MoveDelta.append` `0.30%`, `checkers` via
    `attackersToByExcluding` `0.22%+`).
  - `see.zig`: **5.23%** inline-inclusive (`leastLegalAttacker` `1.06%`,
    `queries.attackersTo <- exchangeAtLeast` `0.66%`, `atLeast` `0.57%`,
    `recaptureIsLegal` `0.46%`, `see.of` `0.38%`,
    `discoversCheckAwayFromTarget` `0.35%`, `exchangeAtLeast` `0.25%`).
  - `movegen.generateKing` + `isAttackedByExcluding`: **~1.7%** inclusive.

### 2. Live six-engine `cross-engine-board-v3` microbenchmark

Artifact: `local/tools/results/a51-board-v3-all6/manifest.json` (idle host:
`8.90%` busy before / `9.55%` after, 0 competitors; pinned CPU 2; 3 alternating
rounds × 15 samples × 150 ms). Corpus: `tests/data/board_micro_positions.fen`
(SHA-256 `BE0FA0F9…`, python-chess oracle: `512` positions, `14,085` legal,
`927` tactical, `657` checking, `477` non-check positions, `13,029` quiets,
`969,767` perft leaves with checksum `02BCE330984F88BB`). All six binaries
matched every comparable semantic count (`semantic_disagree: []`).

Reference engines compared:
- **Manta** `9af05ca` (Zig `0.17.1`, `-Dtier=native -Doptimize=ReleaseFast`,
  `zig-out/bin/manta-board-micro.exe`)
- **Basilisk** `8ad0f81` (C++ Clang, `D:\code\basilisk\build\release\basilisk-board-micro.exe`)
- **Rarog** `611307e` (Rust, `D:\code\basilisk\tools\board_compare\bin\rarog-board-v3.exe`; repo HEAD `14332d4`)
- **Stockfish 19 (`sf19`)** `edb0d9db` (C++, `D:\code\basilisk\tools\board_compare\bin\stockfish-board-v3.exe`; local checkout audited at `96b1f64e`)
- **Stockfish classical (`sf_hce`)** `9587eeeb` (C++, `D:\code\basilisk\tools\board_compare\bin\stockfish-hce-board-v3.exe`)
- **Pawnocchio** `bd86090` (Zig `0.17.1`, exact same `-OReleaseFast -fllvm -mcpu=native -fomit-frame-pointer`, untracked adapter in `local/donors/pawnocchio-board-v3/`)

Median `ns/op` across all 45 samples (lower is faster; `*` marks engine-native
non-comparable move sets documented in the manifest):

| Column | Manta | Basilisk | Rarog | SF19 | SF_HCE | Pawnocchio | Manta vs fastest legal |
|---|---:|---:|---:|---:|---:|---:|---|
| `legal_gen` | 49.22 | 49.42 | 66.44 | 76.03 | 87.20 | **43.24** | 1.14× Pawnocchio, 1.00× Basilisk |
| `capture_gen` | **13.17** | 18.62 | 22.23* | 10.88* | 14.34* | 16.59* | **1.41× faster** than Basilisk |
| `quiet_gen` | 48.99 | 48.71 | 46.35* | 30.07* | 31.27* | **38.08*** | 1.01× Basilisk, 1.29× Pawnocchio* |
| `staged_gen` | 56.55 | 58.88 | — | — | — | **46.54** | 0.96× Basilisk, 1.22× Pawnocchio |
| `make_unmake` | 17.77 | 17.76 | **15.04** | 54.46 | 35.82 | 21.95† | 1.00× Basilisk, 1.18× Rarog |
| `see_captures` | 32.68 | **10.87** | 14.47 | 6.74* | 6.94* | 12.74‡ | **3.01× slower** than Basilisk |
| `see_quiets` | 35.32 | 16.25 | — | — | — | **16.04‡** | **2.17× slower** than Basilisk |
| `table_move_test` | 7.19 | 5.05 | — | — | — | **4.26** | **1.69× slower** than Pawnocchio |
| `board_perft` | 3.80 | **3.35** | 4.22 | 6.38 | 5.28 | 5.04 | 1.13× Basilisk, **1.33× faster** than Pawnocchio |
| `gives_check` | N/A | 6.75 | 8.24 | 3.55 | 3.34 | **2.24** | Missing full query (`givesDirectCheck` only) |

Notes on comparability and `see_ge0`:
- `†` Pawnocchio `make_with_threats` (with NNUE threat calculation) is `46.08 ns/op`; `21.95 ns/op` is board + keys + `pinned` + `checkers`.
- `‡` Pawnocchio's `.testing` SEE mode uses `B = 350` (not `300`) and a static pre-exchange pin mask (`see_ge0 = 327`).
- Stockfish (`sf19`, `sf_hce`) and Rarog report `see_ge0 = 361` because Stockfish's `Position::see_ge` returns `VALUE_ZERO >= threshold` for all 36 non-normal moves (`promotions` + `en_passant`, `325 + 36 = 361`). Manta (`326`) and Basilisk (`325`) use identical values (`100/300/300/500/900`) and differ on 1 capture because Manta stops exchanges on `discoversCheckAwayFromTarget`.
- **Fact refuting old roadmap premise:** Under Zig `0.17.1`, the historical Zig `0.16.0` `0.638` overall board deficit is **already gone** on `legal_gen` (`1.00×` Basilisk), `capture_gen` (`1.41×` faster), `quiet_gen` (`0.99×`), `staged_gen` (`1.04×` faster), and `make_unmake` (`1.00×`). The actual board bottlenecks are **SEE (`3.0×` slower)**, **`isLegal` (`1.69×` slower)**, **`staged_gen`/`quiet_gen` (`1.22×–1.29×` vs Pawnocchio)**, **dead work in `make_unmake` (`1.18×` vs Rarog)**, and **missing `givesCheck`**.

### 3. Real-search `bench 13` replay benchmark (`manta-board-replay-v1`)

Artifact: `local/tools/results/a51-replay-bench13/manifest.json` replaying
`local/tools/results/a51-trace-bench13/bench13.trace` (`1,786,066,768` bytes,
`223,258,346` fixed 8-byte records across all 40 roots, exact `40,577,257`
nodes, SHA-256 `22C2F8E1…`, `--verify` PASS). Live-wire mutation proof on
`bench 6` (`355,879` nodes, `2,641,869` records): `--verify` PASS (`exit 0`);
`--plant MAKE`, `--plant SEE`, `--plant GEN_TACTICALS` all FAIL (`exit 1`).
Idle host (`6.19%` busy before, 0 competitors), pinned CPU 2, 3 rounds × 3
passes, timed + `--stub` controls (`board = timed - stub`, `marginal = board - board(none)`):

| Class | Trace calls | Calls/node | Timed ns/node | Stub ns/node | Board ns/node | Marginal ns/node | Share of `all` board |
|---|---:|---:|---:|---:|---:|---:|---:|
| `none` (`MAKE`/`UNMAKE` + `NULL`) | 39,012,143 + 385,769 | 0.961 + 0.010 | 24.97 | 9.21 | **15.76** | — | 19.5% |
| `see` (`SEE`) | 45,418,836 | 1.119 | 61.46 | 16.20 | 45.26 | **+29.50** | **36.6%** (#1) |
| `gen` (all 5 `GEN_*` modes) | 35,087,066 | 0.865 | 57.34 | 13.67 | 43.67 | **+27.91** | **34.6%** (#2) |
| `is_legal` (`IS_LEGAL`) | 8,349,956 | 0.206 | 28.66 | 10.28 | 18.38 | **+2.62** | 3.2% (`12.7 ns/call`) |
| `gives_check` (`GIVES_DIRECT_CHECK`) | 15,030,173 | 0.370 | 28.39 | 10.58 | 17.80 | **+2.04** | 2.5% (`5.5 ns/call`) |
| `draw` (`IS_SEARCH_DRAW`) | 40,576,451 | 1.000 | 28.72 | 12.74 | 15.98 | **+0.22** | 0.3% (paid in `MAKE`) |
| `all` | 223,258,346 | 5.502 | 106.10 (0.55% spread) | 25.42 | **80.68** | +64.92 | 100% (sum = 78.05, 96.7% additive) |

Breakdown of the `35,087,066` `GEN_*` calls: `GEN_TACTICALS` `17,822,418`
(`0.439`/node), `GEN_QUIETS` `8,129,248` (`0.200`/node), `GEN_ALL` `6,330,958`
(`0.156`/node), `GEN_QUIET_CHECKS` `2,647,654` (`0.065`/node), `GEN_CAPTURES`
`156,788` (`0.004`/node).

### 4. Per-`MAKE` utilization audit (refutes eager pin/check-square caching in `makeMove`)

Scanning the full `39,012,143`-move `bench13.trace` stream shows what actually
happens after each `makeMove` before its matching `unmakeMove`:

| Post-`MAKE` lifecycle | Count | Share of `MAKE`s | Design implication |
|---|---:|---:|---|
| Fake `MAKE -> UNMAKE` (0 intermediate ops) | 6,014,747 | **15.4%** | Pruned moves made solely to read `checkers != 0` (`baseline.zig:2045,3391`). |
| Zero `GEN_*` calls total (draw-only `10.8%`, TT/standpat cut `12.1%`, fake make `15.4%`, other `0.5%`) | 15,145,393 | **38.8%** | Eager `pinned` in `makeMove` is wasted on 38.8% of moves (plus 100% of `perft` leaves). |
| `>= 2` `GEN_*` calls (`tacticals` + `quiets` or `quiet_checks`) | 9,784,494 | **25.1%** | 9.78M redundant `pinnedPieces` recomputations today; **lazy caching eliminates 100% of them**. |
| Any `GEN_QUIET_CHECKS` or `GIVES_DIRECT_CHECK` call | 3,191,028 | **8.2%** | **91.8% of `makeMove` calls never read `checking_squares`!** |

This directly explains the cross-engine `make_unmake` and `board_perft` data:
Stockfish (`35.82–54.46 ns`) and Pawnocchio (`21.95 ns`, `perft 5.04 ns`) pay
for eager pin/check-info computation on every move, whereas Manta (`17.77 ns`,
`perft 3.80 ns`) and Basilisk (`17.76 ns`, `perft 3.35 ns`) stay fast by
keeping `makeMove` lean. **Lazy per-`PositionState` caching** gives Manta the
best of both worlds: `0 ns` in `makeMove`/`perft`/no-gen cuts, and `0` duplicate
pin/check-square computations across staged movegen and repeated check queries.

### 5. Live correctness & performance defect discovered in `src/chess/see.zig` + `src/eval/hce.zig`

In `src/eval/hce.zig:119-126`, production sets `Hce.see_values.king = 0`.
`src/chess/see.zig:238-250` (`pieceOrder`) sorts piece types ascending by
`values.of(pt)` — placing **`.king` at index 0, BEFORE `.pawn`**.

Consequences:
1. **Hot-path performance bug:** On every contested square adjacent to the
   recapturing king, `leastLegalAttacker` (`see.zig:206-236`) tests `.king`
   first, calling `recaptureIsLegal -> queries.isAttackedByExcluding` (a full
   leaper + bishop PEXT + rook PEXT scan) before ever checking pawns or minors.
2. **Latent correctness bug on rank 1/8 (`exchangeScore`, `see.zig:162-178`):**
   If a side has both a pawn on rank 2/7 and its king attacking an undefended
   target on rank 1/8, `pieceOrder` picks `.king` ahead of `.pawn`, missing the
   `+800 cp` queen-promotion recapture bonus (`see.zig:165-168`).

## Unknowns

1. **Plain `u64` PEXT (`800 KiB` rook table) vs Pawnocchio-style compressed
   `u16` PEXT+PDEP (`200 KiB` rook table, `local/donors/pawnocchio/src/pext.zig:82-112`) on Ryzen 9 5950X:**
   Compressed fits inside Zen 3's `512 KiB` L2 cache per core, and Zen 3 has
   3-cycle hardware `pdep`, but Basilisk (`BAS-P26`) measured `-0.98%` NPS for
   `pdep` on the same 5950X. Must be decided empirically in `A.5.2` using
   `board_replay` + pooled NPS.
2. **Exact `bench 13` parity after fixing the `see_values.king = 0` LVA order bug:**
   `atLeast` on ranks 2–7 should be identical for `.king = 0` vs `.king = last`
   unless a back-rank promotion recapture (`exchangeScore`) or discovered-check
   king recapture occurs in `bench 13`. Must be checked as the first test in
   `A.5.3`; if any `bench 13` node diverges, isolate whether the divergence is
   the back-rank bug fix and log it explicitly rather than silently drifting.
3. **Move-order tie sensitivity in `A.5.3` movegen:**
   `src/search/ordering.zig` `Picker.takeAt` preserves generation order on equal
   scores. Rewriting `generatePawns` (bulk pinned pawns) or `generatePieces`
   (unpinned/pinned split) in a way that reorders emitted moves will change
   `bench 13` (`40,577,257`) even when the legal set is identical. `A.5.3` must
   keep exact emission order (and therefore exact `bench 13` parity) unless a
   reordering is explicitly justified and gated.

## Hypotheses

- **H1 (Adopted): Lean `makeMove` + lazy per-state caches + Basilisk-style
  pin-aware SEE + ray-guarded `isLegal` + full `givesCheck`.**
  Dropping dead state (`minor_key`, `non_pawn_key`, `MoveDelta`, eager
  `repetitionState` walk) trims `makeMove`; adding 1-byte `cache_flags` for lazy
  `pinned` / `checking_squares` / `blockers_for_enemy_king` eliminates 9.78M
  redundant pin scans with zero `makeMove` overhead; rewriting SEE around early
  no-defender exit + lazy empty-board sniper pins + king-last LVA cuts `see`
  from `32.7 ns` to `~10–12 ns` (`-18` to `-20 ns/node`); ray-guarding `isLegal`
  cuts `table_move_test` from `7.2 ns` to `~3–4 ns` (`-1.5` to `-2.0 ns/node`).
  Combined `bench 13` replay board cost drops from `80.7 ns/node` to `~45–52
  ns/node` (`-28` to `-35 ns/node`, roughly `+6%` to `+9%` real search NPS on
  top of PGO).
- **H2 (Rejected by trace evidence): Eager `pinned` + `checking_squares` in
  `makeMove` (Stockfish `edb0d9db` `set_check_info`, Pawnocchio `bd86090`
  `Board.updatePinners`).**
  Refuted by the `bench 13` utilization audit: `38.8%` of `makeMove` calls never
  generate moves, `91.8%` never query `checking_squares`, and eager computation
  adds `+4.2 ns` (Pawnocchio) to `+18 ns` (SF HCE) on every move and perft leaf.
- **H3 (Rejected): Stockfish-style pseudo-legal movegen + copy-make.**
  Stockfish's `legal_gen` (`76–87 ns`) and `make_unmake` (`35.8–54.5 ns`) are
  significantly slower than Manta's direct legal generator (`49.2 ns`) and
  in-place make/unmake (`17.8 ns`); copy-make would also violate Manta's
  caller-owned `PositionState` stack discipline and worsen the existing `memcpy`
  hot spot.
- **H4 (Empirically open for `A.5.2` A/B): Compressed `u16` rook PEXT+PDEP.**
  Plausible win only if L2-cache savings outweigh 3-cycle `pdep` latency in real
  search; default remains plain `u64` PEXT unless `A.5.2` measures a clean
  pooled-NPS win.

## Mandatory chess-domain reasoning & The Four Questions

Answering `docs/DESIGN.md` §1 ("The Four Questions") and all seven points of
`docs/rules/research.md` §2:

1. **Chess rules & CPU mechanisms (`Q1`, `#1`, `#6`):**
   - *Board transitions & repetition (`A.5.2`):* Chess moves modify at most 4
     squares, Zobrist `key` + `pawn_key`, castling/EP rights, and halfmove
     clocks. Dropping dead Zobrist keys and `MoveDelta`, keeping a flat
     `history_keys` ring/stack or lazy repetition walk (plus Marcel van Kervinck
     / Stockfish `96b1f64e` `Position::upcoming_repetition` Cuckoo table for
     Phase C), and caching `pinned` / `checking_squares` lazily per
     `PositionState` eliminates dead branches, pointer chasing, and duplicate
     slider ray scans.
   - *Pin-aware SEE (`A.5.3`):* Static exchange on `target` only needs pin
     filtering when an opponent attacks `target` AND an enemy sniper stands on
     an empty-board slider ray from the recapturing king (`D:\code\basilisk\src\board.cpp:1813-1841`).
     Checking `attackers & enemy == 0` before any pin or discovered-check work
     handles undefended captures and hanging quiets in one `attackersTo` call;
     always ordering `.king` last fixes both the `isAttackedByExcluding` hot-path
     waste and the rank-1/8 pawn-promotion bug.
   - *Direct legal movegen, `isLegal`, and `givesCheck` (`A.5.3`):* Reusing the
     lazy `pinned` bitboard across `tacticals` -> `non_tactical_quiets` /
     `quiet_checks` removes 9.78M redundant pin scans; guarding non-king,
     non-EP, non-castling `isLegal` with `checkers == 0` and
     `(rook_rays[king] | bishop_rays[king]) & from == 0` skips slider attack
     checks on ~85% of legal TT moves; full `givesCheck` (direct + discovered +
     EP + castling) completes the chess query surface.
2. **Producers, transformations, and consumers (`Q2`, `#2`):** Detailed in the
   Interaction Map below.
3. **Legal-position, terminal, draw/history, and special-move consequences (`Q3`, `#3`):**
   - `en_passant`: horizontal fifth-rank discovered-pin check remains exact via
     `isLegalEnPassantFrom`; EP capture in SEE removes the captured pawn from
     `occupied`; EP in `givesCheck` tests both direct check from `to` and
     discovered slider check after removing both `from` and the captured pawn.
   - `castling`: `givesCheck` places the rook on `f1`/`d1`/`f8`/`d8` with king
     removed from `e1`/`e8` and added on `g1`/`c1`/`g8`/`c8` (`D:\code\basilisk\src\board.cpp:1495-1504`); SEE keeps castling = `0 >= threshold`.
   - `promotions`: `tacticals` retains all four promotion pieces; SEE on rank
     1/8 retains pawn-promotion recapture surplus (`PROMO_SURPLUS = Q - P`,
     validated by `see_v1.tsv` rows 30–47 and 164–174).
   - `repetition` & `rule50`: `isSearchRepetition(pos, search_ply)` must preserve
     exact 2-fold-in-search vs 3-fold-across-root semantics (`draw.zig:40-45`,
     `draw.zig:119-149`), mate precedence at `rule50 == 100` (`draw.zig:49-55`),
     and `syzygy.zig:263` (`has_repeated` at root).
   - `double check`: `@popCount(checkers) > 1` restricts moves to king moves
     only; `isLegal` in check verifies `to` lies in `check_mask` for non-king
     moves.
4. **Score, bound, and provenance assumptions (`#4`):**
   - Pure board/movegen/SEE refactor: zero changes to score bands, TT layout,
     eval weights, or search policy. Exact `bench 13` (`40,577,257`) is the
     mandatory baseline invariant (any SEE rank-1/8 bug-fix divergence must be
     proven by diffing the exact move before accepting).
   - `src/chess/cuckoo.zig` is built and unit-tested in `A.5.2`, **not** wired
     into search pruning until Phase C (preserving search parity).
5. **Expected node, branch, cache, allocation, and thread behavior (`#5`):**
   - Zero heap allocations, zero locks, zero global mutable state (except
     immutable comptime/static lookup tables); worker-local `Position` /
     `PositionState` arrays stay 100% thread-safe with `@sizeOf(PositionState) <= 128`
     (target `<= 96` bytes if `checking_squares` stays compact or `<= 128` with
     `pinned[2]` + `checking_squares[5]` + `cache_flags`), aligned `<= 8`.
   - Eliminating `MoveDelta` + `minor_key` + `non_pawn_key` frees 36 bytes in
     `PositionState`, making room for lazy cache fields within the existing
     cache footprint (and keeping the hot prefix copied in `makeMove` to 32–40
     bytes instead of 96).
6. **Evidence that can refute the hypotheses (`Q4`, `#7`):** Listed in
   Falsifiers and Stop Conditions below.

## Interaction map

| State / API | Producer (`file:line`) | Consumers (`file:line`) | Audit verdict |
|---|---|---|---|
| `PositionState.minor_key` | `state.zig:44,56,80`; `transition.zig:27,170,350-390` | **ZERO production readers** (`state.zig:94`, `tests/state_invariants.zig` only) | **Drop in `A.5.2`** (re-add only when Phase C/G adds minor correction history). |
| `PositionState.non_pawn_key[2]` | `state.zig:45,57-59,81`; `transition.zig:28,171,350-390` | **ZERO production readers** (`state.zig:95-96`, `tests/state_invariants.zig` only) | **Drop in `A.5.2`** (re-add only when Phase C/G adds non-pawn correction history). |
| `PositionState.pawn_key` | `state.zig:43,54,79`; `transition.zig:26,169,350-390` | `src/eval/hce.zig:750` (pawn cache), `src/search/ordering.zig:48-95` & `src/search/baseline.zig:5180-5224` (pawn correction history), `tools/eval_residual.zig:178` | **KEEP** — live hot consumer in both eval and search. |
| `PositionState.delta` (`MoveDelta`) | `transition.zig:32,213-214,238-240,261-263,275-276` | `src/eval/hce.zig:131-136` is an empty no-op `{}`; `src/eval/contract.zig:22-25,89-91` (`ProbeEvaluator` unit test); `tests/search_baseline.zig` (`CountingEvaluator`/`TrackingHce`); `tests/state_invariants.zig:240,277`; `position.zig:144` | **Remove from hot `PositionState` and `transition.zig` in `A.5.2`.** Compute `MoveDelta` lazily/on-demand only for evaluators that opt in (`comptime Evaluator.needs_delta`), or remove `delta` from `PositionState` and pass `{ chess_move, moving, captured }` to `contract.Update` so `Hce.update` remains zero-cost without mutating `PositionState` on every move. |
| `PositionState.repetition` | `transition.zig:80,98-117` (`repetitionState` walks linked `previous` pointers on every `makeMove`) | `src/chess/draw.zig:40-45` (`isSearchRepetition`), `src/engine/syzygy.zig:263` (`has_repeated = position.current.repetition != 0`), `draw.zig:99,113,139,199` tests | **Replace in `A.5.2`:** remove eager `repetitionState` walk from `makeMove`; compute repetition lazily in `isSearchRepetition` / `hasRepeated` (called by `syzygy.zig:263` and `draw.zig:40`) using a flat key/state scan (avoiding linked-list pointer chasing and skipping the 15.4% fake makes and 100% of `perft`). |
| `PositionState.checkers` | `state.zig:68-73`; `transition.zig:81-86,183-188` | `movegen.zig:164,199,685`, `draw.zig:51`, `baseline.zig:2052,2054,3395,...` (read on almost every node + fake makes) | **KEEP eager in `makeMove`** (but optimize: `makeNull` already asserts `checkers == 0` — skip redundant `attackersToBy` call in `makeNull` in ReleaseFast, assert only in Debug!). |
| `pinned`, `checking_squares`, `blockers_for_enemy_king` | Currently **uncached** (`movegen.zig:172,215,587`) | `movegen.generateFor` (`tacticals`, `non_tactical_quiets`, `quiet_checks`), `givesDirectCheck`, future `givesCheck`, `isLegal` | **Add lazy per-`PositionState` cache in `A.5.2`**, cleared via 1-byte `cache_flags = 0` in `makeMove`/`makeNull` (zero cost when unused; populated on first demand via `position.ensurePins()` / `position.ensureCheckInfo()`). |
| `Hce.see_values.king = 0` + `see.pieceOrder` | `src/eval/hce.zig:119-126`, `src/chess/see.zig:238-250` | `see.atLeast` (`ordering.zig`, `baseline.zig:2029,2035,3344,3362,3387`), `see.of` (`tests/`) | **Fix in `A.5.3`:** `.king` is ALWAYS last in LVA order regardless of `values.king` (sentinel or 0); remove `values.king` dependence from LVA sorting. |
| `movegen.generate` emission order | `src/chess/movegen.zig:158-200` | `src/search/ordering.zig` (`Picker.takeAt` breaks equal-score ties by earlier list index) | **Preserve exact move order in `A.5.3`** (or prove zero `bench 13` drift before changing order). |
| `attacks.zig` PEXT guard | `src/chess/attacks.zig:36-38`, `build_support/artifact.zig:71-82`, `universal/dispatch.zig` | All slider attacks (`movegen`, `queries`, `see`, `hce`) | Already excludes Zen 1/2 (`znver1`, `znver2`, `bdver*`) at build and universal-dispatch time; `A.5.2` only benchmarks plain `u64` vs compressed `u16` PEXT+PDEP on 5950X. |

## Cheapest discriminating tests

1. **`A.5.2` state/cache/repetition test:**
   - `zig build test-fast` + `zig build check` (zero-alloc, state invariants, draw/repetition oracle parity, Cuckoo `upcomingRepetition` brute-force equivalence against 1-ply `makeMove` + `isSearchRepetition` over random/tactical FENs).
   - `board_micro_run.py` (`make_unmake`, `board_perft`, `staged_gen`) and `board_replay_run.py` (`none`, `gen`, `draw`, `all`) on `bench13.trace`.
   - Exact `bench 13` = `40,577,257` nodes (mandatory zero-drift check).
   - Plain `u64` PEXT vs compressed `u16` PEXT+PDEP A/B on `board_replay` + 3-cycle pinned `bench 13` + 200-position game cohort.
2. **`A.5.3` SEE/`isLegal`/movegen/`givesCheck` test:**
   - All **192 fixtures** in `tests/data/see_v1.tsv` (imported from Basilisk/Rarog — including all 41 `rarog-contract` + `rarog-repair` + `mirror` fixtures) tested against both `see.of` and threshold sweeps `see.atLeast(t)` for `t in {score-1, score, score+1}` plus a new rank-1/8 pawn-vs-king promotion regression test with `king = 0`.
   - `board_micro_run.py` against all 6 engines (`see_captures`, `see_quiets`, `table_move_test`, `staged_gen`, `quiet_gen`, `gives_check`, semantic oracle `checking = 657` PASS).
   - `board_replay_run.py` on `bench13.trace` (`see`, `gen`, `is_legal`, `gives_check`, `all`).
   - Exact `bench 13` = `40,577,257` nodes (and if the `.king = 0` back-rank fix alters any node, bisect that exact position/move before updating anything).

## Prospective prediction

Frozen before editing `src/chess/` (baseline HEAD `9af05ca`, plain native
ReleaseFast on idle Ryzen 9 5950X):

| Metric | Baseline (`9af05ca`) | Predicted after `A.5.2` | Predicted after `A.5.2 + A.5.3` | Confidence |
|---|---:|---:|---:|---|
| `cross-engine-board-v3` `make_unmake` | `17.77 ns/op` | `13.5–15.5 ns/op` | `13.5–15.5 ns/op` | High (matches Rarog `15.0 ns`) |
| `cross-engine-board-v3` `board_perft` | `3.80 ns/op` | `3.1–3.5 ns/op` | `2.9–3.4 ns/op` | Medium-High |
| `cross-engine-board-v3` `see_captures` | `32.68 ns/op` | `32.7 ns/op` | **`9.5–12.5 ns/op`** | High (Basilisk `10.9 ns`) |
| `cross-engine-board-v3` `see_quiets` | `35.32 ns/op` | `35.3 ns/op` | **`13.0–17.0 ns/op`** | High (Basilisk `16.2 ns`) |
| `cross-engine-board-v3` `table_move_test` | `7.19 ns/op` | `7.2 ns/op` | **`3.2–4.5 ns/op`** | High (Pawnocchio `4.26 ns`) |
| `cross-engine-board-v3` `staged_gen` | `56.55 ns/op` | `47.0–51.0 ns/op` | **`43.0–49.0 ns/op`** | Medium-High (Pawnocchio `46.5 ns`) |
| `cross-engine-board-v3` `gives_check` | N/A | N/A | **`2.5–5.5 ns/op`** | Medium-High |
| Replay `bench13.trace` `all` board (`timed - stub`) | `80.68 ns/node` | `68–74 ns/node` | **`45–54 ns/node`** (`-33%` to `-44%`) | High |
| Real search pooled NPS (`bench 13` + 200-pos cohort, PGO `pext`) | ~`2.45 M` (`bench 13`) | `+2%` to `+4%` | **`+6%` to `+10%`** (clearing `>= 0.95×` Basilisk comfortably) | Medium-High |

**Most likely failure modes:**
1. Lazy `PositionState` cache invalidation bug (forgetting to reset
   `cache_flags = 0` on `fen.parse`, `makeMove`, `makeNull`, or `rebind`) ->
   caught immediately by `state.isConsistent`, differential perft, and
   `board_replay --verify`.
2. Subtle `see.atLeast` edge-case regression on created pins, king legality with
   pinned defenders, or rank-1/8 promotion recaptures -> caught immediately by
   the 192-fixture `see_v1.tsv` test suite and `board_replay --verify` (`SEE`
   results on `45.4M` real search calls!).
3. Compressed `u16` PEXT+PDEP regressing real search NPS despite fitting in L2
   -> caught by the `A.5.2` A/B gate before keeping it.
4. `A.5.3` movegen refactor inadvertently changing tie-break move order and
   breaking `bench 13 = 40,577,257` -> caught immediately by `bench 13` check.

## Falsifiers and stop conditions

- **Correctness falsifier (hard stop):** Any failure in `zig build test-fast`,
  `differential_perft`, 192-fixture `see_v1.tsv`, Cuckoo brute-force equivalence,
  or `board_replay --verify` on `bench13.trace` rejects the edit until fixed.
- **Speed falsifier (`A.5.2`):** If lazy caching + state cleanup fails to cut
  `bench13.trace` `none`+`gen` board cost by `>= 4 ns/node` OR regresses
  `make_unmake` above `17.8 ns/op`, stop and return `A.5.2` to `RESEARCH`.
  Keep compressed `u16` PEXT+PDEP **only** if it improves BOTH `board_replay`
  `all` and the 200-position game-cohort pooled NPS by `>= +0.5%` with clean
  spread; otherwise retain plain `u64` PEXT.
- **Speed falsifier (`A.5.3`):** If rewritten SEE fails to reach `<= 14 ns/op`
  on `see_captures` (at least `2.3×` speedup) or fails to cut `bench13.trace`
  `see` marginal board cost from `29.5 ns/node` to `<= 13 ns/node`, stop and
  profile the generated assembly before proceeding.
- **Parent gate (`A.5.4`):** Pooled two-step NPS (`bench 13` + 200-position
  cohort) must show a clear gain over `9af05ca` and satisfy the roadmap floor
  (`>= 0.95×` Basilisk) at exact `bench 13` parity (unless an explicitly
  documented `king = 0` SEE bug fix changes `bench 13`, in which case run a
  clean verification check per `docs/rules/gating.md`).

## Decision

- **A.5.1:** `CLOSED` — live profile, six-engine `cross-engine-board-v3` suite,
  real-search `bench 13` replay harness (`223.3M` records, live-wire verified),
  and donor/consumer audit complete.
- **A.5.2:** `READY_FOR_IMPLEMENTATION` (class `I2`).
- **A.5.3:** `READY_FOR_IMPLEMENTATION` (class `I2`, depends on `A.5.2`).
- **A.5.4:** Remains `RESEARCH` until `A.5.2` and `A.5.3` are `IMPLEMENTED`
  (then executes full correctness/fuzz/perft/192-SEE-fixture/pooled-NPS gate).

## Implementation handoff — A.5.2

**Scope:** `src/chess/{position,state,transition,draw,attacks,cuckoo,root}.zig`,
`src/eval/contract.zig` (+ minimal call-site/test adaptation in `src/engine/syzygy.zig`,
`src/search/baseline.zig`, `tests/`).

1. **Drop dead state from `PositionState` (`src/chess/position.zig`, `state.zig`, `transition.zig`):**
   - Remove `minor_key: Key` and `non_pawn_key: [2]Key` from `PositionState`,
     `state.Derived`, `transition.xorPiece`/`xorPieceMove`, and
     `tests/state_invariants.zig`. Keep `pawn_key` untouched.
   - Remove `delta: MoveDelta` from `PositionState` and all `child.delta.append`
     writes from `transition.zig`. Update `eval/contract.zig` `Update` so
     evaluators receive `{ chess_move, moving, captured, direction }` (or gate
     delta construction behind `comptime Evaluator.needs_delta = false`, keeping
     `Hce.update` a zero-instruction no-op while preserving unit-test coverage
     for `ProbeEvaluator`/`TrackingHce`).
   - In `transition.makeNull`, keep `std.debug.assert(queries.attackersToBy(...) == 0)`
     as a debug assertion instead of recomputing `child.checkers` unconditionally
     in `ReleaseFast` (set `child.checkers = 0` directly since `parent.checkers == 0`
     is a precondition).
2. **Add lazy per-`PositionState` pin & check-info cache (`src/chess/position.zig`, `queries.zig`, `transition.zig`, `state.zig`):**
   - Add `cache_flags: u8 = 0` (`bit 0`: `pinned` valid, `bit 1`: `check_info`
     valid), `pinned: [2]Bitboard = @splat(0)` (or `pinned_us: Bitboard` +
     `blockers_them: Bitboard`), and `checking_squares: [5]Bitboard = undefined`
     (`pawn..queen`, indexed `0..4`). Note: keep `cache_flags = 0` on
     `makeMove`/`makeNull`/`fen.parse`/`PositionState{}` so `makeMove` writes
     **1 byte** and does **zero** slider work!
   - Keep `@sizeOf(PositionState) <= 128` and `@alignOf(PositionState) <= 8`
     (verify exact `PositionState` size and ensure `makeMove` copies only the
     hot non-cache fields — never copy `checking_squares` from `parent`!).
   - Provide `queries.pinnedPieces(value: *const Position)` (or `*Position` /
     interior-mutable `*PositionState` pointer `value.current`, since
     `value.current` is already `*PositionState` inside `Position` — no API
     churn for `*const Position` callers!) and `queries.checkInfo(value)` that
     compute once on cache miss, set the flag bit, and return the cached
     bitboards on subsequent calls at the same node.
   - Extend `state.isConsistent` to verify cached fields whenever their valid
     flag bit is set!
3. **Replace eager `repetitionState` walk with flat key/lazy repetition + add `src/chess/cuckoo.zig`:**
   - Remove `child.repetition = repetitionState(child)` from `transition.makeMove`.
   - Maintain a flat key array or walk `previous` lazily **only** inside
     `draw.isSearchRepetition(value, search_ply)` and a new `draw.hasRepeated(value)`
     (used by `src/engine/syzygy.zig:263`, replacing `position.current.repetition != 0`).
     Note: `draw.isSearchRepetition` must return early on `rule50 < 4 or plies_from_null < 4`,
     start at distance 4 (`distance = 4; distance <= limit; distance += 2`), and
     preserve exact 2-fold-in-search (`distance <= search_ply`) vs 3-fold-across-root
     semantics (proven against `draw.zig:119-149` oracle test!).
   - Implement `src/chess/cuckoo.zig` using Marcel van Kervinck / Stockfish
     `96b1f64e` (`src/position.cpp:1612-1664`) and Basilisk `8ad0f81`
     (`src/board.cpp:1663-1697`) exact `upcomingRepetition(value, search_ply)`
     algorithm: 8,192-entry Cuckoo tables (`keys[8192]`, `moves[8192]`, 3,668
     reversible non-pawn moves, comptime-verified count), exact `other` XOR
     cancellation check (`other ^= key(i-1) ^ key(i) ^ side`), `between`
     clearance test, and pre-root third-occurrence check. Export via
     `src/chess/root.zig` with exhaustive unit tests + brute-force 1-ply
     equivalence test; **do NOT wire into search pruning in `A.5.2`** (deferred
     to Phase C to keep `bench 13` unchanged).
4. **Benchmark plain `u64` PEXT vs compressed `u16` PEXT+PDEP (`src/chess/attacks.zig`):**
   - Existing `tier_options.use_pext` + `build_support/artifact.zig:71-82` +
     `universal/dispatch.zig` already exclude Zen 1/2 (`znver1`, `znver2`,
     `bdver*`).
   - Prototype Pawnocchio-style `u16` compressed rook table + `pdep` (`200 KiB`
     vs `800 KiB`) behind a temporary local comparison build, run
     `board_replay_run.py` on `bench13.trace` plus an idle 3-cycle pinned
     `bench 13` + 200-position game cohort check vs plain `u64` PEXT. Keep
     compressed **only** if it wins both cleanly (`>= +0.5%`); otherwise keep
     plain `u64` PEXT and record the measurement.
5. **Required `A.5.2` verification & non-goals:**
   - Gates: `zig build lint`, `zig build check`, `zig build test-fast`,
     exact `bench 13 = 40,577,257`, `board_micro_run.py` vs `9af05ca`,
     `board_replay_run.py --verify` + timing vs `9af05ca`.
   - **Non-goals:** Do NOT touch `see.zig`, `movegen.zig` generation logic
     (other than calling `queries.pinnedPieces`), `baseline.zig` search policy,
     or `hce.zig` weights.

## Implementation handoff — A.5.3

**Scope:** `src/chess/{see,movegen,queries}.zig`, `tests/data/see_v1.tsv`,
`tests/` (and updating `tools/board_micro.zig` to enable the `gives_check`
column once `movegen.givesCheck` exists).

1. **Fast pin-aware SEE (`src/chess/see.zig`) + 192-fixture suite (`tests/data/see_v1.tsv`):**
   - Copy `tests/data/see_v1.tsv` (192 fixtures, including all 41
     `rarog-contract` + `rarog-repair` + `mirror` rows, first-party Basilisk/Rarog
     test data) into Manta `tests/data/see_v1.tsv` and add a Zig test verifying
     both `see.of` and `see.atLeast(score-1 / score / score+1)` on every row,
     plus a regression fixture testing rank-1/8 pawn-promotion recapture with
     `king = 0` (`Hce.see_values`).
   - **Fix the `.king = 0` LVA sort bug:** `pieceOrder` sorts only `.pawn`,
     `.knight`, `.bishop`, `.rook`, `.queen`; `.king` is ALWAYS tested last and
     never compared against `values.king` (checking `(attackers & ~by_color[side] & occupied) != 0`
     exactly as Basilisk `8ad0f81` `board.cpp:1877` / Stockfish `position.cpp:1578`
     do — note the unfiltered opponent attacker set is mandatory so a pinned
     enemy defender still forbids `K x target`!).
   - **Adopt Basilisk's fast pin-aware SEE structure** (`D:\code\basilisk\src\board.cpp:1755-1904`):
     1. Fast initial gain / `occupant` early exits (`balance < 0 -> false`,
        `balance <= 0 and !promo_sq -> true`) with `i32` arithmetic (not `i64`).
     2. Compute `occupied` after removing `from` (and `target` / EP pawn), then
        compute `attackers = queries.attackersTo(value, target, occupied) & occupied`.
     3. **Immediate no-defender exit:** `if (attackers & enemy == 0) return true;`
        — skips ALL sniper/pin/discovered-check work on undefended captures and
        safe quiets!
     4. Guard `discoversCheckAwayFromTarget` (if kept for exact parity with
        existing Manta SEE tests) behind a 1-instruction empty-board ray check
        `(rook_rays[enemy_king] | bishop_rays[enemy_king]) & from.bit() != 0`
        AND run it only after the no-defender check above!
     5. Precompute `snipers[2]` once from `attacks.rook_rays[king]` /
        `attacks.bishop_rays[king]` (already statically tabulated in
        `attacks.zig:26-27`!). Filter pinned attackers lazily only when
        `snipers[side] & occupied != 0`, checking `between[king][sniper] & occupied`
        has popcount 1 and `line[king][sniper] & target == 0`.
     6. Keep rank-1/8 `promo_sq` promotion-recapture handling inside the fast
        `exchangeAtLeast` loop (Basilisk `board.cpp:1793-1900` `promo_threat`),
        avoiding the slow fallback to full `exchangeScore` on every back-rank
        capture!
     7. Test exact `bench 13 = 40,577,257` immediately after the `.king`-last
        fix and after the full SEE rewrite.
2. **Ray-guarded fast `isLegal` (`src/chess/movegen.zig:92-120`):**
   - Keep `isPseudoLegal` first (all arbitrary/corrupted TT moves must still be
     rejected cleanly).
   - For `.normal` and `.promotion` non-king moves:
     - When `value.current.checkers == 0`: if `pinned` cache is valid, check
       `pinned & from.bit() == 0 or line[king][from] & to.bit() != 0` in 3
       instructions; if `pinned` cache is NOT valid, check
       `(attacks.rook_rays[king] | attacks.bishop_rays[king]) & from.bit() == 0`
       first (1 instruction — returns `true` immediately on ~85% of TT moves!),
       and only when `from` sits on a king ray test `line[king][from] & to.bit() != 0`
       or slider attack along that single ray!
     - When `value.current.checkers != 0`: reject immediately if
       `@popCount(checkers) > 1`; otherwise require `to.bit() & check_mask != 0`
       AND the same ray/pin check on `from`.
   - Keep `legalCastling`, `isLegalEnPassantFrom`, and king-move
     `isAttackedByExcluding` exact.
3. **Staged legal movegen without duplicate work (`src/chess/movegen.zig`):**
   - Read `pinned` from `A.5.2`'s lazy `PositionState` cache instead of calling
     `pinnedPieces` on every `generate` call (eliminates 9.78M redundant pin
     scans across `tacticals` -> `non_tactical_quiets` / `quiet_checks`).
   - Add `noalias` / clean comptime specialization where helpful and eliminate
     redundant `pinned & from.bit()` branches for unpinned sliders (`pieces & ~pinned`
     fast loop + `pieces & pinned` loop) **while verifying exact move-list order
     or exact `bench 13 = 40,577,257` parity** (`ordering.zig` tie-break order!).
   - Optimize `generateKing`: avoid testing king moves when `destinations == 0`,
     and check whether bulk/slider-filtered `isAttackedByExcluding` improves
     `generateKing` (`~1.7%` of `bench 13`).
4. **Full `givesCheck` query (`src/chess/movegen.zig`):**
   - Add `pub fn givesCheck(value: *const position.Position, chess_move: move.Move) bool`
     handling all four move kinds:
     - Direct check via lazy `check_info.checking_squares[resulting_piece_type]`
       (for `.normal` and `.promotion`, using `promotionPiece()`).
     - Discovered check via lazy `check_info.blockers_for_enemy_king & from.bit() != 0`
       and `attacks.line[enemy_king][from] & to.bit() == 0` (for `.normal` and
       `.promotion`).
     - `.en_passant`: direct pawn check from `to` OR slider attack on
       `enemy_king` with `occ = (occupied ^ from ^ ep_pawn) | to`.
     - `.castling`: rook attack from `rook_to` on `enemy_king` with post-castle
       `occ` (`D:\code\basilisk\src\board.cpp:1495-1504`).
   - Keep `givesDirectCheck` intact for `baseline.zig`'s existing ADR-0071 C
     contract (so `bench 13` stays exact in `A.5.3`). Enable the `gives_check`
     column in `tools/board_micro.zig` and verify exact oracle `checking = 657`.
5. **Required `A.5.3` verification & non-goals:**
   - Gates: `zig build lint`, `zig build check`, `zig build test-fast` (with
     all 192 `see_v1.tsv` fixtures), `differential_perft`, exact `bench 13 = 40,577,257`,
     `board_micro_run.py` vs all 6 engines (`checking = 657` PASS),
     `board_replay_run.py --verify` + timing vs `A.5.2` and `9af05ca`.
   - **Non-goals:** Do NOT change search pruning policies, move-ordering
     scores, or HCE weights. Replacing the 6.01M fake `makeMove` pairs in
     `baseline.zig:2045,3391` with `givesCheck` is behavior-exact (`bench 13 = 40,577,257`)
     and worth evaluating either as a separate verified follow-up or at the
     start of Phase C once `A.5` completes.

## Non-blocking out-of-scope findings

1. **`runtime` takes `6.02%` of `bench 13` (`memcpy` `~5.4%` + `__chkstk_ms` `~0.51%`):**
   Large stack frames / struct copies inside search (`baseline.zig` / `ordering.zig`
   PV or `MoveList` copying) trigger Windows stack-probe (`__chkstk_ms`) and
   heavy `memcpy`. High-value Phase C search-frame optimization target; out of
   scope for `A.5`.
2. **`buildAlignedReleaseFast` (`build.zig`) does not install `manta.pdb` into `zig-out/bin/`:**
   `addInstallBinFile` installs only `manta.exe`, leaving the matching `.pdb`
   buried under `.zig-cache/o/<hash>/manta.pdb`, which makes `tools/profile.py`
   fail symbolization unless the `.pdb` is copied manually alongside
   `zig-out/bin/manta.exe`. Small `build.zig` fix to install the emitted `.pdb`
   artifact alongside `manta.exe` on Windows.
3. **Search-layer redundant board work (Phase C candidates):**
   - `baseline.zig:2045` and `baseline.zig:3391` perform `6,014,747` (`15.4%`)
     fake `makeMove`+`unmakeMove` pairs solely to test `value.current.checkers != 0`
     before pruning — removable with exact `bench 13` parity once `movegen.givesCheck`
     ships in `A.5.3`.
   - `baseline.zig:3362,3387` calls `seeAtLeast` twice in quiescence (once at
     `0`, then at `delta_threshold`) and generates moves before all stand-pat
     checks in some paths.

## Amendments

### Amendment 1 (2026-12-06): `.king = 0` SEE LVA-sort fix is a Case-3 behavioral change

Testing an isolated fix in `src/chess/see.zig` (`nonKingPieceOrder`, always
testing `.king` last regardless of `Hce.see_values.king = 0`, plus a back-rank
pawn-promotion regression test) passed `zig build test-fast` but changed
`bench 13` from **`40,577,257` (EBF `2.832`)** to **`16,195,477` (EBF `2.807`)**,
altering scores and node counts across 20+ of the 40 bench positions (notably
`bench 39/40`: `-31978` / `25.81M` nodes -> `-2049` / `3.07M` nodes).

`manta-board-replay --verify` on `bench13.trace` pinpointed the exact first
divergence at record `5,499,775` (root 1 Kiwipete after `d5e6 a6e2 e6f7 e8d8
e1e2 h3g2 f7f8b b4c3 e5g6 f6e4 g6e7 g2h1q a1h1 h8f8 b2c3`, SEE move `e4f2`,
`threshold = 0`, recorded `0` vs `.king`-last `1`):
- Under the old `.king = 0` sort order, White picked `Kxf2` before `Qxf2`
  (leaving White's `Qf3` shielding `Kf2` from Black's `Rf8`, giving net `-220`
  for Black -> `false`).
- Under standard LVA ordering (`.king` last — Stockfish, Basilisk, Rarog,
  Pawnocchio), White picks `Qxf2`, unblocking `Rf8` (`Rxf2+ Kxf2`, net `+180`
  for Black -> `true`).

**Consequence (`docs/rules/gating.md` §2):** Fixing `.king = 0` (either
standalone or as part of `A.5.3`'s pin-aware SEE rewrite) is **not** a
zero-game Case-1 repair — it is a Case-3 shared-search behavioral change
requiring a registered maintainer SPRT (`[-5, 5]` for an isolated repair, or
`[-5, 5]` / `[0, 3]` for `A.5.3` + `bench 13` fingerprint re-baseline after
passing). The isolated `see.zig` edit was therefore deferred so `A.5.2` stayed
exact at `bench 13 = 40,577,257` and `bench13.trace --verify` PASS.

### Amendment 2 (2026-12-06): `A.5.2` measured outcomes, 7-engine objective cross-engine read, and plain `u64` PEXT verdict

All idle-host Ryzen 9 5950X verification reads for `A.5.2` (`097fa3d` / `3f21620`)
completed cleanly (`0` competitors, `semantic_disagree: []`, exact `bench 13 = 40,577,257`):

1. **Manta `A.5.2` vs `9af05ca` (`local/tools/results/a52-board-v3/manifest.json`, `local/tools/results/a52-replay-bench13/manifest.json`, `7.18%`–`11.9%` CPU):**
   - `cross-engine-board-v3` (`checksums_differ: []`): all 9 columns improved (`make_unmake` `17.20 -> 15.09 ns/op`, `-12.3%`; `capture_gen` `12.58 -> 12.00`, `-4.6%`; `staged_gen` `54.53 -> 52.19`, `-4.3%`; `quiet_gen` `46.91 -> 45.48`, `-3.0%`; `see_quiets` `34.44 -> 33.62`, `-2.4%`; `legal_gen` `46.77 -> 45.85`, `-2.0%`; `see_captures` `31.54 -> 30.92`, `-1.9%`; `board_perft` `3.70 -> 3.63`, `-1.7%`; `table_move_test` `7.02 -> 6.97`, `-0.7%`).
   - `bench13.trace` replay (`checksums_differ: []`): `none` board `15.635 -> 12.354 ns/node` (`-3.281`, **`-21.0%`**); `gen` board `42.888 -> 38.587 ns/node` (**`-4.301`, `-10.0%`**, clearing the `>= 4 ns/node` falsifier); `draw` board `15.614 -> 13.118 ns/node` (`-2.496` net; lazy `draw` marginal `+0.764`); `all` timed `103.865 -> 100.912 ns/node` (`-2.953`, `-2.8%`), board `78.716 -> 76.875 ns/node` (`-1.841`, `-2.3%`).
2. **Objective 7-binary `cross-engine-board-v3` (`local/tools/results/a52-board-v3-all7/manifest.json`, `8.00%` CPU, `0` competitors):**

   | Column (`ns/op`) | Manta `A.5.2` plain | Manta `A.5.2` `pdep_u16` | Basilisk `696e8f6` | Rarog `611307e` | SF19 `edb0d9db` | SF HCE `9587eeeb` | Pawnocchio `bd86090` |
   |---|---:|---:|---:|---:|---:|---:|---:|
   | `legal_gen` | `46.78` | `44.84` | `48.37` | `64.76` | `74.11` | `85.25` | `41.80` |
   | `capture_gen` | `12.25` | `11.78` | `18.50` | `21.46*` | `10.47*` | `13.94*` | `16.09*` |
   | `quiet_gen` | `46.70` | `44.58` | `47.34` | `44.95*` | `29.28*` | `29.98*` | `36.47*` |
   | `staged_gen` | `52.20` | `51.17` | `57.77` | — | — | — | `45.30` |
   | `make_unmake` | `15.16` | `15.40` | `16.99` | `14.64` | `53.09` | `34.97` | `21.34` |
   | `see_captures` | `31.04` | `30.21` | `10.69` | `14.06` | `6.56*` | `6.80*` | `12.42‡` |
   | `see_quiets` | `33.71` | `32.25` | `15.83` | — | — | — | `15.72‡` |
   | `table_move_test` | `7.00` | `6.97` | `4.92` | — | — | — | `4.16` |
   | `board_perft` | `3.64` | `3.68` | `3.27` | `4.11` | `6.22` | `5.13` | `4.92` |
   | `gives_check` | N/A | N/A | `6.58` | `8.09` | `3.46` | `3.24` | `2.20` |

3. **Plain `u64` PEXT (`800 KiB`) vs Pawnocchio-style compressed `u16` PEXT+PDEP (`200 KiB`) verdict — RETAIN PLAIN `u64` PEXT:**
   - Isolated trace replay (`local/tools/results/a52-pdep-replay/manifest.json`, `8.05%` CPU, `checksums_differ: []`): `pdep_u16` reduced `all` timed `100.327 -> 99.067 ns/node` (`-1.26%`) and board `76.303 -> 73.858 ns/node` (`-3.20%`) while shrinking the binary by `613,376 B`.
   - Real 200-position game-cohort search (`local/tools/results/a52-pdep-nps-games/read.txt`, `Hash=64`, `0.8%`–`0.9%` CPU, `0` disturbed cycles, exact tree parity): plain `1,640,388 NPS` vs `pdep_u16` `1,641,678 NPS` (**`+0.08%`, `95% CI -0.59%..+0.75%`, `closed NO_CHANGE by step 1`**).
   - Because `pdep_u16` failed the prospective `>= +0.5%` 200-position game-cohort gate, plain `u64` PEXT is retained in `src/chess/attacks.zig` and **`A.5.2` is `CLOSED 2026-12-06`**.

### Amendment 3 (2026-12-06): `A.5.3` implementation, ReleaseFast `std.debug.assert(isLegal)` discovery, and local verification

`A.5.3` landed in commits `d020a73` (engine + tests + `tests/data/see_v1.tsv`) and `0e5a0de` (`tools/board_micro.zig` `gives_check` + `tools/diag/board_replay_run.py` `--allow-verify-diff`):

1. **Disassembly audit finding (`src/chess/see.zig`):** Initial non-idle smoke of the rewritten SEE measured `see_captures = 21.07 ns/op` (failing the `<= 14 ns/op` falsifier). Disassembling `atLeast__func_36` (`2,570 B`) with `llvm-objdump` revealed that `std.debug.assert(movegen.isLegal(value, chess_move))` was **still calling `isLegal` on every `ReleaseFast` SEE call** (`callq isLegal`) because Zig evaluates non-inlined function calls inside unguarded `std.debug.assert(...)` even in `ReleaseFast`! Similarly, `givesCheck` (`1,135 B`) was spilling all 8 callee-saved registers because the cold `queries.checkInfo` miss path and rare special-move paths were inlined.
2. **Fixes applied:**
   - Guarded `std.debug.assert(movegen.isLegal(...))` inside `if (std.debug.runtime_safety)` in `see.atLeast` and `see.of`, checked `balance < 0` before reading `board[from]`, hoisted `side_snipers`, and outlined `pinFilteredSnipers`.
   - Outlined `populatePinnedPieces` and `populateCheckInfo` (`noinline` + `@branchHint(.cold)`) in `src/chess/queries.zig`.
   - Replaced the 6-way `switch` in `movegen.givesCheck` with a branchless `[7]Bitboard` table and outlined `givesCheckSpecial` (`noinline` + `@branchHint(.cold)`).
   - Added zero-PEXT ray+`between` checks in `isPseudoLegal` and `givesDirectCheck`, ray-guarded `isLegal` (reusing cached `pinned` or 1-instruction empty-board king-ray guard when cold), and branch-split unpinned/pinned `generatePieces` + early-exit `generateKing`/`generatePawns`.
3. **Local verification gates passed:**
   - `zig build lint` PASS, `zig build test-fast` PASS, `zig build fuzz` PASS, `zig build test -Doptimize=Debug` (all 19 test roots + 27 UCI transcript cases) PASS, `zig build differential-perft` vs Stockfish (`200` positions, depth `3`, `4,766,391` leaves) PASS.
   - `tests/chess_differential.zig`: all **192/192 `tests/data/see_v1.tsv` fixtures** PASS for both `king = 20,000` and `king = 0`, back-rank pawn-vs-king promotion with `king = 0` regression PASS, `givesCheck` oracle PASS, `isLegal` cold/warm cache PASS, and exhaustive `65,536`-encoding `expectExactMoveSet` PASS.
   - `manta-board-micro-a53.exe --preflight-only`: PASS (`checking = 657`, `14,085/14,085` `givesCheck == makeMove` agreement, `see_ge0 = 326`, identical checksums on all 9 prior columns). Non-idle smoke: `see_captures 10.79 ns/op`, `see_quiets 16.03 ns/op`, `table_move_test 4.69 ns/op`, `gives_check 2.99 ns/op`.
   - `manta-board-trace-record-a53.exe` -> `a53-trace-bench13/bench13.trace`: `111,895,746` records, `16,195,477` nodes (EBF `2.807`), `manta-board-replay-a53.exe --verify` PASS across all `111,895,746` records.
   - Note: `tests/bench_qualification.zig` `ReleaseSafe` snapshots (`bench 6 = 355,879 -> 355,893`, `bench 13 = 40,577,257 -> 16,195,477`, plus 22 archived `MAN-S*` snapshots) intentionally remain un-updated until `A.5.4`'s Case-3 SPRT confirms the `.king = 0` SEE behavioral repair.
4. **Idle-host 5950X verification (`A.5.3` `CLOSED 2026-12-06`):**
   - **7-binary objective `cross-engine-board-v3` (`local/tools/results/a53-board-v3-all7/manifest.json`, `4.83%` CPU before, `0` competitors, `semantic_disagree: []`):**

     | Column (`ns/op`) | Manta `A.5.3` (`0e5a0de`) | Manta `A.5.2` (`097fa3d`) | Basilisk `696e8f6` | Rarog `611307e` | SF19 `edb0d9db` | SF HCE `9587eeeb` | Pawnocchio `bd86090` |
     |---|---:|---:|---:|---:|---:|---:|---:|
     | `legal_gen` | `45.84` | `46.48` | `48.49` | `65.27` | `73.11` | `84.09` | `41.72` |
     | `capture_gen` | `11.76` | `12.21` | `18.33` | `21.42*` | `10.39*` | `14.23*` | `15.94*` |
     | `quiet_gen` | `44.58` | `46.46` | `47.70` | `44.99*` | `28.99*` | `30.02*` | `36.10*` |
     | `staged_gen` | `50.94` | `51.89` | `57.77` | — | — | — | `44.73` |
     | `make_unmake` | `15.19` | `15.06` | `16.86` | `14.56` | `52.87` | `35.40` | `21.08` |
     | `see_captures` | **`10.25`** | `30.70` | `10.47` | `13.89` | `6.54*` | `6.54*` | `12.14‡` |
     | `see_quiets` | **`15.17`** | `33.79` | `15.74` | — | — | — | `15.56‡` |
     | `table_move_test` | **`4.43`** | `6.95` | `4.87` | — | — | — | `4.12` |
     | `board_perft` | `3.64` | `3.63` | `3.24` | `4.16` | `6.25` | `5.14` | `4.89` |
     | `gives_check` | **`2.83`** | N/A | `6.56` | `8.01` | `3.44` | `3.22` | `2.18` |

     Manta `A.5.3` beats Basilisk on **9 of 10 columns** (`#1` pin-aware legal SEE on `see_captures` and `#1` overall on `see_quiets`), beats both Stockfish 19 and Stockfish HCE on `make_unmake`, `legal_gen`, `board_perft`, and `gives_check`, and clears the `<= 14 ns/op` `see_captures` falsifier by `3.75 ns/op`.
   - **3-way `bench13.trace` replay (`local/tools/results/a53-replay-bench13/manifest.json`, `5.69%` CPU before, `0` competitors, `checksums_differ: ['all', 'see']`, `all` spread `0.35%–1.15%`):**
     - `see` marginal board cost: **`28.81 -> 28.10 -> 9.22 ns/node`** (**`-19.59 ns/node`, `3.12×` faster**, clearing the `<= 13 ns/node` falsifier by `3.78 ns/node`).
     - `all` board cost (`timed - stub`): **`78.46 -> 76.36 -> 57.53 ns/node`** (**`-20.93 ns/node`, `-26.7%`**); full timed `all`: **`103.59 -> 100.46 -> 81.61 ns/node`** (`-21.97 ns/node`, `-21.2%`).
     - `none`, `gen`, `gives_check`, `is_legal`, `draw`: 100% identical checksums across all `223,258,346` records (`none` `-19.0%`, `gen` `-7.6%`, `is_legal` `-17.8%`, `gives_check` `-17.4%`, `draw` `-15.2%`).
