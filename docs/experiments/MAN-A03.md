# MAN-A03 — A.6.2 Fixed-node (50k) search/eval deficit decomposition vs SF16 HCE, Rarog 2.8.0, and Basilisk 1.11.0

- Date / owner: 2026-12-07 / maintainer
- Baseline SHA / candidate SHA / dirty-diff hash: `8da3744` (`a6-uci-syzygy-baselines`, clean tree, no dirty diff; engine code `c4b525b`) vs `SF16-HCE`, `Rarog-2.8.0`, and `Basilisk-1.11.0`
- Binary / compiler / build tier / PGO identity: `local/tools/results/a62-engines/manta-a62-pext-pgo.exe` (`SHA-256 5DD707AD11B59433F86890A1EEA685AF791D2B81FF22F5FC2A01FC6D4F3A0F7E`, `zig 0.17.1`, `zig build -Dtier=pext -Dpgo`, verified `bench 13 = 16,195,477`, EBF `2.807`)
- Research question: How much of Manta's pre-Phase-B/C equal-time gap (`MAN-A01`) against `SF16-HCE`, `Rarog 2.8.0`, and `Basilisk 1.11.0` comes from raw NPS speed versus per-node search-tree + evaluation quality (`50,000` nodes/move)?
- Hypothesis / proposed mechanism: Fixed-node (`50,000` nodes/move) diagnostic matches remove NPS speed differences (`1.96M` vs `2.37–2.52M` on `bench 13`) and isolate per-node playing quality (tree efficiency + HCE accuracy). Comparing `MAN-A01` (equal time) vs `MAN-A03` (equal nodes) plus mean depth at `50,000` nodes cleanly quantifies the speed deficit vs tree/eval deficit ahead of `Phase B` (HCE rebuild) and `Phase C` (search rebuild). Fixed-node games are diagnostic only and never promote a candidate (`docs/rules/gating.md` §2).
- Competing hypotheses: None (diagnostic decomposition).
- Interacting mechanisms / consumers: `MAN-E19` HCE, `MAN-S36` selective search (`bench 13` EBF `2.807`), `A.6.1` fixed-node stopping.
- **PRE-REGISTERED PREDICTION (freeze before exposure):**
  - Expected diagnostic movement:
    - At `50,000` nodes/move, Manta will reach `~1.5–3.0` fewer plies than `SF16-HCE` (`bench 13 = 2.59M` nodes), `Rarog 2.8.0` (`3.69M`, EBF `2.324`), and `Basilisk 1.11.0` (`4.78M`, EBF `2.593`).
    - Removing the `~21%–29%` NPS disadvantage should narrow Manta's Elo deficit by `~20–40` Elo relative to `MAN-A01` (equal time), confirming that the vast majority (`> 85%`) of the gap is per-node search tree + HCE quality rather than NPS speed.
  - Expected Elo sign/range, if defensible:
    - vs `SF16-HCE` (`50k` nodes): `-390` to `-280` Elo
    - vs `Rarog 2.8.0` (`50k` nodes): `-330` to `-210` Elo
    - vs `Basilisk 1.11.0` (`50k` nodes): `-310` to `-190` Elo
  - Probability positive/useful and confidence basis: High confidence (~90%) that removing NPS accounts for `< 50` Elo and per-node search+eval accounts for `> 200` Elo against all three peers.
  - Most likely failure mode: Node-counting convention differences across engines (e.g. counting qsearch nodes or stopping at iteration boundaries vs hard node stops — verified via live `go nodes 50000` probe: SF16 stopped at `50,054`, Rarog at `29,981` [iteration-end check], Basilisk at `44,329`; actual mean nodes/move from PGN/telemetry must be reported alongside Elo!).
