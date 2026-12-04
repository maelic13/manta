"""Tests for A.4.2 Rule 7c SPSA pipeline and curvature sweep tools."""

from __future__ import annotations

import json
import pathlib
import sys
import tempfile
import unittest

TOOLS_DIR = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS_DIR))

import spsa_config_to_colosseum as conv  # noqa: E402
import spsa_convergence_model as model  # noqa: E402
import spsa_curvature_sweep as sweep  # noqa: E402
import spsa_read as sr  # noqa: E402
import spsa_theta_audit as audit  # noqa: E402


def make_synthetic_spsa_run(
    root: pathlib.Path,
    *,
    iterations: int = 20,
    ceiling: int = 20,
    games_per_iteration: int = 10,
    seed: int = 42,
    signal_knob: int | None = None,
    faults: dict | None = None,
    push_to_rail: bool = False,
) -> tuple[pathlib.Path, pathlib.Path]:
    knobs = [
        {"name": "KnobA", "initial": 100.0, "c0": 10.0, "min": 50.0, "max": 150.0, "step": 5.0},
        {"name": "KnobB", "initial": 50.0, "c0": 4.0, "min": 10.0, "max": 90.0, "step": 2.0},
    ]
    if push_to_rail:
        knobs[0]["initial"] = 148.0
    schedule = sr.Schedule(iterations=ceiling, alpha=0.601, gamma=0.102, stability=ceiling / 10.0, r_end=0.00155)
    signs = sr.perturbation_signs(seed, iterations, len(knobs))
    centres = [[k["initial"] for k in knobs]]
    games_lines: list[str] = []
    for k in range(iterations):
        if signal_knob is not None:
            d = 4 * signs[k][signal_knob]
        else:
            d = 0
        wins = (games_per_iteration + d) // 2
        losses = games_per_iteration - wins
        for g in range(games_per_iteration):
            result = "WhiteWin" if g < wins else "BlackWin"
            games_lines.append(
                json.dumps(
                    {
                        "game": {
                            "iteration": k,
                            "sample": "official",
                            "scorable": True,
                            "white": "a",
                            "result": result,
                        }
                    }
                )
            )
        r = schedule.ratio(k)
        nxt = []
        for i, kn in enumerate(knobs):
            c = kn["c0"] * schedule.perturbation_factor(k)
            val = min(max(centres[-1][i] + c * r * d * signs[k][i], kn["min"]), kn["max"])
            nxt.append(val)
        centres.append(nxt)

    run_dir = root / "run"
    run_dir.mkdir(parents=True, exist_ok=True)
    stream = dict(sr.RNG)
    stream["master_seed"] = seed
    stream["stream_seed_sha256"] = sr.stream_seed(seed, sr.RNG["stream_name"]).hex()
    (run_dir / "spsa-schedule.json").write_text(
        json.dumps(
            {
                "knobs": knobs,
                "schedule": {
                    "iterations": ceiling,
                    "alpha": schedule.alpha,
                    "gamma": schedule.gamma,
                    "stability_constant": schedule.stability,
                },
                "r_end": schedule.r_end,
                "perturbations": stream,
            }
        ),
        encoding="utf-8",
    )
    (run_dir / "resolved-config.json").write_text(
        json.dumps({"settings": {"games_per_iteration": games_per_iteration}}), encoding="utf-8"
    )
    (run_dir / "games.jsonl").write_text("\n".join(games_lines) + "\n", encoding="utf-8")
    (run_dir / "checkpoint.json").write_text(
        json.dumps({"payload": {"faults": faults or {"engine_a": 0, "engine_b": 0, "infrastructure": 0}}}),
        encoding="utf-8",
    )
    history_path = run_dir / "history.json"
    history_path.write_text(
        json.dumps(
            {
                "report": {
                    "knobs": [k["name"] for k in knobs],
                    "completed_iterations": iterations,
                    "run_status": "completed",
                    "rows": [{"iteration": i, "centers": row} for i, row in enumerate(centres)],
                }
            }
        ),
        encoding="utf-8",
    )
    return run_dir, history_path


