# MAN-A02 — A.6.2 4T sibling-free Phase A baseline rating pool and conversion audit

- Date / owner: 2026-12-07 / maintainer
- Baseline SHA / candidate SHA / dirty-diff hash: `8da3744` (`a6-uci-syzygy-baselines`, clean tree, no dirty diff; engine code `c4b525b`) vs 7 external Stage 1 benchmark opponents at sibling-free 4T
- Binary / compiler / build tier / PGO identity: `local/tools/results/a62-engines/manta-a62-pext-pgo.exe` (`SHA-256 5DD707AD11B59433F86890A1EEA685AF791D2B81FF22F5FC2A01FC6D4F3A0F7E`, `id name Manta dev-20261206-8da37442`, `zig 0.17.1`, `zig build -Dtier=pext -Dpgo`, verified `bench 13 = 16,195,477`, EBF `2.807`)
- Research question: What is Manta's exact pre-Phase-B/C sibling-free 4T playing strength, SMP scaling relative to `MAN-A01` (1T), and conversion throw rate against Stockfish 16 HCE, Rarog 2.8.0, Basilisk 1.11.0, and the four classical Stage 1 target engines (`Critter 1.6a`, `Houdini 3`, `Rybka 4.1`, `Fritz 16`) on the 5950X?
- Hypothesis / proposed mechanism: Observational 4T SMP baseline measurement (no engine change vs `A.6.1`). Separate 4T measurement is mandatory (`docs/rules/measurement.md` §1) because 1T strength never implies 4T scaling and Stage 1 requires `>= 50%` at sibling-free 4T against the four classical targets.
- Competing hypotheses: None (baseline characterization).
- Interacting mechanisms / consumers: `MAN-R03` main-authoritative lazy SMP, `MAN-T05` SMP instability time management, shared TT generation/clustering, `A.6.1` runtime.
- **PRE-REGISTERED PREDICTION (freeze before exposure):**
  - Expected diagnostic movement:
    - 4T implied NPS `~3.2×–3.8×` Manta's 1T implied NPS on sibling-free single-CCD physical cores (`[(2,4,6,8), (16,18,20,22), (24,26,28,30)]`), with `0` time-loss faults.
    - Mean depth `+1.8` to `+2.5` plies over 1T (`MAN-A01`).
  - Expected Elo sign/range, if defensible:
    - Because Manta uses basic main-authoritative Lazy SMP (`MAN-R03`, minimal helper depth diversity) while `SF16-HCE`, `Rarog 2.8.0`, `Basilisk 1.11.0`, and `Houdini 3` have mature SMP scaling, Manta's relative gap at 4T should stay flat or widen slightly by `0` to `-35` Elo vs `MAN-A01`:
      - vs `SF16-HCE`: `-450` to `-330` Elo
      - vs `Rarog 2.8.0` / `Basilisk 1.11.0`: `-380` to `-250` Elo
      - vs 4 classical targets (`Critter 1.6a`, `Houdini 3`, `Rybka 4.1`, `Fritz 16`): `-330` to `-160` Elo (pooled 4T score vs 4 classical targets `~12%–26%`).
  - Probability positive/useful and confidence basis: High confidence (~85%) that Manta trails all 7 engines at 4T and needs Phase B–E work (including `E.2` SMP hardening) to pass `>= 50%` vs the 4 classical targets at 4T.
  - Most likely failure mode: Legacy classical engines (`Rybka 4.1` / `Fritz 16` / `Critter 1.6a` / `Houdini 3`) experiencing occasional timeout or thread-shutdown stalls under `3+0.03` 4T, or SMT contention if explicit physical-core placement were omitted (explicit sibling-free physical cores verified in dry-run JSON).
