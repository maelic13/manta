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
  - Diagnostics: Pending maintainer 5950X run.
  - Games/verdict: Pending maintainer 5950X run.
- Disposition: open
- **PREDICTION CALIBRATION (append after exposure):**
  - Pending maintainer 5950X run.
- Postmortem: Pending.
- Conditional lesson: Pending.
- Retry trigger or `closed`: Pending.
- Artifacts / commits: `c4b525b`, `8da3744`; `local/tools/results/a62-engines/manta-a62-pext-pgo.{exe,json}`.