class SpsaToolsTests(unittest.TestCase):
    def test_config_converter_rule7c_roundtrip_and_check(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg_dir = pathlib.Path(tmp) / "configs"
            cfg_dir.mkdir()
            surface = {
                "LmrBase": {"value": 75, "min_value": 20, "max_value": 200, "step": 10},
                "TightKnob": {"value": 12, "min_value": 10, "max_value": 50, "step": 5},
            }
            (cfg_dir / "config_demo.json").write_text(json.dumps(surface), encoding="utf-8")
            (cfg_dir / "fixed_demo.json").write_text(json.dumps({"Hash": 64}), encoding="utf-8")

            rc = conv.main(["demo", "--rule7c", "--ceiling", "6000", "--configs", str(cfg_dir)])
            self.assertEqual(rc, 0)
            rc_chk = conv.main(["demo", "--rule7c", "--ceiling", "6000", "--configs", str(cfg_dir), "--check"])
            self.assertEqual(rc_chk, 0)

            tune_text = (cfg_dir / "colosseum" / "demo.tune.toml").read_text(encoding="utf-8")
            run_text = (cfg_dir / "colosseum" / "demo.run.toml").read_text(encoding="utf-8")
            self.assertIn("r-end = 0.00155", run_text)
            self.assertIn("room 0.40 steps", tune_text)

            # Mutating generated file breaks --check
            (cfg_dir / "colosseum" / "demo.tune.toml").write_text(tune_text + "# edited\n", encoding="utf-8")
            rc_fail = conv.main(["demo", "--rule7c", "--ceiling", "6000", "--configs", str(cfg_dir), "--check"])
            self.assertEqual(rc_fail, 1)

    def test_spsa_read_exact_replay_verdicts_and_theta_audit(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            # 1. Quiet run -> STOP_QUIET
            run_dir, hist = make_synthetic_spsa_run(root / "quiet", iterations=20, ceiling=40, signal_knob=None)
            run = sr.load_run(run_dir, cli=None, history_json=hist)
            res = sr.read(run, at=20, window_size=10, first=20, every=10, null_reps=4)
            self.assertEqual(res["verdict"], "STOP_QUIET")
            self.assertFalse(res["live"])

            # 2. Strong live signal -> CONTINUE (before ceiling) and theta audit works
            run_dir2, hist2 = make_synthetic_spsa_run(root / "live", iterations=20, ceiling=40, signal_knob=0)
            run2 = sr.load_run(run_dir2, cli=None, history_json=hist2)
            res2 = sr.read(run2, at=20, window_size=10, first=20, every=10, null_reps=4)
            self.assertEqual(res2["verdict"], "CONTINUE")
            self.assertTrue(res2["live"])
            self.assertIn("KnobA", res2["over_line"])

            cfg = {
                "KnobA": {"value": 100, "min_value": 50, "max_value": 150, "step": 5},
                "KnobB": {"value": 50, "min_value": 10, "max_value": 90, "step": 2},
            }
            loaded = audit.load_checkpoint(run_dir2, cfg, at=20, cli=None, history_json=hist2)
            classified = audit.classify(loaded, loaded["step"])
            z, stat, null = audit.z_scores(loaded["steps"], draws=50)
            self.assertEqual(len(z), 2)
            self.assertGreater(abs(z[0]), 2.0)
            self.assertIn("KnobA", classified["steps_moved"])

            # 3. Rail stop
            run_dir3, hist3 = make_synthetic_spsa_run(
                root / "rail", iterations=20, ceiling=40, signal_knob=0, push_to_rail=True
            )
            run3 = sr.load_run(run_dir3, cli=None, history_json=hist3)
            res3 = sr.read(run3, at=20, window_size=10, first=20, every=10, null_reps=4)
            self.assertEqual(res3["verdict"], "STOP_RAIL")
            self.assertIn("KnobA", res3["rails"])

            # 4. Fault stops and fault acceptance allows real verdict
            run_dir4, hist4 = make_synthetic_spsa_run(
                root / "fault", iterations=20, ceiling=40, signal_knob=None, faults={"engine_a": 1, "engine_b": 0}
            )
            run4 = sr.load_run(run_dir4, cli=None, history_json=hist4)
            res4 = sr.read(run4, at=20, window_size=10, first=20, every=10, null_reps=4)
            self.assertEqual(res4["verdict"], "FAULT")
            sr.record(run_dir4, res4)
            sr.accept_faults(run_dir4, "single timeout verified benign during host backup")
            run4_after = sr.load_run(run_dir4, cli=None, history_json=hist4)
            res4_after = sr.read(run4_after, at=20, window_size=10, first=20, every=10, null_reps=4)
            self.assertEqual(res4_after["verdict"], "STOP_QUIET")

    def test_convergence_model_metrics(self):
        learning, flat_sd = model.schedule_metrics(6000, 0.00155)
        self.assertGreater(learning, 0.0)
        self.assertGreater(flat_sd, 0.0)
        rmse = model.run_quadratic(5, 200, 0.00155, 1.5, seed=1001)
        self.assertGreater(rmse, 0.0)

    def test_curvature_sweep_classification(self):
        self.assertEqual(sweep.classify_curve([1000, 1001, 1000, 999, 1000], noise_floor=1.0)["classification"], "flat")
        self.assertEqual(sweep.classify_curve([1200, 1100, 1000, 900, 800], noise_floor=0.0)["classification"], "monotone")
        self.assertEqual(sweep.classify_curve([1200, 1050, 950, 1080, 1250], noise_floor=0.0)["classification"], "curved")

        pts = sweep.sweep_values(100, 60, 180)
        self.assertEqual(pts, [(0.5, 60), (0.75, 75), (1.0, 100), (1.5, 150), (2.0, 180)])

        flat_sum = sweep.summarize_sweep([{"name": "A", "classification": "flat"}, {"name": "B", "classification": "monotone"}])
        self.assertFalse(flat_sum["recommend_spsa"])
        self.assertEqual(flat_sum["verdict"], "SKIP_SPSA_FLAT_OR_MONOTONE")

        curved_sum = sweep.summarize_sweep([{"name": "A", "classification": "flat"}, {"name": "B", "classification": "curved"}])
        self.assertTrue(curved_sum["recommend_spsa"])


if __name__ == "__main__":
    unittest.main()
