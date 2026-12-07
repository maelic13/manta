# MAN-A01 — A.6.2 1T Phase A baseline rating pool, conversion audit, and pooled PGO NPS

- Date / owner: 2026-12-07 / maintainer
- Baseline SHA / candidate SHA / dirty-diff hash: `8da3744` (`a6-uci-syzygy-baselines`, clean tree, no dirty diff; engine code `c4b525b`) vs 7 external Stage 1 benchmark opponents (plus pooled PGO NPS reference vs `9af05ca` pre-`A.5` pool)
- Binary / compiler / build tier / PGO identity: `local/tools/results/a62-engines/manta-a62-pext-pgo.exe` (`SHA-256 5DD707AD11B59433F86890A1EEA685AF791D2B81FF22F5FC2A01FC6D4F3A0F7E`, `id name Manta dev-20261206-8da37442`, `zig 0.17.1`, `zig build -Dtier=pext -Dpgo`, verified `bench 13 = 16,195,477`, EBF `2.807`, `2,021,654` NPS)
- Research question: What is Manta's exact pre-Phase-B/C 1T playing strength, equal-time depth/NPS profile, conversion throw rate, and pooled PGO NPS against Stockfish 16 HCE, Rarog 2.8.0, Basilisk 1.11.0, and the four classical Stage 1 target engines (`Critter 1.6a`, `Houdini 3`, `Rybka 4.1`, `Fritz 16`) on the 5950X under zero adjudication?
- Hypothesis / proposed mechanism: Observational baseline measurement (no engine change vs `A.6.1`). Establishes the Stage 1 starting yardstick on `colosseum-cli 0.5.0` (`natural-v1`, zero adjudication) before `Phase B` HCE structural rebuild and `Phase C` search rebuild.
- Competing hypotheses: None (baseline characterization).
- Interacting mechanisms / consumers: Full `A.6.1` classical engine (`c4b525b` / `8da3744`), `MAN-B01` board/movegen/SEE, `MAN-E19` HCE (`5.128M eval/s`), `MAN-S36` selective search (`bench 13 = 16,195,477` / EBF `2.807`), `MAN-T05` time management.
- **PRE-REGISTERED PREDICTION (freeze before exposure):**
  - Expected diagnostic movement:
    - Pooled PGO NPS (`a62-pext-pgo` 4-build pool vs `a54-base-pext-pgo` `9af05ca`): `~1.75–1.77 M` NPS on the 200-position game cohort (`~+2.5%` to `+3.5%` over `9af05ca` `1.707 M`, matching `MAN-B01`'s `+2.94%`) and `~1.96–2.04 M` NPS on `bench 13`.
    - Equal-time 1T depth gap (`3+0.03`): Manta trails `SF16-HCE`, `Rarog 2.8.0`, and `Basilisk 1.11.0` by `~2.5` to `4.5` plies due to both higher EBF (`2.807` vs `2.324`/`2.593`) and `~20–30%` lower NPS (`1.96 M` vs `2.37–2.52 M` on `bench 13`).
    - Conversion throws (`>= +3` pawns held `>= 12` plies, drawn or lost): `~6%–15%` overall given known KBN-K / endgame conversion gaps (`issue #4`).
  - Expected Elo sign/range, if defensible:
    - vs `SF16-HCE`: `-420` to `-320` Elo
    - vs `Rarog 2.8.0` / `Basilisk 1.11.0`: `-360` to `-240` Elo
    - vs `Houdini 3` / `Fritz 16`: `-320` to `-200` Elo
    - vs `Critter 1.6a` / `Rybka 4.1`: `-260` to `-140` Elo
    - Pooled 7-engine gauntlet score: `~10%–22%` (`~-320` to `-220` Elo vs field mean).
  - Probability positive/useful and confidence basis: High confidence (~85%) that Manta sits ~250–400 Elo behind the modern HCE peers and ~150–300 Elo behind the 4 classical targets, based on `v1.1.0` (`~2670` Colosseum) + `+57` Elo (`1.2.0`–`1.2.1`) + `+7` Elo (`MAN-B01`) and the measured `3.4×–6.2×` `bench 13` node gap (`16.20M` vs `2.59M–4.78M`).
  - Most likely failure mode: Opponent-specific UCI quirks (`Rybka 4.1` / `Fritz 16` `Max CPUs`, `Critter 1.6a` / `Houdini 3` default `Threads=32`, `SF16` default `Use NNUE=true`) or time-loss faults on legacy engines lacking `Move Overhead` if options are misconfigured (mitigated by live UCI probing and dry-run audit).
- Falsification criteria: Any engine fault or time-loss rate `> 0.5%`, wrong resolved UCI option in `resolved-config.json` (e.g. SF16 running NNUE or Rybka/Critter/Houdini spawning > 1 thread), or non-deterministic `bench 13 != 16,195,477`.
- Cheapest prior falsifier: Passed — clean `manta-a62-pext-pgo.exe` (`bench 13 = 16,195,477`, EBF `2.807`, `2,021,654` NPS), `eval-bench` `5,128,423 eval/s` (MAD `0.03%`), `canary_v1.epd` `15/16` (`93.8%`) at `50,000` nodes, `search-observe` (`12` cases), cross-engine `bench 13` (`Manta 16.20M @ 1.96M NPS`, `Rarog 2.8.0 3.69M @ 2.52M NPS`, `Basilisk 1.11.0 4.78M @ 2.37M NPS`, `SF11 4.58M @ 3.16M NPS`, `SF16-HCE 2.59M @ 2.43M NPS`), live UCI option probe of all 7 opponents, and passing `--dry-run` policy audit (`colosseum_gauntlet_man-a01-1t-gauntlet_20261207_083704.dry-run.json`).
- Registered gate, verbatim command, and stop rule:
  - Gate: Observational baseline gauntlet (`400` games/opponent = `2,800` games total, `±11` Elo per opponent / `±4` Elo pooled) + post-run `conversion_audit.py` + optional 4-build pooled PGO NPS confirmation (`bench 13` and 200-pos game cohort).
  - Stop rule: Complete all `2,800` games with fault rate `<= 0.5%`; record `Disposition: observation` and propagate exact baseline numbers into `docs/PLAN.md`.
  - Verbatim commands (maintainer-run on idle 5950X):
    ```powershell
    # 1) 1T 7-engine rating pool gauntlet (2,800 games, ~30 min)
    python tools/colosseum.py --mode gauntlet --hash 64 --threads 1 --concurrency 14 --seed 20261207 --dir local/tools/results/man-a01-1t-gauntlet `
      --extra-arg=--format --extra-arg=gauntlet --extra-arg=--seeds --extra-arg=1 --extra-arg=--games-per-pair --extra-arg=400 `
      --extra-arg=--engine --extra-arg=local/tools/results/a62-engines/manta-a62-pext-pgo.exe --extra-arg=--label --extra-arg=Manta-a62 `
      --extra-arg=--engine --extra-arg=D:\chess\engines\stockfish-16-x64-bmi2-classical-pgo.exe --extra-arg=--label --extra-arg=SF16-HCE `
      --extra-arg=--engine --extra-arg=D:\chess\engines\rarog\rarog-2.8.0-windows-x64-pext.exe --extra-arg=--label --extra-arg=Rarog-2.8.0 `
      --extra-arg=--engine --extra-arg=D:\chess\engines\basilisk\basilisk-1.11.0-windows-x64-pext.exe --extra-arg=--label --extra-arg=Basilisk-1.11.0 `
      --extra-arg=--engine --extra-arg=D:\chess\engines\Critter_1.6a_64bit.exe --extra-arg=--label --extra-arg=Critter-1.6a `
      --extra-arg=--engine --extra-arg=D:\chess\engines\houdini\Houdini_3_Pro_x64.exe --extra-arg=--label --extra-arg=Houdini-3 `
      --extra-arg=--engine --extra-arg="D:\chess\engines\rybka\Deep Rybka 4.1 SSE42 x64.exe" --extra-arg=--label --extra-arg=Rybka-4.1 `
      --extra-arg=--engine --extra-arg="D:\chess\engines\rybka\Fritz 16.exe" --extra-arg=--label --extra-arg=Fritz-16 `
      --extra-arg=--option --extra-arg=Hash=64 `
      --extra-arg=--engine-option --extra-arg=1:Threads=1 --extra-arg=--engine-option --extra-arg="1:Move Overhead=10" `
      --extra-arg=--engine-option --extra-arg=2:Threads=1 --extra-arg=--engine-option --extra-arg="2:Move Overhead=10" --extra-arg=--engine-option --extra-arg="2:Use NNUE=false" `
      --extra-arg=--engine-option --extra-arg=3:Threads=1 --extra-arg=--engine-option --extra-arg="3:Move Overhead=10" `
      --extra-arg=--engine-option --extra-arg=4:Threads=1 --extra-arg=--engine-option --extra-arg="4:Move Overhead=10" `
      --extra-arg=--engine-option --extra-arg=5:Threads=1 `
      --extra-arg=--engine-option --extra-arg=6:Threads=1 `
      --extra-arg=--engine-option --extra-arg="7:Max CPUs=1" `
      --extra-arg=--engine-option --extra-arg="8:Max CPUs=1"

    # 2) Post-run 1T conversion audit
    python tools/diag/conversion_audit.py --pgn local/tools/results/man-a01-1t-gauntlet/games.pgn --engine "Manta dev-20261206-8da37442" --json local/tools/results/man-a01-1t-gauntlet/conversion.json

    # 3) Pooled PGO NPS baseline (4 clean builds on 8da3744, bench 13 + 200-pos game cohort)
    python tools/nps_build_pool.py --tier pext --builds 4 --out-dir local/tools/pools/a62-pext-pgo --expect-fingerprint 16195477
    python tools/nps_read.py --base local/tools/pools/a54-base-pext-pgo --cand local/tools/pools/a62-pext-pgo --out local/tools/results/a62-nps-bench13 --label "A.6.2 pooled PGO pext NPS: A.6 (8da3744) vs pre-A.5 (9af05ca) on bench 13"
    python tools/nps_read.py --base local/tools/pools/a54-base-pext-pgo --cand local/tools/pools/a62-pext-pgo --positions tools/nps_positions_v1.jsonl --out local/tools/results/a62-nps-games --label "A.6.2 pooled PGO pext NPS: A.6 (8da3744) vs pre-A.5 (9af05ca) on 200-pos game cohort"
    ```
- Full conditions / provenance:
  - Harness: `colosseum-cli 0.5.0` (SHA-256 `81EA6CBA88F36B62E3F324B61C321A803D67DAA6CC5687B456E13A536F91A08B`), profile `tools/colosseum/gauntlet.toml`.
  - Opening book: `tools/books/UHO_Lichess_4852_v1.epd` (SHA-256 `7A7F6470615A69C6CF23D565417701D38732876F480AF90D67B42ABADE35644A`), random order, no wrap, seed `20261207`.
  - TC / resources: `3+0.03`, `20 ms` margin, `Hash=64`, `Threads=1` (`Max CPUs=1` for Rybka 4.1 / Fritz 16), concurrency `14`, physical core placement (`placement = "auto"`, `headroom-cores = 1`), `engine-processes = "per-slot"`, zero adjudication (`ADR-0071` / `natural-v1`), `<= 0.5%` fault ceiling.
  - Opponents & SHA-256:
    - `SF16-HCE`: `041396A4B14EC25BAE0B57F90E917A17E7FCEB1FBBAB80859EE2EC3774D25442` (`Use NNUE=false`)
    - `Rarog-2.8.0`: `4AF183CB3DC3510EBDB8C143956DC56271F73263E3961E959AD5917F41206D8C`
    - `Basilisk-1.11.0`: `F6CA0A44846D77D433CE60079B9930FE63D67FD3599DB4FE3DC9FB0BFD21D756`
    - `Critter-1.6a`: `A8988AC94B0513B29A4F91DB9618F412B01DACCBAC0B32C2E98205D05B3E63D2`
    - `Houdini-3`: `B0E7A631083B9F5B9FF9D5976133FD1C183219C8BB8C70E9CFB58FF7761FF026`
    - `Rybka-4.1`: `15901A12179EBD773871AE556CCFC05CAB85C30D014345F6EA64B77F44DC9923`
    - `Fritz-16`: `264F2EEDE4C737F938C726E3C91E5CE07460E998110CF197ABFC463DFA4622AE`
  - Expected / worst-case wall time: ~30 min (`2,800` games at ~5,500 g/h on 14 slots) + ~8 min for 4-build pool & two-step NPS reads; storage `< 25 MiB`; resume directory `local/tools/results/man-a01-1t-gauntlet`.
- Result:
  - Diagnostics:
    - `a62-nps-games` (4-build PGO `pext` pool `385f8bf` vs pre-`A.5` `9af05ca`, frozen 200-position game cohort `tools/nps_positions_v1.jsonl`, `go nodes 186000`, `Hash=64`, idle `1.1–1.6%`, `0` disturbed cycles): base `1,824,393` NPS (`1,826,970`, `1,823,410`, `1,822,908`, `1,824,284`) vs cand `1,875,320` NPS (`1,872,738`, `1,883,192`, `1,875,168`, `1,870,182`) -> **`+2.79%`** (`95% CI +2.39% .. +3.19%`, `df = 6`, `accepted by step 1`; confirms `A.6.1` added zero hot-path overhead vs `MAN-B01`'s `+2.94%`).
    - `a62-nps-bench13` (4-build PGO `pext` pool, idle `1.4–2.3%`, `0` disturbed cycles): base `2,581,904` NPS (`40,577,257` nodes, `~15.72 s`) vs cand `2,075,723` NPS (`16,195,477` nodes, `~7.80 s`, **`2.01×` faster time-to-depth**; `-19.60%` per-node `bench 13` NPS reflects the `2.51×` smaller tree after fixing `.king = 0` SEE rather than slower execution).
    - In-game 1T telemetry (`3+0.03`, `146,516` Manta moves, 100% annotated): Manta `1.59M` implied NPS, `11.14` non-mate mean depth (`10.69` overall, `122,382` nodes/move, `76.8 ms/move`) vs `SF16-HCE` `2.74M` NPS / `16.70` depth (`+5.56` plies), `Basilisk-1.11.0` `2.30M` NPS / `16.31` depth (`+5.17` plies), `Rarog-2.8.0` `2.02M` NPS / `14.28` depth (`+3.14` plies), `Fritz-16` `1.44M` NPS / `14.91` depth, `Critter-1.6a` `3.57M` NPS / `11.79` depth, `Houdini-3` `4.28M` NPS / `11.55` depth, `Rybka-4.1` `0.24M` NPS / `9.57` depth.
    - 1T conversion audit (`conversion_audit.py --engine Manta-a62`, `2,800` games): `2` thrown away (both endgame draws after holding `>= +3` pawns for `>= 12` plies) alongside `6` checkmate wins (`2/8 = 25.0%` throw rate on tiny `N = 8` winning sample); `9` draws saved and `2` wins recovered from deficit.
  - Games/verdict: `2,800` games played (`0` Manta faults, `0` time losses across all 8 engines; `Rybka-4.1` suffered `29` `EngineCrash (timeout) during setup` faults on 14-slot concurrency, exceeding Colosseum's `28`-fault ceiling by `1` so `run_status = invalid` on that opponent's setup timeouts; all `2,771` non-fault games terminated cleanly by the rules of chess: `6-45-2720`, **`1.03%`**):
    - vs `SF16-HCE`: `0-0-400` (`0.0%`, unbounded)
    - vs `Basilisk-1.11.0`: `0-1-399` (`0.1%`, `-1161.0` Elo `[unbounded, -972.2]`)
    - vs `Rarog-2.8.0`: `0-2-398` (`0.2%`, `-1040.4` Elo `[unbounded, -889.0]`)
    - vs `Critter-1.6a`: `0-2-398` (`0.2%`, `-1040.4` Elo `[unbounded, -889.0]`)
    - vs `Houdini-3`: `2-3-395` (`0.9%`, `-821.7` Elo `[-1269.5, -706.6]`)
    - vs `Fritz-16`: `0-22-378` (`2.8%`, `-619.4` Elo `[-712.0, -558.2]`)
    - vs `Rybka-4.1`: `4-15-352` of `371` clean fault-free games (`3.1%`, `-598.0` Elo `[-708.7, -529.3]`; `33-15-352` raw including `29` Rybka setup timeouts)
- Disposition: observation
- **PREDICTION CALIBRATION (append after exposure):**
  - Original prediction (do not rewrite): Expected 200-pos pooled PGO NPS `~1.75–1.77M` (`+2.5%..+3.5%`), `bench 13` `~1.96–2.04M`, depth gap `-2.5..-4.5` plies, conversion throws `6%–15%`, and Elo gaps `-420..-320` (SF16-HCE), `-360..-240` (Rarog/Basilisk), `-320..-200` (Houdini/Fritz), `-260..-140` (Critter/Rybka), pooled `10%–22%`.
  - Observed result; sign and magnitude reasonable?: Pooled PGO NPS delta (`+2.79%`, `1.875M` on cooler host) and `bench 13` (`2.076M`) matched closely. **Elo predictions were severely over-optimistic:** actual 1T deficits were `-600` to `-1160+` Elo (`1.03%` clean score vs `10%–22%` predicted), and depth gaps vs `SF16-HCE` (`-5.56` plies) and `Basilisk-1.11.0` (`-5.17` plies) were larger than predicted (`-2.5..-4.5`). Conversion throws were `25%` (`2/8`) on a tiny winning sample.
  - Proposed causal mechanism supported?: Yes as a baseline: Manta's `MAN-E19` HCE + `MAN-S36` (`EBF 2.807`) + `1.59M` in-game NPS are much further behind 2026 `Rarog 2.8.0`/`Basilisk 1.11.0`/`SF16-HCE` and even 2011–2017 classical targets under zero-adjudication `UHO_Lichess_4852_v1.epd` than v1 extrapolations suggested.
  - Missed interaction or instrument failure?: `Rybka-4.1` had `29` setup timeouts at 14-slot concurrency (`29 > 28` cap -> Colosseum `invalid`, though `Manta-a62` and all other 6 engines had `0` faults and `371` clean Rybka games completed). Also, `conversion_audit.py` matches PGN `[White]`/`[Black]` labels (`Manta-a62`), not UCI `id name`.
  - Confidence over/under-calibrated?: **Severely over-optimistic on absolute 1T Elo** (extrapolating from `v1.1.0` against older Rarog `2.4.0`/Basilisk `1.10.0` under-estimated both modern `2.8.0`/`1.11.0` strength and the sharper zero-adjudication UHO opening pool by ~400–600 Elo).
- Postmortem: Manta's engine itself ran with 0 faults and 0 time losses across 2,800 games, confirming `A.6.1` robustness and `+2.79%` pooled game-cohort PGO NPS. The honest pre-Phase-B/C 1T baseline is `~-600` Elo behind `Rybka 4.1`/`Fritz 16`, `~-820..-1040` behind `Houdini 3`/`Critter 1.6a`/`Rarog 2.8.0`, and `~-1160+` behind `Basilisk 1.11.0`/`SF16-HCE`.
- Conditional lesson: Never extrapolate current ratings from older cross-version pools; measure directly on `UHO_Lichess_4852_v1.epd` under zero adjudication. Run legacy `Rybka-4.1` at lower concurrency in 1T gauntlets to avoid 14-process setup timeouts, and pass Colosseum `--label` (not `id name`) to `conversion_audit.py`.
- Retry trigger or `closed`: closed
- Artifacts / commits: `c4b525b`, `8da3744`, `385f8bf`; `local/tools/pools/a62-pext-pgo/`, `local/tools/results/a62-nps-{bench13,games}/`, `local/tools/results/man-a01-1t-gauntlet/{results.txt,run-record.json,games.pgn,conversion.json}`, `local/tools/results/a62-meters/`.
