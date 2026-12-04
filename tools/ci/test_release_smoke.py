import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import release_smoke


class ReleaseSmokeIdentityTests(unittest.TestCase):
    def test_release_version_requires_exact_id_name_and_banner(self):
        seen = [
            "Manta 1.3.0 by Miloslav Macurek (x86-64, portable)",
            "id name Manta 1.3.0",
            "id author Miloslav Macurek",
            "uciok",
        ]
        self.assertEqual(release_smoke.validate_identity(seen, "1.3.0"), "1.3.0")

    def test_release_rejects_tier_in_id_name(self):
        seen = [
            "Manta 1.3.0 by Miloslav Macurek (x86-64, portable)",
            "id name Manta 1.3.0 (x86-64, portable)",
            "uciok",
        ]
        with self.assertRaises(RuntimeError):
            release_smoke.validate_identity(seen, "1.3.0")

    def test_dev_version_accepts_clean_commit_id_name_and_banner(self):
        seen = [
            "Manta dev-20261204-2b7066a9 by Miloslav Macurek (x86-64, portable)",
            "id name Manta dev-20261204-2b7066a9",
            "id author Miloslav Macurek",
            "uciok",
        ]
        self.assertEqual(
            release_smoke.validate_identity(seen, "1.3.0-dev"),
            "dev-20261204-2b7066a9",
        )

    def test_dev_version_rejects_dirty_or_tier_suffix(self):
        for bad_id in (
            "id name Manta dev-20261204-m-2b7066a9",
            "id name Manta 1.3.0-dev",
            "id name Manta dev-20261204-2b7066a9 pext",
        ):
            with self.subTest(bad_id=bad_id):
                seen = [
                    "Manta dev-20261204-2b7066a9 by Miloslav Macurek (x86-64, portable)",
                    bad_id,
                    "uciok",
                ]
                with self.assertRaises(RuntimeError):
                    release_smoke.validate_identity(seen, "1.3.0-dev")

    def test_missing_banner_parentheses_rejected(self):
        seen = [
            "Manta 1.3.0 by Miloslav Macurek",
            "id name Manta 1.3.0",
            "uciok",
        ]
        with self.assertRaises(RuntimeError):
            release_smoke.validate_identity(seen, "1.3.0")


if __name__ == "__main__":
    unittest.main()
