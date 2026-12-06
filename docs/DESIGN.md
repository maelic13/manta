# Manta design contract

The engine-specific invariants that an agent must verify **before** proposing or
implementing any mechanism change. This file is deliberately compact and owns no
roadmap or history:

| File | Owns |
|---|---|
| [AGENTS.md](../AGENTS.md), `docs/rules/` | How to work: universal contract, triggered modules, model mapping |
| [PLAN.md](PLAN.md), [GUIDE.md](../GUIDE.md) | What to work on, order of work, checkpoint, and holds |
| [PROCESS.md](PROCESS.md) | Recurring procedures: packets, registrations, harnesses, SPSA, releases |
| [EXPERIMENTS.md](EXPERIMENTS.md) | What has been tried, frozen predictions, verdicts, retry triggers |
| [HISTORY.md](HISTORY.md) | Closed work, retired v1 numbering map, and sweep parent SHAs |
| **[DESIGN.md](DESIGN.md)** | **What is true about the engine right now and must stay true** |

If a statement here disagrees with Zig source, **the source wins and this file
has a defect** — update this contract in the same change that discovers the
disagreement.

## 1. The Four Questions

Every proposed mechanism must answer these four questions in writing before any
implementation diff begins:

1. **What mechanism should produce strength or speed?** Name the chess, search,
   evaluation, or CPU property; "Stockfish has it" is not a mechanism.
2. **What existing features interact with it?** Name the producers, stored state,
   and consumers in this codebase with file and line; "none" is a claim to defend.
3. **What engine invariants must remain true?** From Section 3 below plus any
   subsystem-local invariant the change touches.
4. **What experiment or test would falsify the hypothesis?** Registered before
   running games or benchmarks, with an explicit verdict rule.

Refusing to implement a mechanism that fails (1)–(4) is a complete deliverable,
not a failure.

## 2. Inward dependency architecture

Manta uses Clean Architecture as an inward dependency rule, not as runtime
virtual dispatch (`ARCHITECTURE.md` folded here in `A.1.2`; enforced by
[check_arch.py](../tools/diag/check_arch.py)):

```mermaid
flowchart TD
    composition["Composition root: main.zig"]
    facade["Library facade: manta.zig"]
    uci["UCI input and presentation adapter: src/uci/"]
    adapters["Clock, CPU, file, and Syzygy adapters"]
    engine["Application: src/engine/"]
    search["Policy: src/search/"]
    eval["Policy: src/eval/"]
    chess["Domain: src/chess/"]
    score["Domain value: src/score.zig"]

    composition --> uci
    composition --> adapters
    composition --> engine
    composition --> facade
    facade --> engine
    facade --> search
    facade --> eval
    facade --> chess
    facade --> score
    uci --> facade
    adapters --> engine
    adapters --> search
    adapters --> eval
    adapters --> chess
    engine --> search
    engine --> eval
    engine --> chess
    engine --> score
    search --> eval
    search --> chess
    search --> score
    eval --> chess
    eval --> score
    score --> chess
```

- Arrows mean "may import or depend on"; edges not drawn are forbidden, and no
  inward domain/policy module (`chess`, `score`, `eval`, `search`, `engine`)
  may import `src/uci/` or perform direct stdout/stderr I/O.
- `src/uci/` imports the `manta` facade (`src/manta.zig`) and never bypasses
  the boundary with direct relative imports into `src/chess/`, `src/eval/`, or
  `src/search/` (using `engine` for control, `chess`/`score` for legal PV and
  `cp`/`mate` formatting, and `search` only for `CompletedIteration` / tune
  parameter descriptors).
- `src/score.zig` depends only on `src/chess/types.zig` (`max_ply`) to keep one
  shared ply limit across the codebase.
- Port contracts live with the inward consumer that owns the need (command/event
  sinks in `engine`, tablebase probe contract in `search`, evaluator interfaces
  in `eval`). Runtime indirection belongs only at approved coarse boundaries.

## 3. Engine invariants (verified against `src/`)