- Falsification criteria: Any engine fault or time-loss rate `> 0.5%`, any SMT sibling sharing in `resolved-config.json`, or misconfigured thread count on any participant (`Threads=4` / `Max CPUs=4`).
- Cheapest prior falsifier: Passed — live UCI option probe of all 7 opponents (`Max CPUs=4` for Rybka 4.1 & Fritz 16; `Threads=4` for others; `Use NNUE=false` for SF16) and passing `--dry-run` audit (`colosseum_gauntlet_man-a02-4t-gauntlet_20261207_083841.dry-run.json`) mechanically confirming `cores_per_game = 4`, explicit placement `[(0, [2,4,6,8]), (1, [16,18,20,22]), (2, [24,26,28,30])]` (single-CCD, strictly sibling-free, CPU 0 + 3 cores free).
- Registered gate, verbatim command, and stop rule:
  - Gate: Observational 4T baseline gauntlet (`200` games/opponent = `1,400` games total, `±15` Elo per opponent / `±6` Elo pooled) + post-run `conversion_audit.py`.
  - Stop rule: Complete all `1,400` games with fault rate `<= 0.5%`; record `Disposition: observation` and propagate exact 4T baseline numbers into `docs/PLAN.md`.
  - Verbatim commands (maintainer-run on idle 5950X):
    ```powershell
    # 1) 4T sibling-free 7-engine rating pool gauntlet (1,400 games, ~70 min on 3 single-CCD 4-core slots)
    python tools/colosseum.py --mode gauntlet --hash 64 --threads 4 --concurrency 3 --seed 20261208 --dir local/tools/results/man-a02-4t-gauntlet `
      --extra-arg=--cores-per-game --extra-arg=4 `
      --extra-arg=--placement --extra-arg=2,4,6,8,10,12,14,16,18,20,22,24,26,28,30 `
      --extra-arg=--format --extra-arg=gauntlet --extra-arg=--seeds --extra-arg=1 --extra-arg=--games-per-pair --extra-arg=200 `
      --extra-arg=--engine --extra-arg=local/tools/results/a62-engines/manta-a62-pext-pgo.exe --extra-arg=--label --extra-arg=Manta-a62 `
      --extra-arg=--engine --extra-arg=D:\chess\engines\stockfish-16-x64-bmi2-classical-pgo.exe --extra-arg=--label --extra-arg=SF16-HCE `
      --extra-arg=--engine --extra-arg=D:\chess\engines\rarog\rarog-2.8.0-windows-x64-pext.exe --extra-arg=--label --extra-arg=Rarog-2.8.0 `
      --extra-arg=--engine --extra-arg=D:\chess\engines\basilisk\basilisk-1.11.0-windows-x64-pext.exe --extra-arg=--label --extra-arg=Basilisk-1.11.0 `
      --extra-arg=--engine --extra-arg=D:\chess\engines\Critter_1.6a_64bit.exe --extra-arg=--label --extra-arg=Critter-1.6a `
      --extra-arg=--engine --extra-arg=D:\chess\engines\houdini\Houdini_3_Pro_x64.exe --extra-arg=--label --extra-arg=Houdini-3 `
      --extra-arg=--engine --extra-arg="D:\chess\engines\rybka\Deep Rybka 4.1 SSE42 x64.exe" --extra-arg=--label --extra-arg=Rybka-4.1 `
      --extra-arg=--engine --extra-arg="D:\chess\engines\rybka\Fritz 16.exe" --extra-arg=--label --extra-arg=Fritz-16 `
      --extra-arg=--option --extra-arg=Hash=64 `
      --extra-arg=--engine-option --extra-arg=1:Threads=4 --extra-arg=--engine-option --extra-arg="1:Move Overhead=10" `
      --extra-arg=--engine-option --extra-arg=2:Threads=4 --extra-arg=--engine-option --extra-arg="2:Move Overhead=10" --extra-arg=--engine-option --extra-arg="2:Use NNUE=false" `
      --extra-arg=--engine-option --extra-arg=3:Threads=4 --extra-arg=--engine-option --extra-arg="3:Move Overhead=10" `
      --extra-arg=--engine-option --extra-arg=4:Threads=4 --extra-arg=--engine-option --extra-arg="4:Move Overhead=10" `
      --extra-arg=--engine-option --extra-arg=5:Threads=4 `
      --extra-arg=--engine-option --extra-arg=6:Threads=4 `
      --extra-arg=--engine-option --extra-arg="7:Max CPUs=4" `
      --extra-arg=--engine-option --extra-arg="8:Max CPUs=4"

    # 2) Post-run 4T conversion audit
    python tools/diag/conversion_audit.py --pgn local/tools/results/man-a02-4t-gauntlet/games.pgn --engine "Manta dev-20261206-8da37442" --json local/tools/results/man-a02-4t-gauntlet/conversion.json
    ```
- Full conditions / provenance:
  - Harness: `colosseum-cli 0.5.0` (SHA-256 `81EA6CBA88F36B62E3F324B61C321A803D67DAA6CC5687B456E13A536F91A08B`), profile `tools/colosseum/gauntlet.toml`.
  - Opening book: `tools/books/UHO_Lichess_4852_v1.epd` (SHA-256 `7A7F6470615A69C6CF23D565417701D38732876F480AF90D67B42ABADE35644A`), random order, no wrap, seed `20261208`.
  - TC / resources: `3+0.03`, `20 ms` margin, `Hash=64`, `Threads=4` (`Max CPUs=4` for Rybka 4.1 / Fritz 16), concurrency `3`, explicit sibling-free physical cores `[(2,4,6,8), (16,18,20,22), (24,26,28,30)]`, `engine-processes = "per-slot"`, zero adjudication (`ADR-0071` / `natural-v1`), `<= 0.5%` fault ceiling.
  - Expected / worst-case wall time: ~65–80 min (`1,400` games at ~1,100–1,300 g/h on 3 slots); storage `< 15 MiB`; resume directory `local/tools/results/man-a02-4t-gauntlet`.
