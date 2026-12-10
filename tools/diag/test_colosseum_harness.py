"""Tests for tools/harness_common.py, tools/colosseum.py, and Colosseum TOML profiles."""

from __future__ import annotations

import json
import pathlib
import sys
import tempfile
import tomllib
import unittest

TOOLS_DIR = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS_DIR))

import colosseum  # noqa: E402
import harness_common as hc  # noqa: E402


class HarnessCommonTests(unittest.TestCase):
    def test_zero_adjudication_profile_is_natural_v1(self):
        prof = hc.game_end_profile()
        self.assertEqual(prof["name"], "natural-v1")
        self.assertFalse(prof["adjudicated"])
        self.assertEqual(hc.game_end_args(), [])

    def test_build_contract_extracts_tier_and_pgo(self):
        self.assertEqual(hc.build_contract("pext-pgo"), "pext-pgo")
        self.assertEqual(hc.build_contract("pext-pgo-tune"), "pext-pgo")
        self.assertEqual(hc.build_contract("pext-pgo-eval-rebuild"), "pext-pgo")
        self.assertEqual(hc.build_contract("sse42"), "sse42")
        with self.assertRaises(hc.HarnessError):
            hc.build_contract("unknown-flavor")

    def test_provenance_refuses_dirty_and_wrong_kind_and_hash_mismatch(self):
        with tempfile.TemporaryDirectory() as tmp:
            exe = pathlib.Path(tmp) / "manta-test.exe"
            exe.write_bytes(b"binary-v1")
            sha = hc.file_sha256(exe)
            sidecar = exe.with_suffix(".json")
            base_manifest = {
                "engine": exe.name,
                "binary_sha256": sha,
                "flavor": "pext-pgo",
                "tune": False,
                "git_sha": "abcdef1234567890",
                "git_dirty": False,
                "zig": "0.17.1",
                "verification": "bench",
                "bench_nodes": 355879,
            }
            sidecar.write_text(json.dumps(base_manifest), encoding="utf-8")
            m = hc.assert_engine_provenance(exe, "cand", kind="gate", expect_revision="abcdef")
            self.assertEqual(m["bench_nodes"], 355879)

            # Wrong revision refused
            with self.assertRaisesRegex(hc.HarnessError, "WRONG REVISION"):
                hc.assert_engine_provenance(exe, "cand", kind="gate", expect_revision="deadbeef")

            # Dirty tree refused unless waived
            dirty = dict(base_manifest, git_dirty=True)
            sidecar.write_text(json.dumps(dirty), encoding="utf-8")
            with self.assertRaisesRegex(hc.HarnessError, "DIRTY TREE"):
                hc.assert_engine_provenance(exe, "cand", kind="gate")
            hc.assert_engine_provenance(exe, "cand", kind="gate", allow_dirty_tree=True)

            # Tune build refused for gate
            tune_m = dict(base_manifest, flavor="pext-pgo-tune", tune=True)
            sidecar.write_text(json.dumps(tune_m), encoding="utf-8")
            with self.assertRaisesRegex(hc.HarnessError, "tune build"):
                hc.assert_engine_provenance(exe, "cand", kind="gate")
            hc.assert_engine_provenance(exe, "cand", kind="tune")

            # Hash mismatch refused
            exe.write_bytes(b"binary-v2-mutated")
            with self.assertRaisesRegex(hc.HarnessError, "PROVENANCE MISMATCH"):
                hc.assert_engine_provenance(exe, "cand", kind="tune")

    def test_arm_equality_catches_compiler_and_flavor_drift(self):
        m_a = {"flavor": "pext-pgo", "zig": "0.17.1"}
        m_b = {"flavor": "pext-pgo", "zig": "0.17.1"}
        hc.assert_engine_arm_equality({"A": m_a, "B": m_b}, "A", "B", quiet=True)

        with self.assertRaisesRegex(hc.HarnessError, "COMPILER MISMATCH"):
            hc.assert_engine_arm_equality({"A": m_a, "B": {"flavor": "pext-pgo", "zig": "0.17.0"}}, "A", "B", quiet=True)

        with self.assertRaisesRegex(hc.HarnessError, "BUILD FLAVOR MISMATCH"):
            hc.assert_engine_arm_equality({"A": m_a, "B": {"flavor": "sse42-pgo", "zig": "0.17.1"}}, "A", "B", quiet=True)

    def test_uci_option_parsing_and_tune_surface_validation(self):
        uci_text = (
            "id name Manta dev-20261204-abcdef12\n"
            "option name Hash type spin default 16 min 1 max 4096\n"
            "option name Threads type spin default 1 min 1 max 64\n"
            "option name LmrBase type spin default 75 min 20 max 200\n"
            "uciok\n"
        )
        opts = hc.parse_uci_options(uci_text)
        hc.assert_advertised_options(opts, ["Hash=64", "Threads=1"], "A")
        with self.assertRaisesRegex(hc.HarnessError, "does not advertise"):
            hc.assert_advertised_options(opts, ["NonExistent=1"], "A")

        surface = {"LmrBase": {"value": 75, "min_value": 20, "max_value": 200, "step": 5}}
        tuned = hc.assert_tune_surface(opts, surface, iterations=6000, label="manta", rule7c=True)
        self.assertEqual(tuned, ["LmrBase"])

        # Dead step at horizon refused
        dead = {"LmrBase": {"value": 75, "min_value": 20, "max_value": 200, "step": 0.5}}
        with self.assertRaisesRegex(hc.HarnessError, "rounds to zero"):
            hc.assert_tune_surface(opts, dead, iterations=6000, label="manta", rule7c=True)

    def test_colosseum_exit_codes_and_fault_checks(self):
        self.assertEqual(hc.resolve_colosseum_exit("sprt", 0).verdict, "H1 accepted")
        self.assertEqual(hc.resolve_colosseum_exit("sprt", 1).verdict, "H0 accepted")
        self.assertEqual(hc.resolve_colosseum_exit("sprt", 4).verdict, "cap reached, inconclusive")
        self.assertEqual(hc.resolve_colosseum_exit("sprt", 5).kind, "invalid")
        self.assertEqual(hc.resolve_colosseum_exit("sprt", 6).kind, "cancelled")

        clean_status = {
            "durable": {
                "checkpoint": {
                    "faults": {"engine_a": 1, "engine_b": 0, "time_losses_a": 1, "time_losses_b": 0, "infrastructure": 0}
                }
            }
        }
        # 1/1000 = 0.1% <= 0.5% passes
        hc.assert_colosseum_run_faults(clean_status, scored_games=1000, time_loss_rate_ceiling=0.5)
        # 1/100 = 1.0% > 0.5% fails
        with self.assertRaisesRegex(hc.HarnessError, "Time-loss rate"):
            hc.assert_colosseum_run_faults(clean_status, scored_games=100, time_loss_rate_ceiling=0.5)
        # Crash (non-time engine fault) always fails
        crash_status = {
            "durable": {
                "checkpoint": {
                    "faults": {"engine_a": 1, "engine_b": 0, "time_losses_a": 0, "time_losses_b": 0, "infrastructure": 0}
                }
            }
        }
        with self.assertRaisesRegex(hc.HarnessError, "non-time engine fault"):
            hc.assert_colosseum_run_faults(crash_status, scored_games=10000, time_loss_rate_ceiling=0.5)


