# MAN-E23 — `B.2.3` exact-parity `sf_11` HCE throughput pooled PGO NPS gate

- Date / owner: 2026-12-10 / maintainer
- Baseline SHA / candidate SHA / dirty-diff hash:
  - Baseline: `local/tools/pools/man-e22-cand` (`5019891` with `-Deval-rebuild=true`, semantically identical to `c133bda` pre-`B.2` `sf_11` HCE — zero runtime diff in `src/eval/sf11*.zig` or `src/engine/runtime.zig`; `4` clean PGO `pext` builds on `zig 0.17.1`, `git_dirty: false`, `bench 13 = 23,533,118`).
  - Candidate: `B.2.2` engine commits `5dae6ee`, `ddc5f7d`, `e2825e9`, `5285d58`, `6ba4b69` (built cleanly from `HEAD` after this registration commit on `b0-sf11-hce-research`; clean tree, no dirty diff).
- Binary / compiler / build tier / PGO identity: `zig 0.17.1`, `-Dtier=pext -Dpgo=true` (`ReleaseFast`), `4` independent clean PGO builds per arm via `tools/nps_build_pool.py` into `local/tools/pools/man-e23-cand` compared against existing `local/tools/pools/man-e22-cand` (hashes recorded in `manifest-pext.txt` and `raw.json`).
- Research question: Does the `B.2.2` exact-parity evaluation throughput pass (`@Vector(2, i32)` `Tapered`, `[64][64]u8` `square_distance` LUT, `EvalContext.initInPlace`, lossless 40-bit `4,096 × 32 B` `MaterialTable` + `endgame.classifyMaterial` dispatch gate + cached `generalScaleFactor`, single-loop `occupied()` + `4 KiB` `Score2` `computePsq`, zero-byte 2-slot Lane B shelter micro-cache + Lane A `winnable` flags, branchless single-call bishop pawn xray + slim early-exit `weak_queen`, and two-way `PositionState.pinned` <-> `eval` `blockers_for_king[stm]` reuse when `checkers == 0`) deliver a pooled PGO `pext` NPS speedup `>= +0.5%` (95% CI > 0) on both `bench 13` and the frozen `200`-position game cohort (`tools/nps_positions_v1.jsonl`, `Hash=64`, `186k` nodes) at 100% exact `bench 13 = 23,533,118` / `12,181/12,181` 42-field integer parity?
- Hypothesis / proposed mechanism:
  1. `B.2.1` ([b2_1_eval_speed_profile.md](../../analysis/b2_1_eval_speed_profile.md)) measured active inclusive `eval` at `24.7%` (`~117.5 ns/node`) on `games200` and identified redundant per-call material/imbalance/endgame dispatch, scalar 2-lane `Score2`/`Tapered` arithmetic, runtime `chebyshevDist`, 288-byte `EvalContext` return copy, 10-loop `computePsq`, `24.79%` Lane B shelter misses, duplicate bishop pawn-xray PEXT calls, and unshared `PositionState.pinned` king blockers.
  2. `B.2.2` eliminated those exact redundancies with zero `PositionState` growth (`72 B`), zero per-node allocations at 1T/4T, and exact `bench 13 = 23,533,118` / `12,181/12,181` parity (dropping net-negative `Sf11.State` `psq_stack` and `40/60%` PEXT ray-guard branches empirically during implementation), raising local non-PGO `ReleaseFast -Dtier=pext` `bench 13` by `+14.51%` (`2.349M -> 2.689M`), `eval-bench` by `+38.51%` (`8.00M -> 11.08M eval/s`), and non-PGO 200-pos to `2.034M` NPS (`491.7 ns/node`) while dropping `games200` `eval` self from `20.9% -> 18.8%`.
- Competing hypotheses:
  - H0 (PGO saturation / L3 pressure): LLVM PGO could already inline or optimize away part of the scalar gain, or the `+128 KiB` `MaterialTable` per worker could cause L3 pressure under `Hash=64` on the `200`-position game cohort, pulling pooled PGO 200-pos NPS below `+0.5%` or touching zero CI.
- Interacting mechanisms / consumers: `src/eval/{sf11,sf11_params,sf11_material,sf11_pawns,sf11_terms,sf11_fit,endgame}.zig`, `src/chess/{position,queries,state}.zig` (`PositionState.pinned` shared two ways with `movegen.isLegal`).
- **PRE-REGISTERED PREDICTION (freeze before exposure):**
  - Expected diagnostic movement: Exact bit-for-bit `bench 13 = 23,533,118` / EBF `2.830` across all `4` PGO builds and identical node counts across all `200` game-cohort positions (`0` differing trees, `0` parity discrepancies on `12,181` rows).
  - Expected pooled PGO `pext` NPS movement:
    - Frozen `200`-position game cohort (`tools/nps_positions_v1.jsonl`, `186k` nodes, `Hash=64`): **`+5.3%` to `+10.5%`** over `2,102,454` NPS (`~2.21M–2.32M` NPS, `475.6 -> ~430–452 ns/node`; `B.2.1` pre-implementation range was `+5.3%`–`+7.5%`, and non-PGO `B.2.2` already reached `2,033,589` NPS).
    - `bench 13`: **`+7.0%` to `+13.0%`** over `3,025,814` NPS (`~3.24M–3.42M` NPS, `330.5 -> ~292–309 ns/node`).
  - Expected Elo sign/range: Zero behavioral change (exact integer eval and search tree identity); positive time-control Elo strictly proportional to realized NPS gain. Per `docs/rules/gating.md` §2, an exact-identity speed optimization closes on exact parity + pooled NPS without an Elo SPRT (any deterministic mismatch reclassifies it as a playing candidate requiring a `[0, 3]` SPRT).
  - Probability positive/useful and confidence basis: **`> 95%`** probability of clearing Step 1 (`>= +0.9%`, 95% CI > 0) on both `bench 13` and the `200`-pos game cohort, grounded in `+14.51%` non-PGO `bench 13`, `+38.51%` `eval-bench`, `2.034M` non-PGO 200-pos NPS (already above pre-`B.2.2` PGO `2.017M`), and `-2.1 pp` `games200` `eval` self drop.
  - Most likely failure mode: L3 cache pressure from `128 KiB` `MaterialTable` + `4 KiB` `square_distance` + `4 KiB` `default_psq_table` shrinking the PGO gain on `Hash=64` game positions below `bench 13`, or unexpected PGO layout variance requiring Step 2 (`--extend`).