- Result:
  - Diagnostics:
    - In-game 4T telemetry (`3+0.03`, 3 single-CCD sibling-free slots `[(2,4,6,8), (16,18,20,22), (24,26,28,30)]`, `81,638` Manta moves, 100% annotated): Manta **`6.40M` implied NPS (`4.03×` 1T implied NPS!)**, `12.49` non-mate mean depth (`+1.35` plies over 1T `11.14`, `469,202` nodes/move, `73.3 ms/move`) vs `SF16-HCE` `11.81M` NPS / `18.07` depth (`+5.58` plies), `Basilisk-1.11.0` `9.79M` NPS / `18.99` depth (`+6.50` plies), `Rarog-2.8.0` `8.48M` NPS / `14.14` depth (`+1.65` plies), `Houdini-3` `14.52M` NPS / `13.39` depth, `Critter-1.6a` `11.94M` NPS / `12.89` depth, `Fritz-16` `6.13M` NPS / `15.18` depth, `Rybka-4.1` `0.69M` NPS / `9.80` depth.
    - 4T conversion audit (`conversion_audit.py --engine Manta-a62`, `1,400` games): **`7` thrown away** (`4` endgame draws + `3` losses after holding `>= +3` pawns for `>= 12` plies) alongside `23` checkmate wins (`7/30 = 23.3%` throw rate on winning positions); `5` draws saved and `4` wins recovered from deficit.
  - Games/verdict: **`completed` — `1,400` games, `0` faults, `0` time losses across all 8 engines** (`1,323` checkmates, `47` threefold, `18` insufficient material, `12` fifty-move). Overall Manta score **`61.5/1,400` (`4.39%`, `23-77-1300`)**, pooled vs 4 classical targets (`Critter 1.6a`, `Houdini 3`, `Rybka 4.1`, `Fritz 16`): `45.5/800` (`5.69%`, `23-45-732`):
    - vs `Rarog-2.8.0`: `0-3-197` (`0.8%`, `-848.7` Elo `[unbounded, -716.4]`)
    - vs `SF16-HCE`: `0-4-196` (`1.0%`, `-798.3` Elo `[-1359.9, -679.6]`)
    - vs `Houdini-3`: `3-11-186` (`4.2%`, `-541.1` Elo `[-671.5, -464.7]`)
    - vs `Critter-1.6a`: `4-14-182` (`5.5%`, `-494.0` Elo `[-601.4, -425.3]`)
    - vs `Basilisk-1.11.0`: `0-25-175` (`6.2%`, `-470.4` Elo `[-546.4, -415.7]`)
    - vs `Rybka-4.1`: `7-12-181` (`6.5%`, `-463.2` Elo `[-575.7, -391.8]`)
    - vs `Fritz-16`: `9-8-183` (`6.5%`, `-463.2` Elo `[-575.7, -391.8]`)
- Disposition: observation
- **PREDICTION CALIBRATION (append after exposure):**
  - Original prediction (do not rewrite): Expected 4T implied NPS `3.2×–3.8×` 1T, `+1.8..+2.5` plies depth, and a `0` to `-35` Elo widening vs 1T (`-450..-330` SF16-HCE, `-380..-250` Rarog/Basilisk, `-330..-160` classical targets, `12%–26%` pooled vs 4 classical targets).
  - Observed result; sign and magnitude reasonable?: **Absolute Elo levels were again much lower than predicted** (`-463` to `-849` Elo, `5.69%` pooled vs 4 classical targets), **but the 4T-vs-1T relative direction surprised strongly to the upside:** Manta's implied NPS scaled `4.03×` (`1.59M -> 6.40M`, exceeding the `3.2×–3.8×` prediction) and Manta **narrowed** its Elo deficit dramatically at 4T vs every single opponent (`+135` to `+690` Elo closer than 1T, overall `4.39%` vs `1.03%`!). Mean depth gain was `+1.35` plies (below `+1.8..+2.5` due to Manta's high EBF).
  - Proposed causal mechanism supported?: Partially — sibling-free single-CCD physical-core pinning gave Manta `4.03×` hardware scaling (out-scaling `Rybka 4.1` `2.88×`, `Critter 1.6a` `3.34×`, and `Houdini 3` `3.39×`), and reaching `469k` nodes/move (`depth 12.5`) partially lifted Manta out of its severe shallow-horizon tactical floor at `122k` nodes/move.
  - Missed interaction or instrument failure?: Zero faults and zero time losses across all 1,400 games (including `0` faults for `Rybka-4.1` at 3-slot concurrency).
  - Confidence over/under-calibrated?: Over-optimistic on absolute Elo; under-estimated Manta's sibling-free 4T hardware scaling (`4.03×`).
- Postmortem: Clean, fault-free 4T baseline established (`0` faults across `1,400` games). Manta's `23.3%` winning-position throw rate (`7/30`: `4` endgame draws + `3` losses from `>= +3` pawns held `>= 12` plies) confirms that endgame conversion (`D.3`) alongside HCE (`Phase B`/`D`) and search EBF (`Phase C`) are all high-leverage Stage 1 targets.
- Conditional lesson: Single-CCD explicit sibling-free pinning (`[(2,4,6,8), (16,18,20,22), (24,26,28,30)]`) eliminates both SMT contention and legacy-engine startup timeouts (`0` Rybka faults at 3 slots vs `29` at 14 slots).
- Retry trigger or `closed`: closed
- Artifacts / commits: `c4b525b`, `8da3744`, `385f8bf`; `local/tools/results/man-a02-4t-gauntlet/{results.txt,run-record.json,games.pgn,conversion.json}`.