- Falsification criteria: Fault rate `> 0.5%`, PGN recount mismatch, or SF16 running with `Use NNUE=true`.
- Cheapest prior falsifier: Passed — live `go nodes 50000` probe on all 3 opponents and passing `--dry-run` policy audits for all 3 matches (`colosseum_match_man-a03-nodes-{sf16,rarog,basilisk}_20261207_0837*.dry-run.json`).
- Registered gate, verbatim command, and stop rule:
  - Gate: Three fixed-node diagnostic matches (`400` games each = `1,200` games total, `±11` Elo each, `50,000` nodes/move, zero adjudication).
  - Stop rule: Complete all `1,200` games with fault rate `<= 0.5%` and exact PGN recount; record `Disposition: observation` and report equal-time vs equal-node deficit breakdown in `docs/PLAN.md`.
  - Verbatim commands (maintainer-run on idle 5950X):
    ```powershell
    # 1) Fixed-node 50k vs Stockfish 16 HCE (400 games, ~3 min)
    python tools/colosseum.py --mode match --engine-a local/tools/results/a62-engines/manta-a62-pext-pgo.exe --engine-b D:\chess\engines\stockfish-16-x64-bmi2-classical-pgo.exe --foreign-b --name-a Manta-a62 --name-b SF16-HCE --option-a "Move Overhead=10" --option-b "Move Overhead=10" --option-b "Use NNUE=false" --nodes 50000 --games 400 --hash 64 --threads 1 --concurrency 14 --seed 20261209 --expect-bench 16195477 --dir local/tools/results/man-a03-nodes-sf16

    # 2) Fixed-node 50k vs Rarog 2.8.0 (400 games, ~3 min)
    python tools/colosseum.py --mode match --engine-a local/tools/results/a62-engines/manta-a62-pext-pgo.exe --engine-b D:\chess\engines\rarog\rarog-2.8.0-windows-x64-pext.exe --foreign-b --name-a Manta-a62 --name-b Rarog-2.8.0 --option-a "Move Overhead=10" --option-b "Move Overhead=10" --nodes 50000 --games 400 --hash 64 --threads 1 --concurrency 14 --seed 20261210 --expect-bench 16195477 --dir local/tools/results/man-a03-nodes-rarog

    # 3) Fixed-node 50k vs Basilisk 1.11.0 (400 games, ~3 min)
    python tools/colosseum.py --mode match --engine-a local/tools/results/a62-engines/manta-a62-pext-pgo.exe --engine-b D:\chess\engines\basilisk\basilisk-1.11.0-windows-x64-pext.exe --foreign-b --name-a Manta-a62 --name-b Basilisk-1.11.0 --option-a "Move Overhead=10" --option-b "Move Overhead=10" --nodes 50000 --games 400 --hash 64 --threads 1 --concurrency 14 --seed 20261211 --expect-bench 16195477 --dir local/tools/results/man-a03-nodes-basilisk
    ```
- Full conditions / provenance:
  - Harness: `colosseum-cli 0.5.0` (SHA-256 `81EA6CBA88F36B62E3F324B61C321A803D67DAA6CC5687B456E13A536F91A08B`), profile `tools/colosseum/match-fixed-nodes.toml`.
  - Opening book: `tools/books/UHO_Lichess_4852_v1.epd` (SHA-256 `7A7F6470615A69C6CF23D565417701D38732876F480AF90D67B42ABADE35644A`), random order, no wrap, seeds `20261209`/`20261210`/`20261211`.
  - Limit / resources: `50,000` nodes/move, `20 ms` margin, `Hash=64`, `Threads=1`, concurrency `14`, physical core placement (`placement = "auto"`, `headroom-cores = 1`), `engine-processes = "per-slot"`, zero adjudication (`ADR-0071` / `natural-v1`), `<= 0.5%` fault ceiling, PGN pentanomial recount.
  - Expected / worst-case wall time: ~8–12 min total across all three matches (`1,200` games at 14 slots); storage `< 15 MiB`; resume directories `local/tools/results/man-a03-nodes-{sf16,rarog,basilisk}`.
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
