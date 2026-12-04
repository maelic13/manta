# Rules: Measurement, Harnesses, Profiling, and Pooled NPS

**Trigger:** Running, configuring, or auditing benchmarks, profiling, pooled NPS, SPSA, or match harnesses.
**Paths:** `tools/**`, `config/**`

## 1. Measurement discipline

- **Purpose-first reads:** measure only the prospective quantities needed by the current decision. Freeze implementation first, then make the final measurement once.
- **No fixed exchange rates:** theory truth, conversion, tree shape, NPS, and Elo have no fixed exchange rate. Correctness, node reduction, depth, NPS, and static loss do not prove playing strength.
- **Evaluator throughput:** for a coherent evaluation-strength candidate, evaluator throughput is a cost diagnostic rather than an automatic refutation; representative time-controlled games measure the net result. A pre-game cost veto requires an explicit operational or host-budget derivation — never invent an Elo-equivalent speed threshold.
- **Counter-unit discipline:** never infer safe pruning headroom from a low re-search rate, unique work from overlapping inclusive counters, or game strength from fixed-depth node savings.
- **One-thread vs multi-thread:** one-thread behavior is the deterministic baseline; multi-thread correctness, time safety, strength, and scaling are separate gates. Never infer multi-thread scaling from 1T results or treat scaling beyond measured thread counts as anything other than a hypothesis.

## 2. Designated host and maintainer-run job preparation

- The designated game-testing, tuning, and cross-engine comparison host is the separate **Ryzen 9 5950X**, not the development workspace computer. Agents never start long games, SPRTs, SPSA, datagen, PGO sweeps, or heavy profiling runs.
- Before handing a job to the maintainer, prepare and verify:
  - exact candidate/baseline source and binary identities, hashes, and toolchain/options (committed clean tree; harnesses must refuse `-m-` dirty builds, diagnostic builds, and tune builds);
  - a live-verified setup-only command (`--setup-only` / smoke wire check);
  - prospective pair/game cap, qualified retained pair rate, expected and worst-case wall time, storage estimate, checkpoint/resume path, and stop rule.
- Require the returned manifest, log, PGN, and checkpoint before recording any verdict.
- **Idle-host guard:** measure timing/NPS only on an idle host (check CPU load `<= 15%` and ensure no overlapping datagen, builds, or engine runs).
- **Live-wire proof:** prove a guard or harness wire live before trusting a null from it — a known-bad input must make it fail, and an absurd option value must move the numbers.

## 3. Match harnesses and shared conditions

- **Primary vs backup:** use the harness and SPSA tooling that `docs/PLAN.md` and `docs/EXPERIMENTS.md` name as current; never substitute a parked or unqualified harness silently. Target architecture (`A.4.1`): pinned **Colosseum CLI `0.5.0`** via portable Python (`tools/colosseum.py` + TOML profiles once added in `A.4.1`; upgrade to `0.6.0` on demand once released to adopt `spsa read`, `host-load`, and durable `nps`) as primary harness, keeping `fastchess` and `weather-factory` working as backup cross-checks through unified `tools/harness_common.py` guards (once added in `A.4.1`).
- **Portable Python tooling:** write all new and migrated harness, SPSA, NPS, profiling, and diagnostic tools in portable Python rather than `.ps1` scripts; verify on Windows x64 first and fix other platforms on demand.
- **Zero adjudication (ADR-0071):** measured games end **only by the rules of chess** — no resignation threshold, no draw-after-N-moves rule, no move cap, across SPRT, SPSA, and datagen alike. Never reintroduce adjudication to make a run cheaper.
- **Standard match contract:** `3+0.03`, `Hash=64`, `Threads=1` (explicit sibling-free physical cores for 4T, never SMT siblings), `UHO_Lichess_4852_v1.epd` paired/reversed in random order, 20 ms margin, kept per-slot processes, 14 concurrent games on pinned physical cores excluding CPU 0 (15 slots for SPSA), standardized `10 ms` opponent clock overhead, `<= 0.5%` fault ceiling, PGN pentanomial recount.

## 4. Two-step pooled NPS and inline-attributing profiler (`A.4.3`)

- **Two-step NPS (`tools/nps_read.py` on `0.5.0`, migrating to `colosseum-cli nps` + `host-load` on demand once `0.6.0`+ ships durable `--positions-file`):** run interleaved cycles over clean PGO (or ReleaseFast) builds per arm with an idle-host check and antivirus warmup (verify whether Zig PGO builds are deterministic single images before pooling 4 copies per arm):
  - Step 1: 2 cycles (`+-0.4%`), accept `>= +0.9%` / `NO_CHANGE <= +0.1%`.
  - Step 2: 6 cycles (`+-0.3%`), accept `>= +0.5%` with CI > 0; reject cycles `> 1%` from arm median.
  - Measure on **both** `bench 13` AND the frozen 200-position game cohort at matched node budget so memory/prefetch gains hidden by L3-resident bench are observed.
- **Inline-attributing profiler:** use debug line tables + `llvm-symbolizer` (user-mode sampling), never uncalibrated ETW/PMC counters.
- **Live cross-engine reads:** measure against real local Stockfish (`sf_16` HCE, `sf_11` `9587eeeb`, `sf_19`), Rarog, and Basilisk binaries (kept outside Git).