### Score, mate, and tablebase bands (`src/score.zig`, `src/chess/types.zig`)
- `max_ply = 256` (`src/chess/types.zig`, aliased by `src/score.zig`); never
  introduce a second independent ply limit.
- Search score bounds (`src/score.zig`):
  - `units_per_pawn = 100` (centipawn scale; `EvaluatorScale.toSearch` truncates
    toward zero to preserve exact color antisymmetry).
  - `mate_raw = 32_000`, `infinity_raw = 32_001`, `none_raw = 32_002`.
  - Mate band: `mate_min_raw = mate_raw - max_ply = 31_744` (`|raw| >= 31_744`
    and `<= 32_000`; `mateIn(plies) = 32_000 - plies`, `matedIn(plies) = -32_000 + plies`).
  - Tablebase band: `31_488..31_743` (`tablebase_min_raw..tablebase_max_raw`).
  - Ordinary evaluation band: `-31_487..31_487` (`[-ordinary_max_raw, ordinary_max_raw]`).
- Draw and neutral evaluation are `0`; internal scores favor the side to move,
  while root UCI output is from the root side's perspective. Static evaluation
  must never manufacture terminal, draw/rule-50, or tablebase scores owned by search.

### Evaluation and endgame recognizers (`src/eval/endgame.zig`)
- Seven-piece cutoff (`@popCount(occupied) <= 7`) gates 16 exact-signature
  recognizers (`kbnk` through `krppkrp`) plus the bare-king `kxk` fallback (17
  `Kind` variants total).
- Recognizers emit only white-relative ordinary `Value` or `Scale` factors (never
  mate, draw, or tablebase verdicts). Heuristic scaling never asserts a draw it
  cannot prove (guarded by floor constants once Phase `D.3` completes).
- A specialized endgame term's non-regression blast radius equals its
  dispatcher's promotion closure (e.g., `KBN-K` reaches pawn-promoting parents).

### Transposition table and concurrency (`src/search/tt.zig`)
- `Cluster` is 64-byte aligned holding `ways = 4` `Entry` slots (`payload:
  std.atomic.Value(u64)` + `guard: std.atomic.Value(u64)`).
- Lock-free store sequence: invalidate `guard.store(0, .release)`, write
  `payload.store(payload, .monotonic)`, publish `guard.store(validation(key,
  payload), .release)`. Probes check `guard_before != 0`, `guard_before ==
  guard_after`, and `guard_after == validation(key, payload)` so torn or mixed
  SMP reads become misses.
- Stored mate and tablebase scores (`isDistanceRelative`) normalize to/from
  node-relative vs root-relative ply distance on store and probe;
  `scoreFromTableWithClock` also guards mate scores against `rule50` (demoting
  undeliverable mates where `distance > 99 - min(rule50, 99)` to
  `±mate_min_raw`). `static_eval` stores raw (rule-50 undamped) evaluation when
  representable.
- Every TT move consumer must validate legality on the live position before use.

### Deterministic fingerprint and measurement layers (`src/engine/bench.zig`)
- Bench contract `manta-search-bench-v1`: `default_depth = 13`,
  `fingerprint_depth = 13` (`16,195,477` nodes, EBF `2.807` post-`MAN-B01`;
  legacy depth-6 ablation tests retain `legacy_depth6_fingerprint_depth = 6`),
  `hash_bytes = 16 MiB`.
- Exact bench parity is a provenance fingerprint, **never** proof of behavioral
  identity (eval activation, terminal checks, time control, and path-dependent
  state can alter play at identical `bench`).
- Manta separates four measurement layers with no fixed exchange rate between
  them: (1) deterministic/invariant correctness, (2) diagnostic tree/eval/speed
  counters, (3) fixed-node quality reads, and (4) time-controlled natural-end
  games (`3+0.03` / `10+0.1`).

### Hot-path performance contracts
- Zero heap allocation, formatting, I/O, locks, or avoidable shared atomics in
  node, move-generation, search, or evaluation hot paths.
- Scalar Zig implementations are authoritative; SIMD/BMI2/ISA-tiered paths must
  remain integer-exact against scalar.
