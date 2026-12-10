# Manta experiment ledger

Compact decision index for tuning, playing-strength, and performance evidence.
Per-experiment registrations live in `docs/experiments/MAN-<area><N>.md`;
templates and registration/freeze procedures live in [PROCESS.md](PROCESS.md).
Full v1 (`0`–`6.5`) run prose is preserved in Git at `git show 986b658:EXPERIMENTS.md`.

## 1. Evidence and zero-adjudication boundary

- Register every candidate, baseline, hypothesis, setup, seed, bounds, cap,
  stop rule, and verbatim command **before** building or running games.
- Only a clean H1 SPRT promotes a prospectively registered candidate (`H0`
  rejects; a cap stop or maintainer stop is unresolved and never promotes).
- Measured games end **only by the rules of chess**: ADR-0071 (`natural-v1`)
  removed resignation, draw-count, and move-cap adjudication on `2026-09-12`.
  Results across operational-boundary changes are **not comparable** without an
  identical-binary null calibration (waived for `colosseum-cli 0.5.0` in `A.4.1`
  by maintainer decision; already calibrated on the same 5950X host in Rarog).

## 2. Active Phase A–I experiment index

| ID | Leaf | Summary | Disposition |
|---|---|---|---|
| [MAN-B01](experiments/MAN-B01.md) | `A.5.4` | `A.5` board/movegen/SEE rework + `.king = 0` LVA repair (`[-5, 5]` Case-3 SPRT vs `9af05ca`) | accepted — H1 after 3,612g (`+6.83 ± 7.76` Elo / `+9.97 ± 11.33` nElo, `LLR +2.98`, `0` faults; 200-pos PGO NPS `+2.94%`) |
| MAN-A01 | `A.6.2` | `A.6.2` 1T 7-engine baseline rating pool (`3+0.03`, `2,800`g) + conversion audit + pooled PGO NPS | observation — `1.03%` clean (`6-45-2720`, `0` Manta faults; `Rybka-4.1` 29 setup timeouts); `200`-pos PGO NPS `1.875M` (`+2.79%` vs `9af05ca`); `2/8` conversion throws |
| MAN-A02 | `A.6.2` | `A.6.2` 4T sibling-free 7-engine baseline rating pool (`3+0.03`, `1,400`g) + conversion audit | observation — `4.39%` (`23-77-1300`, `0` faults; `5.69%` vs 4 classical targets); `6.40M` NPS (`4.03×` 1T); `7/30` (`23.3%`) conversion throws |
| MAN-A03 | `A.6.2` | `A.6.2` fixed-node (`50k`) search/eval deficit decomposition vs SF16 HCE / Rarog 2.8.0 / Basilisk 1.11.0 (`1,200`g) | observation — `-676` Elo / `-4.72` plies vs SF16-HCE, `-646` / `-2.67` vs Rarog, `-507` / `-3.39` vs Basilisk (`0` faults, PGN recounts exact) |
| [MAN-E22](experiments/MAN-E22.md) | `B.1.2` | `B.1` whole `sf_11` (`9587eeeb`) HCE rebuild vs `MAN-E19` (`[0, 10]` wide SPRT, `5,000`-pair cap + `50k` equal-node + pooled PGO NPS) | accepted — H1 after 218g (`+184.53 ± 42.30` Elo / `+241.23 ± 46.12` nElo, `LLR +2.95`, `0` faults; `50k` equal-node `+141.54 ± 21.18` Elo / 800g; 200-pos PGO NPS `+10.84%` to `2.102M`; conversion `3` vs `8` throws) |
| [MAN-E23](experiments/MAN-E23.md) | `B.2.3` | `B.2.2` exact-parity `sf_11` HCE throughput pass (`6ba4b69`) vs `B.1.2` (`c133bda` / `man-e22-cand`): `4+4` pooled PGO `pext` NPS (`bench 13` + 200-pos game cohort) & exact parity | accepted — Step 1 on both workloads (`bench 13`: `+5.49%` [`+5.04%..+5.94%`] to `3.188M` NPS; 200-pos games: `+3.82%` [`+3.44%..+4.19%`] to `2.179M` NPS / `459.0 ns/node`; `0` disturbed cycles, `0/3,200` tree/depth mismatches, exact `23,533,118`) |

## 3. Manta 1 production baseline (`v1.2.2`, `986b658`)

