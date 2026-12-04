#!/usr/bin/env python3
"""Unit tests for tools/diag/check_arch.py."""
from __future__ import annotations

import pathlib
import sys
import unittest

DIAG_DIR = pathlib.Path(__file__).resolve().parent
if str(DIAG_DIR) not in sys.path:
    sys.path.insert(0, str(DIAG_DIR))

import check_arch

REPO_ROOT = DIAG_DIR.parents[1]


class CheckArchTests(unittest.TestCase):
    def test_live_repository_passes(self) -> None:
        errors, checked = check_arch.check_arch(REPO_ROOT)
        self.assertEqual(errors, [])
        self.assertGreater(checked, 20)

    def test_inward_layer_io_and_outward_imports_fail(self) -> None:
        self.assertTrue(
            check_arch.check_source_file(
                "chess/board.zig",
                'const e = @import("../eval/hce.zig");\n',
            )
        )
        self.assertTrue(
            check_arch.check_source_file(
                "eval/hce.zig",
                'const s = @import("../search/baseline.zig");\n',
            )
        )
        self.assertTrue(
            check_arch.check_source_file(
                "search/tt.zig",
                'const out = std.Io.File.stdout();\n',
            )
        )
        self.assertTrue(
            check_arch.check_source_file(
                "engine/runtime.zig",
                'const u = @import("../uci/session.zig");\n',
            )
        )

    def test_uci_and_facade_boundaries(self) -> None:
        self.assertEqual(
            check_arch.check_source_file(
                "uci/session.zig",
                'const manta = @import("manta");\nconst p = @import("protocol.zig");\n',
            ),
            [],
        )
        self.assertTrue(
            check_arch.check_source_file(
                "uci/session.zig",
                'const b = @import("../chess/position.zig");\n',
            )
        )
        self.assertTrue(
            check_arch.check_source_file(
                "manta.zig",
                'pub const uci = @import("uci/session.zig");\n',
            )
        )

    def test_comments_do_not_trigger_false_positives(self) -> None:
        self.assertEqual(
            check_arch.check_source_file(
                "chess/types.zig",
                '// Never call std.Io.File.stdout() or @import("../uci/session.zig")\n',
            ),
            [],
        )


if __name__ == "__main__":
    unittest.main()