class ColosseumDriverTests(unittest.TestCase):
    def test_committed_toml_profiles_parse_and_have_no_adjudication(self):
        col_dir = TOOLS_DIR / "colosseum"
        pin = hc.load_colosseum_pin(col_dir / "colosseum.pin.json")
        self.assertEqual(pin["version"], "colosseum-cli 0.5.0")
        for toml_path in sorted(col_dir.glob("*.toml")):
            data = tomllib.loads(toml_path.read_text(encoding="utf-8"))
            opts = data.get("options", {})
            for banned in ("resign", "draw", "max-moves", "resign-movecount", "draw-movenumber"):
                self.assertNotIn(banned, opts, f"{toml_path.name} must not set adjudication option {banned}")

    def test_mode_ignored_arguments_are_refused(self):
        parser = colosseum.build_parser()
        args = parser.parse_args(
            ["--mode", "sprt", "--engine-a", "a.exe", "--engine-b", "b.exe", "--max-pairs", "100", "--games", "50", "--dir", "d"]
        )
        with self.assertRaisesRegex(hc.HarnessError, "ignores: games"):
            colosseum.check_mode_arguments(args)

        args_spsa = parser.parse_args(
            [
                "--mode", "spsa",
                "--engine", "t.exe",
                "--config-group", "g",
                "--ceiling", "6000",
                "--first-checkpoint", "100",
                "--dir", "d",
            ]
        )
        with self.assertRaisesRegex(hc.HarnessError, "Rule 7c production shape"):
            colosseum.check_mode_arguments(args_spsa)

    def test_policy_validator_catches_adjudication_and_cpu0(self):
        parser = colosseum.build_parser()
        args = parser.parse_args(
            ["--mode", "sprt", "--engine-a", "a.exe", "--engine-b", "b.exe", "--max-pairs", "100", "--seed", "7", "--dir", "d"]
        )
        cfg = colosseum.check_mode_arguments(args)
        book = hc.DEFAULT_BOOK.resolve()
        dry = {
            "command": "sprt",
            "resolved_configuration": {
                "adjudication": {"draw": {"move_number": 40}, "resign": None, "max_moves": None},
                "engine_a_time_control": {"control": {"Increment": {"base_ms": 3000, "inc_ms": 30}}, "margin_ms": 20},
                "engine_b_time_control": {"control": {"Increment": {"base_ms": 3000, "inc_ms": 30}}, "margin_ms": 20},
                "engine_a": {"options": {"Hash": {"value": "64"}, "Threads": {"value": "1"}}},
                "engine_b": {"options": {"Hash": {"value": "64"}, "Threads": {"value": "1"}}},
                "openings": {"path": str(book), "order": "Random", "wrap": False},
                "execution": {
                    "concurrency": 14,
                    "allocation": {"cores_per_game": 1},
                    "placement_policy": {"mode": "auto", "headroom_physical_cores": 1},
                    "slots": [{"engine_a": {"allocation": {"cpus": [{"number": 0}]}}}],
                },
                "engine_processes": "per-slot",
                "master_seed": 7,
                "design": {"parameters": {"model": "normalized"}, "max_pairs": 100},
            },
        }
        violations, _, _ = colosseum.validate_resolved_policy(
            dry, args=args, cfg=cfg, book=book, seed=7, expected_concurrency=14, game_cpus=[2, 4, 6]
        )
        joined = "\n".join(violations)
        self.assertIn("adjudication.draw is set", joined)
        self.assertIn("CPU 0 is reserved", joined)


if __name__ == "__main__":
    unittest.main()