| Area | Baseline state | Evidence |
|---|---|---|
| Classical evaluation | `MAN-E19` fitted structural HCE | H1 over prior evaluator after 1,932 games (`+50.09 ± 15.49` nElo) |
| One-thread search | `MAN-S29` complete rounded search fit | H1 over `MAN-S19` after 4,596 games (`+22.49 ± 10.04` nElo) |
| Clock policy | `MAN-T05` complete rounded time fit | `+24.48 ± 10.52` nElo (4,188 games; accepted by maintainer waiver) |
| SMP | `MAN-R03` main-authoritative lazy SMP | 4T vs 1T H1 after 194 games (`+187.72 ± 48.89` nElo) |
| Move ordering | `MAN-S30` live-history staged picker | H1 over `MAN-S29` after 8,752 games (`+13.19 ± 7.28` nElo) |
| Qsearch generation | `MAN-S34` tactical-only non-check qsearch | H1 over `MAN-S30` after 1,614 games (`+59.77 ± 16.95` nElo) |
| Mate windows | `MAN-S35` complete non-root window clip | Stopped neutral at 1,998 games (`+4.00 ± 9.32` Elo; maintainer exception) |
| Selective search | `MAN-S36` coordinated selective-search core | H1 over `MAN-S35` after 670 games (`+108.68 ± 17.86` Elo) |
| PV verification | `MAN-S37` principal-node TT refusal | Stopped neutral at 2,442 games (`-1.42 ± 10.11` Elo; maintainer retention) |
| Deterministic identity | One-thread depth-13 bench (`bench 13 1`) | `40,577,257` nodes, EBF `2.832` (legacy `bench 6 1` = `355,879` nodes) |

## 4. Cumulative and tuning history (`v1.0.0`–`v1.2.2`)

| ID | Scope and outcome |
|---|---|
| `MAN-C01` | Final Phase-5 `MAN-E19`/`MAN-S29` vs Phase-5.0, 1T `3+0.03` `[5,20]`: H1 after 126 games (`+459.61 ± 60.66` nElo) |
| `MAN-C02` | Final `MAN-T05` 4T vs Phase-5 `MAN-S29` 1T, `3+0.03` `[5,20]`: H1 after 150 games (`+305.51 ± 55.60` nElo) |
| `MAN-C04` | `1.1.1` vs `1.1.0` (issue #4 + clock reserve), `[-5,0]`: H1 after 3,026 games (`+14.71 ± 8.58` Elo) |
| `MAN-C05` | `1.2.0` vs `1.1.0` shipping head, `[-5,0]`: H1 after 2,760 games (`+16.38 ± 9.09` Elo) |
| `MAN-C06` | `1.2.1` vs `1.2.0` (Zig `0.17.0` speed-up), `[3,10]`: H1 after 1,094 games (`+40.52 ± 15.59` Elo) |
| `MAN-S26`–`MAN-S29` | `MAN-S26` sensitivity pilot (4,096g, not promoted); `MAN-S27` withdrawn; `MAN-S28` 10-coord 64,000g SPSA; `MAN-S29` promoted |
| `MAN-T01`–`MAN-T05` | `T01`/`T02` invalid, `T03` withdrawn; `T04` 6-coord 32,000g WF fit; `T05` promoted by maintainer waiver |

## 5. Rejected or parked hypotheses and open retry map

| ID or area | Verdict | Reopen only when |
|---|---|---|
| `MAN-S14` singular-extension family | Rejected and disabled | Re-derived inside `Phase C` (`C.3`) under `sf_19` singular extension cluster |
| `MAN-S16` capture history | Rejected and disabled | Re-derived inside `Phase C` (`C.2`) under `sf_19` history cluster |
| `MAN-S18` LMR synchronization | Rejected (`H0`) | Superseded by `MAN-S36`; archived vote switch stays off |
| `MAN-S20` main selectivity | Rejected (`H0`) | Re-derived inside `Phase C` (`C.2`/`C.3`) as complete cluster; archived switch stays off |
| `MAN-S21` extension/depth authority | Exhausted cap without H1 | Re-derived inside `Phase C` (`C.3`); archived switch stays off |
| `MAN-S23` / `MAN-S24` correction selectivity | Deterministically refuted / unopened | Structural correction-history cluster in `Phase C` (`C.2`) |
| `MAN-S25` pawn-structure correction history | Rejected (`H0`) | Re-derived inside `Phase C` (`C.2`) with multi-table correction histories |
| `MAN-E20` context-weighted space | Static fit failed validation floor | Replaced by whole `sf_11` HCE rebuild (`Phase B`) and `k-phase` refits (`Phase D`) |
| `MAN-E21` shelter-moderated king danger | Rejected (`H0` at `-9.31 ± 7.98` nElo) | Replaced by `sf_11` king-danger structure (`Phase B`) and nonlinear SPSA (`D.5.1`) |
| `MAN-R01` root-uncertainty time consumer | Rejected (`H0`) | Phase `E.1` time management audit |
| `MAN-R02` stability-gated aspiration | Exhausted 16,000-game cap | Archived stability switch stays off; mean/mean-square aspiration in `C.4` |
| `MAN-S31` isolated check-extension removal | Rejected by judgment (7,958 games, `-3.08 ± 7.63` nElo) | Only under unified extension policy (`Phase C`) |
| `MAN-S33` half-depth singular horizon | Stopped inconclusive (6,640 games, `+1.24 ± 8.36` nElo) | Re-derived under `Phase C` (`C.3`) singular verification |
| Colosseum harness | Parked in v1 | Reopened and adopted in `A.4.1` via `tools/colosseum.py` |
| Classical HCE refitting | Paused in v1 | Reopened in `Phase D` (`D.1`–`D.4`) on Phase `C` strong-search own games |
| Pre-NNUE search/time SPSA | Closed in v1 | Reopened inside `Phase C` clusters (`C.2`–`C.5`) and `Phase E` (`E.1`) |
