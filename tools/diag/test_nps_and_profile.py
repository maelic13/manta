"""Tests for A.4.3 two-step NPS tools and inline-attributing profiler region map."""

from __future__ import annotations

import hashlib
import json
import pathlib
import sys
import tempfile
import unittest

TOOLS_DIR = pathlib.Path(__file__).resolve().parents[1]
REPO_ROOT = TOOLS_DIR.parent
sys.path.insert(0, str(TOOLS_DIR))
sys.path.insert(0, str(TOOLS_DIR / "diag"))

import harness_common  # noqa: E402
import nps_build_pool  # noqa: E402
import nps_positions  # noqa: E402
import nps_read  # noqa: E402
import profile_regions  # noqa: E402


class NpsReadTests(unittest.TestCase):
    def test_frozen_200_position_cohort_matches_manifest_sha256(self):
        pos_path = TOOLS_DIR / "nps_positions_v1.jsonl"
        loaded = nps_read.game_positions(pos_path)
        self.assertEqual(len(loaded["fens"]), 200)
        self.assertEqual(loaded["nodes"], 186000)

    def test_nps_positions_band_and_draw(self):
        self.assertEqual(nps_positions.band(50), "45+")
        self.assertEqual(nps_positions.band(30), "25-44")
        self.assertEqual(nps_positions.band(15), "10-24")
        self.assertEqual(nps_positions.band(4), "0-9")
        rows = [(g, 10, f"fen-{g}", 30, 100 + g, 150000) for g in range(1, 11)]
        chosen = nps_positions.draw(rows, count=5, seed=20261123)
        self.assertEqual(len(chosen), 5)
        self.assertEqual(len({r[0] for r in chosen}), 5)

    def test_two_step_estimator_and_decision_rules(self):
        def make_record(base_nps: float, cand_nps: float, cycles: int, disturb_cycle: int | None = None):
            cyc = []
            for c in range(cycles):
                mult = 1.03 if c == disturb_cycle else 1.0
                cyc.append(
                    {
                        "cycle": c,
                        "cpu_before": 1.0,
                        "readings": {
                            "base": {str(i): [{"nps": base_nps * (1 + 0.0005 * i) * mult}] for i in range(4)},
                            "cand": {str(i): [{"nps": cand_nps * (1 + 0.0005 * i)}] for i in range(4)},
                        },
                    }
                )
            return {
                "label": "unit",
                "arms": {
                    "base": {"pool": "b", "builds": [f"b{i}" for i in range(4)], "fingerprint": 1000, "options": []},
                    "cand": {"pool": "c", "builds": [f"c{i}" for i in range(4)], "fingerprint": 1000, "options": []},
                },
                "cycles": cyc,
            }

        # Step 1 strong win (>= +0.9%) -> accepted by step 1
        est1 = nps_read.estimate(make_record(1_000_000, 1_015_000, cycles=2))
        self.assertEqual(nps_read.decide(est1, no_regression=False), "accepted by step 1")

        # Step 1 flat (<= +0.1%) -> closed NO_CHANGE
        est2 = nps_read.estimate(make_record(1_000_000, 1_000_500, cycles=2))
        self.assertEqual(nps_read.decide(est2, no_regression=False), "closed NO_CHANGE by step 1")

        # Step 1 middle -> between: run step 2
        est3 = nps_read.estimate(make_record(1_000_000, 1_006_000, cycles=2))
        self.assertIn("step 2", nps_read.decide(est3, no_regression=False))

        # Step 2 >= +0.5% with CI > 0 -> accepted
        est4 = nps_read.estimate(make_record(1_000_000, 1_006_000, cycles=6))
        self.assertEqual(nps_read.decide(est4, no_regression=False), "accepted")

        # Disturbed cycle in step 1 -> refused
        est5 = nps_read.estimate(make_record(1_000_000, 1_015_000, cycles=2, disturb_cycle=1))
        self.assertIn("disturbed", nps_read.decide(est5, no_regression=False))

    def test_pool_manifest_validation_catches_tampering(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = pathlib.Path(tmp)
            b1 = p / "pext-1.exe"
            b2 = p / "pext-2.exe"
            b1.write_bytes(b"one")
            b2.write_bytes(b"two")
            h1 = hashlib.sha256(b"one").hexdigest().upper()
            h2 = hashlib.sha256(b"two").hexdigest().upper()
            (p / "manifest-pext.txt").write_text(
                f"fingerprint : 355879\n{h1}  pext-1.exe\n{h2}  pext-2.exe\n",
                encoding="utf-8",
            )
            self.assertEqual(len(nps_read.pool(p)), 2)
            self.assertEqual(nps_read.pool_fingerprint(p), 355879)
            b2.write_bytes(b"tampered")
            with self.assertRaises(SystemExit):
                nps_read.pool(p)

    def test_parse_manta_bench_lines_handles_multi_repeat_summary(self):
        lines = [
            "run 1/2  nodes 40577257  time 18168ms  nps 2233446",
            "run 2/2  nodes 40577257  time 18169ms  nps 2233323",
            "=========================",
            "Nodes searched  : 40577257",
            "Geomean EBF     : 2.832",
            "Median nodes    : 344042",
            "Top-pos share   : 63.6%  (25814665 nodes)",
            "Nodes/second    : 2233446   (best of 2; median 2233446, min 2233323)",
        ]
        parsed = harness_common.parse_manta_bench_lines(lines, context="unit")
        self.assertEqual(parsed["nodes"], 40577257)
        self.assertEqual(parsed["nps"], 2233446)
        self.assertAlmostEqual(parsed["ebf"], 2.832)
        self.assertEqual(len(parsed["runs"]), 2)
        self.assertEqual([r["nps"] for r in parsed["runs"]], [2233446, 2233323])

    def test_nps_build_pool_validates_extra_build_args(self):
        self.assertEqual(nps_build_pool.validate_build_args([]), [])
        self.assertEqual(
            nps_build_pool.validate_build_args(["-Deval-rebuild=true"]),
            ["-Deval-rebuild=true"],
        )
        with self.assertRaises(harness_common.HarnessError):
            nps_build_pool.validate_build_args(["--release=fast"])
        with self.assertRaises(harness_common.HarnessError):
            nps_build_pool.validate_build_args(["-Deval-rebuild=true -Dtune=true"])


class ProfileRegionsTests(unittest.TestCase):
    def test_region_map_covers_every_manta_source_file(self):
        data = profile_regions.load_map()
        mapped = set(data["by_rel"].keys())
        actual: set[str] = set()
        for root_name in ("src", "third_party/fathom"):
            root = REPO_ROOT / root_name
            for path in root.rglob("*"):
                if path.is_file() and path.suffix in (".zig", ".c", ".h"):
                    actual.add(path.relative_to(REPO_ROOT).as_posix())
        missing = sorted(actual - mapped)
        self.assertEqual(missing, [], f"Engine files missing from tools/diag/profile_regions.json: {missing}")

    def test_inline_attribution_and_refusals(self):
        regions = profile_regions.load_map()
        samples = {
            "schema": "manta-profile-samples-v1",
            "label": "test",
            "cohort": "bench 13 x1",
            "sha256": "0" * 64,
            "image_base": "0x140000000",
            "outside_module": 2,
            "in_module": {"0x1000": 60, "0x2000": 40},
        }
        chains = {
            0x140001000: [
                ("std.mem.copy", "C:/zig/lib/std/mem.zig"),
                ("eval.hce.evaluate", "D:/code/manta/src/eval/hce.zig"),
                ("search.baseline.alphabeta", "D:/code/manta/src/search/baseline.zig"),
            ],
            0x140002000: [
                ("chess.movegen.generate", "D:/code/manta/src/chess/movegen.zig"),
                ("search.baseline.alphabeta", "D:/code/manta/src/search/baseline.zig"),
            ],
        }
        report = profile_regions.analyse(samples, chains, regions)
        self.assertEqual(report["regions"]["eval"]["samples"], 60)
        self.assertEqual(report["regions"]["movegen"]["samples"], 40)
        self.assertAlmostEqual(report["regions"]["search"]["inline_inclusive"], 100 / 102, places=4)

        # No inline chains -> refused
        flat_chains = {
            0x140001000: [("eval.hce.evaluate", "D:/code/manta/src/eval/hce.zig")],
            0x140002000: [("chess.movegen.generate", "D:/code/manta/src/chess/movegen.zig")],
        }
        with self.assertRaisesRegex(profile_regions.ProfileRefused, "inline chain"):
            profile_regions.analyse(samples, flat_chains, regions)


if __name__ == "__main__":
    unittest.main()
