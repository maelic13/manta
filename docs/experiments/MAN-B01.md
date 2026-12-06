# MAN-B01 — A.5 board state, lazy pin/check caches, pin-aware SEE, and `.king = 0` LVA repair

- Date / owner: 2026-12-06 / maintainer
- Baseline SHA / candidate SHA / dirty-diff hash: `9af05ca` (`master`) / `9170cf2` (`a5-board-movegen-see`, plus this registration commit; clean tree, no dirty diff)
- Binary / compiler / build tier / PGO identity: `zig 0.17.1`, `-Dtier=pext -Dpgo=true` (`ReleaseFast`, matched single PGO build per arm via `tools/build_test.ps1` into `local/tools/results/a54-engines/manta-a54-{base,cand}.exe`, hashes recorded in sidecar `.json` manifests and run provenance)
- Research question: Does the complete `A.5` board, move-generation, and pin-aware SEE rework (`A.5.2` + `A.5.3`, including the `.king = 0` LVA-sort defect repair in `src/chess/see.zig`) pass the Case-3 `[-5, 5]` nElo repair gate without strength regression against `master` (`9af05ca`), while delivering the expected real-search throughput gain?
- Hypothesis / proposed mechanism:
  1. `A.5.2` shrank `PositionState` to `72 B`, removed dead `minor_key`/`non_pawn_key`/`MoveDelta` and eager repetition walks, and added lazy per-node `pinned`/`check_info` caches (`-19.0%` `make/unmake`+`null` and `-7.6%` `gen` on `bench13.trace` replay).
  2. `A.5.3` replaced `src/chess/see.zig` with a Basilisk-style `i32` pin-aware SEE, fixed the `Hce.see_values.king = 0` LVA-sort defect (where `.king` sorted ahead of pawns/minors/queens on recaptures), guarded the `std.debug.assert(movegen.isLegal(...))` check behind `std.debug.runtime_safety` (removing 45.4M `isLegal` calls in `ReleaseFast`), ray-guarded `isLegal`, eliminated PEXT in `isPseudoLegal`/`givesDirectCheck`, and added full `givesCheck`.
  3. Combined `A.5.2` + `A.5.3` cut total board replay cost on `bench13.trace` by `-26.7%` (`78.46 -> 57.53 ns/node`, `see` marginal `28.81 -> 9.22 ns/node`, `3.12×` faster), which at time-controlled `3+0.03` should provide a clear speed gain on top of fixing mispriced king-capture SEE decisions.
- Competing hypotheses:
  - H0 (harmful interaction): Fixing `.king = 0` LVA ordering shifts `bench 13` from `40,577,257` (EBF `2.832`) to `16,195,477` (EBF `2.807`); if `MAN-S29`/`MAN-S36` search thresholds were over-adapted to the old mispriced king-SEE behavior, per-node quality could drop enough to offset the NPS speedup.
- Interacting mechanisms / consumers: `src/chess/{position,transition,queries,movegen,see,draw,cuckoo}.zig`, `src/eval/contract.zig`, `src/search/{baseline,ordering}.zig` (`see.atLeast` in move ordering, pruning, and quiescence).
- **PRE-REGISTERED PREDICTION (freeze before exposure):**
  - Expected diagnostic movement: `bench 13` `40,577,257` (EBF `2.832`) -> `16,195,477` (EBF `2.807`); `bench 6` `355,879` -> `355,893`; 200-position game-cohort pooled PGO NPS `+4%` to `+10%` over `9af05ca` (expected `>= 0.95×` Basilisk).
  - Expected Elo sign/range, if defensible: `+3` to `+12` nElo at `3+0.03` 1T (`+4` to `+7` from board/SEE NPS gain plus `-1` to `+5` from fixing `.king = 0` SEE ordering).
  - Probability positive/useful and confidence basis: ~90% probability of passing `[-5, 5]` H1 (high confidence from verified `3.12×` SEE speedup, `-26.7%` total board replay cost, 192/192 `see_v1.tsv` fixture parity, and 1,000-position differential perft parity).
  - Most likely failure mode: Subtle search-threshold interaction with the fixed `.king = 0` SEE on king-capture tactics reducing per-node Elo enough to stall near `0` nElo (or an unforeseen PGO profile variance gap between the two single SPRT builds).
