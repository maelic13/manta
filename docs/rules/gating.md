# Rules: Cluster Gating, SPRT, and Conditional SPSA

**Trigger:** Designing, registering, sizing, running, or judging SPRTs, SPSA fits, or release strength gates.
**Paths:** `src/**`, `docs/EXPERIMENTS.md`, `docs/experiments/**`, `tools/spsa*`, `tools/spsa_configs/**`, `tools/sprt*`, `tools/colosseum*`, `tools/colosseum/**`

## 1. Cluster gating and failure-stop rule

- Gate one dependency-complete, co-adapted **cluster** at a time — never isolated coupled sub-features and never a whole multi-phase programme at once.
- A cohesive bundle is permitted only when its parts are semantically inseparable, intermediate states are invalid or misleading, or individual effects are below affordable host resolution. State one mechanism-level hypothesis, exclude unrelated changes, preserve component switches, and run one final production SPRT. A passing bundle licenses the bundle, not every individual component; use targeted value-of-information ablations rather than an exhaustive matrix.
- **Two rejected clusters stop a programme** and force a fresh evidence audit before building a third.

## 2. Authoritative SPRT and promotion discipline

- A retained production-executable candidate requires the registered one-thread SPRT specified by its `docs/PLAN.md` step (or an exact speed optimization).
- **Exact identity vs playing candidate:** a candidate claiming behavior identity must reproduce the accepted `bench` fingerprint, PV, and results; a diagnosed legal deterministic mismatch reclassifies it as a playing candidate rather than rejecting it for strength. Documentation, tests, and disabled diagnostics require no games.
- **One authoritative gate per claim:** prospectively select one time control and thread scope for the claim and run one authoritative SPRT under the accepted clock policy. Fixed-node games may diagnose quality per node but never promote a candidate, and the same change is not automatically re-gated at several time controls or thread counts.
- **Brackets:**
  - `[0, 3]` nElo: default cluster gate.
  - `[0, 10]` or `[3, 10]`: wide gate only for justified large priors (and `gainer` `[3, 10]` / `simplify` `[-5, 0]` / `calibrate` / `fixed` via `-Mode` when using `tools/sprt.ps1`, writing any explicit `-Elo0`/`-Elo1` reason into the registration).
  - `[-1.75, 0.25]`: removal gate.
  - 3-case repair ladder for bug fixes: Case 1 (exact/confined) -> no games; Case 2 (near-zero signal) -> 2,000-game harm read; Case 3 (shared signal) -> `[-5, 5]`.
- **Immutable bounds & gate sizing:** freeze bounds, cap, book, and game-end rules before any game runs. Fit each gate to the change rather than copying the last template; size caps to the expected drift or exposure. Never extend, splice, or counterfactually re-score a stopped SPRT, and record SPRT boundary estimates as first-crossing estimates rather than unbiased effect sizes.
- **Non-promotion:** `H0`, an exhausted cap, and a maintainer-stopped inconclusive run never promote and never authorize tuning, splicing, extending, or an automatic retry.
- **Calibration obligation & pilots:** an ordinary SPRT needs no pilot while operational boundaries are unchanged; a pilot is only for a changed boundary. Any operational boundary change (harness, book, clock, or adjudication policy) requires an identical-binary null calibration before the next registered candidate; results across an operational boundary are not directly comparable.

## 3. Conditional Rule 7c SPSA and curvature sweeps

- Reaching a numbered phase does not automatically authorize SPSA. Propose SPSA only after affected consumers freeze and evidence shows a joint fit of interacting continuous parameters is necessary and worth its game budget. Never mix search and HCE coordinates in one SPSA run.
- **Mandatory zero-game curvature sweep:** before any SPSA, run a 5-coordinate curvature sweep (`0.5x`, `0.75x`, `1x`, `1.5x`, `2x`) with a measured noise floor. If all coordinates are flat or monotone, skip SPSA.
- **Rule 7c continuous run:**
  - Run one continuous run (15 slots, 30 games/iteration) to a registered ceiling (default 6,000 iterations = 180,000 games).
  - Perturbation = 2 steps graded by rail room, `r_end = 0.00155`, and **no fixed fault limit** that blocks resume.
  - Read checkpoints at 2,000 iterations and every +1,000 iterations (`tools/spsa_read.py` (planned) on `0.5.0`, migrating to `colosseum-cli spsa read --json` + thin threshold check on demand once `0.6.0` is adopted) via exact sign-replay gradient-z test (`z = sum(delta * D) / sqrt(sum(D^2))`); stop when `quiet`.
  - Audit movers and rail hits (`tools/spsa_theta_audit.py`, once added in `A.4.2`) before baking theta.
  - Gate theta vs seeds: 6,000 fixed games if the tune gain read is `>= +10` Elo (95% CI > 0), else a `[0, 3]` SPRT.
