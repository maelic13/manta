import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import check_universal


class CheckUniversalTests(unittest.TestCase):
    def test_parses_release_and_dev_startup_banners_and_nodes(self):
        out_rel = (
            "Manta 1.3.0 by Miloslav Macurek (pext, release, pgo)\n"
            "Nodes searched  : 355879\n"
            "Nodes/second    : 2100000\n"
        )
        self.assertEqual(check_universal.parse_banner_and_nodes(out_rel), ("pext", "355879"))

        out_dev = (
            "Manta dev-20261204-48249df1 by Miloslav Macurek (sse42, release)\n"
            "Nodes searched  : 40577257\n"
        )
        self.assertEqual(check_universal.parse_banner_and_nodes(out_dev), ("sse42", "40577257"))

    def test_refusal_output_has_no_banner(self):
        refusal = (
            "info string MANTA_ISA=pext forces a tier this CPU cannot run; it runs up to sse42\n"
            "MANTA_ISA=pext forces a tier this CPU cannot run; it runs up to sse42\n"
        )
        self.assertEqual(check_universal.parse_banner_and_nodes(refusal), (None, None))

    def test_find_sde_launcher_discovers_dir_and_file(self):
        with tempfile.TemporaryDirectory() as td:
            d = pathlib.Path(td)
            launcher = d / "sde64"
            launcher.write_text("#!/bin/sh\n", encoding="utf-8")
            self.assertEqual(check_universal.find_sde_launcher(d), launcher)
            self.assertEqual(check_universal.find_sde_launcher(launcher), launcher)
        with tempfile.TemporaryDirectory() as td:
            with self.assertRaises(FileNotFoundError):
                check_universal.find_sde_launcher(pathlib.Path(td))


if __name__ == "__main__":
    unittest.main()