- Falsification criteria: `H0` rejection on `[-5, 5]` nElo, cap exhaustion (`10,000` pairs) without `H1`, fault/time-loss rate `> 0.5%`, or pooled 200-position game-cohort PGO NPS regression vs `9af05ca`.
- Cheapest prior falsifier: Passed — `192/192` `tests/data/see_v1.tsv` fixtures (`king = 20,000` and `king = 0`), `1,000`-position depth-3 differential perft vs Stockfish (`24,908,218` leaves), `zig build fuzz`, all 19 Debug test roots + 27 UCI transcript cases, idle 7-engine `cross-engine-board-v3` (`see_captures 10.25 ns/op`, #1 pin-aware legal SEE), and idle 3-way `bench13.trace` replay (`see` marginal `28.81 -> 9.22 ns/node`, `all` board `-26.7%`).
- Registered gate, verbatim command, and stop rule:
  - Gate: Case-3 repair SPRT (`[-5, 5]` nElo, `alpha = 0.05`, `beta = 0.05`, pentanomial normalized model, `--max-pairs 10000` / `20,000` games cap, `--seed 20261206`).
  - Stop rule: Accept and re-baseline `bench 13 = 16,195,477` (`tests/bench_qualification.zig`, `docs/rules/engine.md`, `docs/PLAN.md`) on clean `H1` with fault rate `<= 0.5%` and passing pooled-NPS read; reject and investigate on `H0` or unresolved cap stop.
  - Verbatim command:
    ```powershell
    python tools/colosseum.py --mode sprt --bracket repair --engine-a local/tools/results/a54-engines/manta-a54-cand.exe --engine-b local/tools/results/a54-engines/manta-a54-base.exe --name-a a54-cand --name-b master-9af05ca --max-pairs 10000 --seed 20261206 --expect-bench 16195477 --expect-bench 40577257 --dir local/tools/results/man-b01-sprt
    ```
- Full conditions / provenance:
  - Harness: `colosseum-cli 0.5.0` (SHA-256 `81EA6CBA88F36B62E3F324B61C321A803D67DAA6CC5687B456E13A536F91A08B`), profile `tools/colosseum/sprt-repair.toml` (`elo0 = -5`, `elo1 = 5`, `alpha = 0.05`, `beta = 0.05`).
  - Opening book: `tools/books/UHO_Lichess_4852_v1.epd` (SHA-256 `7A7F6470615A69C6CF23D565417701D38732876F480AF90D67B42ABADE35644A`), paired/reversed in random order, seed `20261206`.
  - TC / resources: `3+0.03`, `20 ms` margin, `Hash=64`, `Threads=1`, concurrency `14`, physical core placement (`placement = "auto"`, `headroom-cores = 1`), `engine-processes = "per-slot"`, zero adjudication (`ADR-0071` / `natural-v1`), `<= 0.5%` fault ceiling.
  - Expected / worst-case wall time: ~15–30 min (expected `~400–1,000` pairs at `+4` to `+10` nElo), worst-case ~4.5 h (`10,000` pairs); storage `< 50 MiB`; checkpoint/resume directory `local/tools/results/man-b01-sprt`.
- Result:
  - Diagnostics: Pending maintainer run (`bench 13 = 16,195,477` / EBF `2.807` vs `40,577,257` / EBF `2.832`; pooled PGO NPS pending).
  - Games/verdict: Pending maintainer run.
- Disposition: open
- **PREDICTION CALIBRATION (append after exposure):**
  - Original prediction (do not rewrite): Pending.
  - Observed result; sign and magnitude reasonable?: Pending.
  - Proposed causal mechanism supported?: Pending.
  - Missed interaction or instrument failure?: Pending.
  - Confidence over/under-calibrated?: Pending.
- Postmortem: Pending.
- Conditional lesson: Pending.
- Retry trigger or `closed`: Pending.
- Artifacts / commits: `analysis/a5_1_board_movegen_see_audit.md`; engine commits `097fa3d`, `d020a73`, `0e5a0de`.
