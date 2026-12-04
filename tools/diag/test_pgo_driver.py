"""Unit tests for `tools/pgo_driver.py`."""

import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import pgo_driver  # noqa: E402


class PgoDriverTests(unittest.TestCase):
    def test_zig_cpu_mapping_covers_all_supported_tiers(self):
        self.assertEqual(pgo_driver.zig_cpu_for_tier("base", "x86_64"), "x86_64")
        self.assertEqual(pgo_driver.zig_cpu_for_tier("sse42", "x86_64"), "x86_64_v2")
        self.assertEqual(pgo_driver.zig_cpu_for_tier("avx2", "x86_64"), "x86_64_v3")
        self.assertEqual(pgo_driver.zig_cpu_for_tier("pext", "x86_64"), "x86_64_v3")
        self.assertEqual(pgo_driver.zig_cpu_for_tier("avx512", "x86_64"), "x86_64_v4")
        self.assertEqual(pgo_driver.zig_cpu_for_tier("native", "x86_64"), "native")
        self.assertEqual(pgo_driver.zig_cpu_for_tier("arm64", "aarch64"), "baseline")
        with self.assertRaises(ValueError):
            pgo_driver.zig_cpu_for_tier("arm64", "x86_64")
        with self.assertRaises(ValueError):
            pgo_driver.zig_cpu_for_tier("unknown", "x86_64")

    def test_clang_arch_flags_match_x86_and_arm_tiers(self):
        self.assertEqual(
            pgo_driver.clang_arch_flags("pext", "x86_64"),
            ["-march=x86-64-v3", "-fomit-frame-pointer"],
        )
        self.assertEqual(
            pgo_driver.clang_arch_flags("avx512", "x86_64"),
            ["-march=x86-64-v4", "-fomit-frame-pointer"],
        )
        self.assertEqual(pgo_driver.clang_arch_flags("arm64", "aarch64"), ["-march=armv8-a"])
        self.assertEqual(pgo_driver.clang_arch_flags("native", "aarch64"), ["-mcpu=native"])
        with self.assertRaises(ValueError):
            pgo_driver.clang_arch_flags("pext", "aarch64")

    def test_linux_link_flags_include_pthread_and_math(self):
        self.assertEqual(pgo_driver.link_extra_flags("linux"), ["-lpthread", "-lm"])
        self.assertEqual(pgo_driver.link_extra_flags("linux", static=True), ["-static", "-lpthread", "-lm"])
        self.assertEqual(pgo_driver.link_extra_flags("windows", static=True), [])
        self.assertEqual(pgo_driver.link_extra_flags("macos", static=False), [])

    def test_profile_link_flags_force_runtime_symbol_on_linux(self):
        lib = "/usr/lib/llvm-22/lib/clang/22/lib/linux/libclang_rt.profile-x86_64.a"
        self.assertEqual(
            pgo_driver.profile_link_flags("linux", lib),
            ["-Wl,-u,__llvm_profile_runtime", lib],
        )
        self.assertEqual(pgo_driver.profile_link_flags("windows", lib), [lib])
        self.assertEqual(pgo_driver.profile_link_flags("macos", lib), [lib])


if __name__ == "__main__":
    unittest.main()
