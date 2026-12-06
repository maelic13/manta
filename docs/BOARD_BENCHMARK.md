# Board benchmark contract

The board benchmark is descriptive throughput evidence, not a playing-strength
test. Its versioned profiles freeze chess inputs, exact work, sampling and
output semantics so results with the same profile name are comparable.

## Cross-engine profile

`cross-engine-board-v1` uses these positions in order:

| Label | FEN |
|---|---|
| startpos | `rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1` |
| kiwipete | `r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1` |
| midgame | `rnbq1k1r/pppp1ppp/4pn2/8/1b1PP3/2N2N2/PPP2PPP/R1BQKB1R w KQ - 2 5` |
| endgame | `8/2p5/3p4/KP5r/8/8/8/7k w - - 0 1` |
| in-check | `rnbqkb1r/pppp1ppp/5n2/4p2Q/2B1P3/8/PPPP1PPP/RNB1K1NR b KQkq - 3 3` |

| Workload | Exact operation | Operations/iteration |
|---|---|---:|
| Legal moves | Generate the complete legal move list for every position. | 128 moves |
| Legal captures | Generate the legal capture list for every position. | 10 moves |
| Make/unmake | Generate legal moves, make and immediately unmake each one using stable preallocated state. | 128 moves |
| Threshold SEE | Evaluate `SEE >= 0` for every legal capture using P/N/B/R/Q/K values 100/300/300/500/900/20000. | 10 captures |
| Perft | Count start-position depth-four legal leaves. | 197,281 nodes |
| Two-ply simulation | Make each legal root move, generate the reply list, count replies, then unmake. | 4,597 moves |

The working set is created before timing and is neither allocated nor copied in
the timed region. Every workload must restore it exactly. A dead-code-
elimination barrier consumes generated lists, state or results. Preflight must
match every operation count before timing begins.

Each workload receives a 150 ms warm-up followed by eleven independent 150 ms
samples. Report the median operations per second, median absolute deviation,
MAD percentage, operations per iteration and total iterations.

Within a sample the deadline clock is read once per calibrated batch, not once
per iteration. A monotonic clock read costs tens of nanoseconds while the
ten-operation workloads complete an iteration in roughly a hundred, so a
per-iteration deadline test would leave a double-digit percentage of clock
overhead inside the timed region and report it as board throughput. The batch
is sized during warm-up to about one millisecond of work, which puts the
residual clock cost near 0.002% and leaves the estimator, sample count and work
quanta unchanged. Debug results are correctness and instrumentation context
only. Peak-speed evidence requires
`ReleaseFast`, a native CPU target, an idle stable-power host and a complete
machine/toolchain/build manifest.

## Historical profiles

`legacy-board-a-v1` uses the cross-engine corpus and six workloads, but
reproduces the earlier fixed iteration/warm-up schedule and eleven-sample
median/MAD estimator.

`legacy-board-b-v1` substitutes the FEN
`8/8/3p4/KPp4r/8/8/8/7k w - c6 0 1`, measures cached check detection instead
of threshold SEE, and reproduces its earlier Debug/optimized iteration counts
and best-of-three estimator. Its work quanta are 129 legal moves, 10 captures,
129 make/unmakes, 5 check tests, 197,281 perft nodes and 4,603 simulated replies.

Historical results are comparable only within the exact matching legacy
profile. They must never be mixed with the reconciled profile or used to infer
playing strength.

## Real-game cross-engine profile (`cross-engine-board-v3`)

`cross-engine-board-v3` replaces the five-root `v1` corpus with 512 real-game
positions (`tests/data/board_micro_positions.fen`, python-chess oracle:
`512` positions, `14,085` legal moves, `927` tactical moves, `657` checking
moves, `477` non-check positions, `13,029` quiet moves, and `969,767`
three-root perft leaves) and pins a shared SEE piece-value vector
(`100/300/300/500/900`) so Manta can be timed head-to-head against Stockfish,
Basilisk, Rarog, and Pawnocchio on identical work.

| Column | One operation | Work per pass |
|---|---|---:|
| `legal_gen` | Generate all legal moves into a reused list | 512 positions |
| `capture_gen` | Generate the search tactical stage (`captures` + all promotions) | 512 positions |
| `quiet_gen` | Generate non-tactical quiets on positions not in check | 477 positions |
| `staged_gen` | Run `tacticals` then `non_tactical_quiets` sequentially | 512 positions |
| `make_unmake` | Make and unmake one legal move using stable preallocated state | 14,085 moves |
| `see_captures` | Evaluate `see.atLeast(move, 0)` on one tactical move | 927 moves |
| `see_quiets` | Evaluate `see.atLeast(move, 0)` on one quiet move | 13,158 moves |
| `table_move_test` | Validate legal + mutated candidate TT moves via `isLegal` | 28,170 moves |
| `board_perft` | Bulk-counted legal perft across startpos d4, Kiwipete d3, CPW3 d5 | 969,767 leaves |

`tools/diag/board_micro_run.py` runs pinned, alternating-round reads across one
or more engines, enforces idle-host checks, verifies semantic oracle agreement,
and writes `manifest.json` + raw outputs under `/local/`.

## Real-search replay profile (`manta-board-replay-v1`)

`manta-board-replay-v1` captures the exact board-operation stream produced by a
real `bench 13` search (`40,577,257` nodes, `223,258,346` fixed 8-byte records
across all 40 roots) using a comptime-gated recorder binary
(`board-trace-record-bin`; compiled completely out of all default builds) and
replays it per operation class (`none`, `gen`, `see`, `gives_check`, `is_legal`,
`draw`, `all`) with `--stub` dispatch controls and `--verify` / `--plant`
live-wire integrity checks.

## Commands

```text
zig build board-micro -Dtier=native -Doptimize=ReleaseFast -- --preflight-only
python tools/diag/board_micro_run.py --out local/tools/results/board-v3 --binary manta=zig-out/bin/manta-board-micro.exe
zig build board-trace-record-bin board-replay-bin -Dtier=native -Doptimize=ReleaseFast
python tools/diag/board_replay_run.py --out local/tools/results/replay-head --record zig-out/bin/manta-board-trace-record.exe --replay head=zig-out/bin/manta-board-replay.exe
zig build board-bench -Doptimize=ReleaseFast -- --profile cross-engine-board-v1
```

Do not compile, run games, generate data or execute another timed workload
during a measurement. Discard contaminated results instead of adjusting them.
