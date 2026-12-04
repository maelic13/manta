# Manta Colosseum CLI Profiles

Committed zero-adjudication (`natural-v1`, ADR-0071) run profiles for the pinned
`colosseum-cli` binary declared in `colosseum.pin.json` (`0.5.0`, upgradeable to
`0.6.0` on demand by updating `colosseum.pin.json`).

Use `python tools/colosseum.py` rather than invoking `colosseum-cli` directly so
every preflight guard (idle host, pinned runner SHA-256, sidecar provenance,
compiler/flavor equality, UCI option advertisement, resolved dry-run policy
audit, and post-run recount/fault check) runs automatically.

## Profiles

- `common.toml`: shared book (`UHO_Lichess_4852_v1.epd`, random order, no wrap),
  auto placement with 1 physical core headroom (excluding CPU 0), `per-slot`
  engine processes, and zero adjudication.
- `sprt-default.toml`: `[0, 3]` nElo default cluster gate (`3+0.03`, `Hash=64`, `Threads=1`, 14 slots).
- `sprt-wide.toml`: `[0, 10]` nElo wide gate for justified large priors.
- `sprt-removal.toml`: `[-1.75, 0.25]` nElo simplification/removal gate.
- `sprt-repair.toml`: `[-5, 5]` nElo shared-signal repair gate.
- `match-fixed.toml` / `match-fixed-ltc.toml`: fixed-length diagnostic matches (`3+0.03` / `10+0.1`).
- `match-fixed-nodes.toml` / `match-fixed-movetime.toml`: equal-node / equal-movetime diagnostic reads.
- `calibrate-null.toml`: 30,000-game identical-binary null calibration pair.
- `spsa-tune.toml`: Rule 7c single-run SPSA policy (15 slots, 30 games/iter, `r-end = 0.00155`).
- `gauntlet.toml`: rating gauntlet (`tournament run`).
