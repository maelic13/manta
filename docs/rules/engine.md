# Rules: Engine Implementation, Zig, and Verification

**Trigger:** Editing Zig source, build files, tests, or upgrading the Zig toolchain.
**Paths:** `src/**`, `tests/**`, `build.zig`, `build.zig.zon`, `build_support/**`, `zlint.json`

## 1. Implementation boundary and false-premise loop

- Implement from the leaf's registered handoff (`READY_FOR_IMPLEMENTATION`). Treat research decisions, semantics, invariants, and experiment designs as fixed; never broaden a mechanism, tune adjacent parameters, or pull forward later steps.
- If a research premise proves false during implementation, preserve useful instrumentation, document the contradiction, and return the leaf to `RESEARCH` (log a numbered amendment rather than rescuing a broken hypothesis).

## 2. Architecture and hot-path contracts

- Enforce Manta's strict inward dependency DAG (`docs/DESIGN.md`; also enforced by `tools/policy_check.zig` and `tools/diag/check_arch.py` once added in `A.1.3`):
  `chess -> score -> eval -> search -> engine -> uci -> main`.
- Every search consumer shares the accepted evidence and depth contract; never add a private depth, ordering, or evaluation policy beside it.
- **Hot-path bans:** zero heap allocation, formatting, I/O, locks, avoidable copies, or avoidable shared atomics in ordinary node, move-generation, search, or evaluation hot paths.
- Use explicit allocators and ownership, precise types, optionals, error unions, and tagged unions. Prefer `comptime` specialization and concrete hot-path types; runtime indirection belongs only at an approved coarse boundary.
- Keep `unsafe`/unchecked operations local, documented by a stated invariant, and covered by safety builds plus focused tests.
- The scalar implementation is authoritative; SIMD/optimized backends must be integer-exact against scalar.
- Write brief comments explaining the non-obvious chess or engineering invariant ("why", not "what"); never narrate roadmap step numbers or earlier versions as explanations. Preserve unrelated comments and docstrings.

## 3. Zig version and upgrade protocol

- Track the **latest stable Zig release** (`0.17.1` currently). Deprecated Zig APIs, nightly syntax, compatibility shims, and suboptimal patterns are forbidden.
- Every new stable Zig release lands as an ad-hoc between-units PR following the 6-step protocol:
  1. **Survey:** read release notes and LLVM version bump across every crossed release; audit `src/`, `tests/`, `build.zig`, `build_support/`, and `tools/` for deprecated APIs and new features, recording recommendations in `analysis/zig_<ver>_features_<date>.md` (feature adoptions land in separate commits *after* the pin).
  2. **Register:** record baseline/candidate compilers, fingerprint, and instruction-change prediction before building.
  3. **Qualify & Pin:** update `build_support/zig_version.zig`, `build.zig.zon`, `.github/actions/setup-zig/action.yml`, and `tools/ci/install-zig.{ps1,sh}` (verified SHA-256s); pass `zig build lint`, `zig build check`, and `Debug`/`ReleaseSafe`/`ReleaseFast` tests at the exact fingerprint.
  4. **Code Compare (`tools/diag/code_compare.py`, once added in `A.2.3`):** disassemble clean builds on both compilers (plain and PGO modes) and compare normalized instructions (never raw bytes); if normalized instructions match in both modes, skip timed NPS reads.
  5. **Conditional Speed Read:** when normalized instructions differ (typical on a Zig minor or LLVM major upgrade), run a controlled NPS read even at an identical fingerprint; identical-instruction point releases owe neither timed reads nor games. Never let a compiler step fall between an SPRT's arms unless explicitly declared.
  6. **Record:** update the checkpoint in `docs/PLAN.md` and add one `[Unreleased]` line in `CHANGELOG.md` (`Building from source requires Zig <version>.`).

## 4. Verification, invariants, and deterministic fingerprints

- Every non-trivial test or suite must name the domain invariant or engineering contract it protects. Prefer independent oracles or domain properties over re-implementing production logic in tests:
  - legal chess rules, independently derived perft, and terminal outcomes;
  - randomized make/unmake with complete state recomputation;
  - metamorphic properties with stated chess preconditions and exceptions;
  - legal PV/bestmove, mate-distance, and draw/history semantics;
  - feature-on/off equivalence where behavior must be preserved;
  - allocation, bounds, cancellation, ordering, and concurrency instrumentation (including 0-allocation per-node guards at 1T and 4T);
  - scalar/backend and incremental/full-refresh conformance.
- Do not reproduce production logic inside a test and call it independent. Never assert an exact evaluation, node count, byte size, constant, or tuning value merely because it is current output (only for documented format contracts, frozen conformance snapshots, or diagnostic fingerprints).
- Never update an expected value to make a failure disappear or relax a correctness test in the commit whose change made it fail. Determine whether the implementation, expectation, or chess premise is wrong; if a test's precondition was wrong, fix it in its own commit with justifying evidence.
- Passing tests is necessary, not sufficient: ask whether the tested property is meaningful for legal chess and for the goal of producing a stronger engine. Use cheap compile and focused invariant tests (`Debug`, `ReleaseSafe`, `ReleaseFast`) while editing; run full suites before releases or when requested, and record which gates actually ran.
- **Deterministic fingerprint:** native `ReleaseFast` `bench 6 1` (`355,879` nodes, migrating to 40-position `bench 13` in `A.4.4`) in every affected arm. Exact `bench` identity is a necessary fingerprint, never proof of behavioral identity (eval activation, terminal logic, time handling, and path-dependent changes can alter play at identical `bench`). Treat any mismatch as a diagnostic: obtain and explain the new value with the narrowest command before deciding further action.
