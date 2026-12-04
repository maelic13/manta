# Rules: Research, Donors, and Mechanism Design

**Trigger:** Investigating a leaf, auditing donors, designing mechanisms or clusters, or proposing experiments.
**Paths:** `src/**`, `analysis/**`, `docs/DONOR_ARCHITECTURE_RESEARCH.md`, `docs/HCE_*.md`, `docs/SEARCH_*.md`, `config/**`

## 1. Readiness and research packets (`READY_FOR_IMPLEMENTATION`)

`READY_FOR_IMPLEMENTATION` is a hard contract boundary. Research fixes the mechanism, semantics, interactions, invariants, falsifiers, and gate rules before implementation begins.

A complete research packet states:
- the exact chess/search/eval question and competing hypotheses;
- shared signals, state producers, transformations, and every consumer;
- Zig hot-path invariants (allocations, branches, cache footprint, thread safety);
- the cheapest discriminating test; and
- a frozen prediction, falsifier, and stop rule before any exposure.

## 2. Mandatory chess-domain reasoning

Before implementing, designing, or reviewing any chess, search, or evaluation change, state:
1. the chess rule or search/evaluation mechanism involved;
2. the producer, transformations, and every consumer of changed state/evidence;
3. legal-position, terminal, draw/history, and special-move consequences;
4. score, bound, and provenance assumptions;
5. expected node, branch, cache, allocation, and thread behavior;
6. why the change could improve correctness, speed, or playing strength; and
7. which evidence can refute the hypothesis.

Do not mechanically translate another implementation, preserve a formula because it is familiar, or accept a mechanism merely because existing tests pass.

## 3. Activity, interactions, and shared depth contracts

- Audit producers, consumers, ordering-to-pruning feedback, evaluation-to-margin coupling, TT masking, and history gravity before changing any mechanism.
- Every search consumer shares the accepted evidence and depth contract recorded in the owning ADR/`ARCHITECTURE.md` (folding into `docs/DESIGN.md` in `A.1.2`); never add a private depth, ordering, or evaluation policy beside it.
- Prefer one independently meaningful idea per candidate. Keep the numbered phase order in `PLAN.md` (migrating to `docs/PLAN.md` in `A.1.2`); do not pull later-phase mechanisms forward or bypass evidence steps of the open phase.
- Any candidate recorded as rejected, parked, or inconclusive in `EXPERIMENTS.md` (splitting into `docs/EXPERIMENTS.md` in `A.1.2`) stays off; never revive its switch merely because a reference engine has the feature, and re-derive dependent proposals against current production before implementing.

## 4. Donor boundary, citations, and originality

- **Primary donor:** Stockfish (`GPL-3.0-or-later`; `sf_19` / dated `master` for search, SMP, TM, WDL, and NNUE; `sf_11` commit `9587eeeb` for classical HCE).
- **Secondary donor:** Pawnocchio (`GPL-3.0`; Zig structure, hot-path bitboard/SIMD/PEXT idioms, build targets, NUMA). Stockfish governs all chess and search behavior.
- **AGPL or unlicensed engines:** ideas-only — never code, constants, tables, or named donors.
- **Implementation parity is forbidden** outside explicitly specified structural donor-seed phases (`B.1`). Adopt concepts, derive mechanisms independently, write original Zig, and choose Manta's own values. Never import tuned constants, confidence assumptions tied to another evaluator, or trace targets.
- Cite exact donor commit SHAs (`git -C <donor> show <hash>:<path>`). Keep zero foreign code or patches tracked in Git (`config/eval-reference.json`, `docs/HCE_COVERAGE.md`, `docs/SEARCH_COVERAGE.md`).
- **Shared vs first-party tooling:** `net_trainer` owns engine-agnostic NNUE data, training, export, format, and conformance tooling; do not fork, vendor, or independently reimplement third-party shared tooling in Manta. Basilisk and Rarog are the maintainer's own engines under the same licence: their tooling may be copied into Manta and maintained as first-party code (compare both and take the better version, held to Manta's standards).

## 5. Constants as seeds and frozen predictions

- Ported GPL search constants sit on the donor's evaluation scale and tree population. Convert eval-coupled search seeds using the three-column rule (scaled `sf_19`, scaled `9587eeeb`, and current Manta value), sweep for curvature, fit locally, and gate before adoption.
- Freeze predictions before exposure: commit experiment registrations before building or running them, and append calibration afterwards without rewriting the prediction.
- Refusing to build a mechanism whose chess rationale, interactions, or invariants do not come out clean — or refuting an unmeasured assumption in `PLAN.md` or `EXPERIMENTS.md` — is a deliverable of equal standing to a diff. State the exact invariant or defect and the cheapest check that would settle it; never soften a negative result or manufacture a disagreement.