- Falsification criteria: Any `bench 13 != 23,533,118`, any `200`-pos node-count mismatch between baseline and candidate, any `12,181`-row parity mismatch, or pooled PGO `pext` 200-pos NPS `< +0.5%` / 95% CI touching zero after Step 2.
- Cheapest prior falsifier: Passed in `B.2.2` (`6ba4b69`) — `zig build lint`, `check_arch.py`, `zig build test` (`Debug`, `ReleaseSafe`, `ReleaseFast` incl. 1T/4T zero-alloc guards), `test-sf11-parity` (`12,181/12,181` 42-field exact parity in `ReleaseSafe` and `ReleaseFast`), exact `bench 13 = 23,533,118` / EBF `2.830`, non-PGO `bench 13` `+14.51%` (`2.689M` NPS), `eval-bench` `+38.51%` (`11.08M eval/s`), non-PGO 200-pos `2.034M` NPS, and `tools/profile.py` `games200` (`eval` self `20.9% -> 18.8%`, `0` eval functions in top 15).
- Registered gate, verbatim commands, and stop rule:
  - Authoritative gate: Exact-parity verification (`bench 13 = 23,533,118`, identical `200`-pos trees, `12,181/12,181` parity) + two-step pooled PGO `pext` NPS (`4+4` clean builds, idle 5950X `<= 15%` CPU) on both `bench 13` (`depth 13`, `repeats 3`) and the frozen `200`-position game cohort (`tools/nps_positions_v1.jsonl`, `186k` nodes, `Hash=64`, `Threads=1`).
  - Stop / accept rule (`docs/rules/measurement.md` §4):
    - Step 1 (2 interleaved cycles): accept immediately if `>= +0.9%` with 95% CI > 0 on both `bench 13` and `200`-pos game cohort; `NO_CHANGE` if `<= +0.1%`.
    - Step 2 (if Step 1 is in `(+0.1%, +0.9%)`, run `--extend` for 6 total cycles): accept if `>= +0.5%` with 95% CI > 0.
    - Reject / return to `RESEARCH` if any fingerprint/tree mismatch occurs or `200`-pos PGO NPS fails to clear `+0.5%` with CI > 0.
  - Verbatim Step 1 commands (single chained PowerShell invocation):
    ```powershell
    python tools/nps_build_pool.py --tier pext --out-dir local/tools/pools/man-e23-cand --expect-fingerprint 23533118 --builds 4; if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }; python tools/nps_read.py --base local/tools/pools/man-e22-cand --cand local/tools/pools/man-e23-cand --out local/tools/results/man-e23-nps-bench --label "MAN-E23 bench13"; if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }; python tools/nps_read.py --base local/tools/pools/man-e22-cand --cand local/tools/pools/man-e23-cand --positions tools/nps_positions_v1.jsonl --out local/tools/results/man-e23-nps-games --label "MAN-E23 200-pos games"
    ```
  - Optional Step 2 extension commands (run ONLY if Step 1 reports `extend`):
    ```powershell
    python tools/nps_read.py --extend local/tools/results/man-e23-nps-bench; if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }; python tools/nps_read.py --extend local/tools/results/man-e23-nps-games
    ```
- Full conditions / provenance:
  - Compiler & tier: `zig 0.17.1`, `-Dtier=pext -Dpgo=true`, `ReleaseFast`, `4` independent PGO builds per arm (`local/tools/pools/man-e22-cand` verified against its SHA-256 `manifest-pext.txt` vs fresh `local/tools/pools/man-e23-cand`).
  - Game cohort: `tools/nps_positions_v1.jsonl` (manifest SHA-256 verified by `nps_read.py`), `200` positions × `186,000` nodes, `Hash=64`, `Threads=1`, idle host (`<= 15%` CPU), `60 s` quiet-host settle.
  - Expected / worst-case wall time & storage: `4` PGO builds `~6–8` min (`~12 MiB`); `bench 13` Step 1 `~5–6` min; `200`-pos Step 1 `~7–9` min (`~18–23` min total expected; `+20` min if Step 2 needed; `< 20 MiB` total). Checkpoint/output dirs: `local/tools/pools/man-e23-cand/`, `local/tools/results/man-e23-nps-{bench,games}/`.
- Result: pending maintainer run on idle 5950X.
- Disposition: open
- **PREDICTION CALIBRATION (append after exposure):** pending.
- Postmortem: pending.
- Conditional lesson: pending.
- Retry trigger or `closed`: open
- Artifacts / commits: `analysis/b2_1_eval_speed_profile.md`; `B.2.2` engine commits `5dae6ee`, `ddc5f7d`, `e2825e9`, `5285d58`, `6ba4b69`; `B.2.2` closure `f2d73f4`.
