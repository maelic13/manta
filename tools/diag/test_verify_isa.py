import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import verify_isa

BASE_DISASM = """
0000000140001000 <main>:
   140001000: 48 89 f8                      movq %rdi, %rax
   140001003: f3 48 0f bc c7                tzcntq %rdi, %rax
   140001008: c3                            retq
"""

SSE42_DISASM = """
0000000140001000 <eval>:
   140001000: f3 48 0f b8 c7                popcntq %rdi, %rax
   140001005: 66 0f 38 00 c1                pshufb %xmm1, %xmm0
   14000100a: f2 48 0f 38 f1 c7             crc32q %rdi, %rax
   140001010: c3                            retq
"""

AVX2_DISASM = """
0000000140001000 <eval>:
   140001000: f3 48 0f b8 c7                popcntq %rdi, %rax
   140001005: f3 48 0f bd c7                lzcntq %rdi, %rax
   14000100a: c4 e2 f0 f3 c8                blsrq %rax, %rcx
   14000100f: c4 e2 e3 f7 c0                shrxq %rcx, %rax, %rax
   140001014: c5 fd fe c1                   vpaddd %ymm1, %ymm0, %ymm0
   140001018: c3                            retq
"""

PEXT_DISASM = AVX2_DISASM + """
0000000140001040 <attacks>:
   140001040: c4 e2 c2 f5 c6                pextq %rsi, %rdi, %rax
   140001045: c3                            retq
"""

AVX512_DISASM = PEXT_DISASM + """
0000000140001080 <vec512>:
   140001080: 62 f1 7d 48 fe c1             vpaddd %zmm1, %zmm0, %zmm0
   140001086: c5 f8 93 c1                   kmovw %k1, %eax
   14000108a: c3                            retq
"""

GNU_OBJDUMP_DISASM = """
0000000000401000 <main>:
  401000:\tf3 48 0f b8 c7       \tpopcnt %rdi,%rax
  401005:\tc3                   \tret    # <sym_with_zmm0_and_k1_in_name>
"""

ARM64_CLEAN = """
0000000000401000 <main>:
  401000:\tf8a86800 \tprfm\tpldl1keep, [x0, x8]
  401004:\td65f03c0 \tret
"""

ARM64_FORBIDDEN = """
0000000000401000 <bad>:
  401000:\t4e829420 \tsdot\tv0.4s, v1.16b, v2.16b
  401004:\t2598e3e0 \tptrue\tp0.d
  401008:\t4e284820 \taese\tv0.16b, v1.16b
  40100c:\t5e020020 \tsha1c\tq0, s1, v2.4s
  401010:\td65f03c0 \tret
"""


class VerifyX86TierTests(unittest.TestCase):
    def test_clean_tiers_pass_their_own_contracts(self):
        for tier, disasm in (
            ("base", BASE_DISASM),
            ("sse42", SSE42_DISASM),
            ("avx2", AVX2_DISASM),
            ("pext", PEXT_DISASM),
            ("avx512", AVX512_DISASM),
        ):
            with self.subTest(tier=tier):
                _, errors, _ = verify_isa.verify_x86(tier, disasm)
                self.assertEqual(errors, [])

    def test_base_rejects_popcnt_sse42_bmi_and_avx(self):
        for disasm, fam in (
            (SSE42_DISASM, "popcnt"),
            (SSE42_DISASM, "ssse3"),
            (SSE42_DISASM, "sse4.2"),
            (AVX2_DISASM, "avx"),
            (AVX2_DISASM, "bmi1"),
            (PEXT_DISASM, "pext"),
        ):
            _, errors, _ = verify_isa.verify_x86("base", disasm)
            self.assertTrue(any(f"forbidden `{fam}`" in e for e in errors), (fam, errors))

    def test_sse42_requires_popcnt_and_rejects_avx_and_bmi(self):
        _, errors, _ = verify_isa.verify_x86("sse42", BASE_DISASM)
        self.assertTrue(any("no required `popcnt`" in e for e in errors), errors)

        _, errors, _ = verify_isa.verify_x86("sse42", AVX2_DISASM)
        for fam in ("lzcnt", "bmi1", "bmi2_other", "avx"):
            self.assertTrue(any(f"forbidden `{fam}`" in e for e in errors), (fam, errors))

    def test_avx2_allows_bmi_non_pext_but_rejects_pext_pdep_and_avx512(self):
        _, errors, _ = verify_isa.verify_x86("avx2", PEXT_DISASM)
        self.assertTrue(any("forbidden `pext`" in e for e in errors), errors)

        pdep = AVX2_DISASM + "   140001050: c4 e2 c3 f5 c6  pdepq %rsi, %rdi, %rax\n"
        _, errors, _ = verify_isa.verify_x86("avx2", pdep)
        self.assertTrue(any("forbidden `pdep`" in e for e in errors), errors)

        _, errors, _ = verify_isa.verify_x86("avx2", AVX512_DISASM)
        self.assertTrue(any("forbidden `avx512`" in e for e in errors), errors)

    def test_pext_requires_pext_and_rejects_avx512(self):
        _, errors, _ = verify_isa.verify_x86("pext", AVX2_DISASM)
        self.assertTrue(any("no required `pext`" in e for e in errors), errors)

        _, errors, _ = verify_isa.verify_x86("pext", AVX512_DISASM)
        self.assertTrue(any("forbidden `avx512`" in e for e in errors), errors)

    def test_avx512_requires_avx512(self):
        _, errors, _ = verify_isa.verify_x86("avx512", PEXT_DISASM)
        self.assertTrue(any("no required `avx512`" in e for e in errors), errors)

    def test_gnu_objdump_and_comment_annotations_do_not_false_positive(self):
        observed, errors, _ = verify_isa.verify_x86("sse42", GNU_OBJDUMP_DISASM)
        self.assertEqual(errors, [])
        self.assertEqual(observed["popcnt"], 1)
        self.assertEqual(observed["avx512"], 0)


class VerifyArm64Tests(unittest.TestCase):
    def test_clean_arm64_passes_with_or_without_prfm(self):
        observed, errors, _, _ = verify_isa.verify_arm64(ARM64_CLEAN)
        self.assertEqual(errors, [])
        self.assertEqual(observed["prfm"], 1)

        no_prfm = "0000000000401000 <main>:\n  401000:\td65f03c0 \tret\n"
        _, errors, _, _ = verify_isa.verify_arm64(no_prfm, require_prefetch=False)
        self.assertEqual(errors, [])
        _, errors, _, _ = verify_isa.verify_arm64(no_prfm, require_prefetch=True)
        self.assertTrue(any("no `prfm`" in e for e in errors))

    def test_arm64_rejects_forbidden_extensions(self):
        _, errors, _, offending = verify_isa.verify_arm64(ARM64_FORBIDDEN)
        for fam in ("sve", "dotprod", "aes", "sha"):
            self.assertTrue(any(f"forbidden `{fam}`" in e for e in errors), (fam, errors))
        self.assertEqual(len(offending), 4)

    def test_arm64_runtime_gated_helper_is_allowed(self):
        gated = (
            "0000000140001000 <_ZNK9libunwind15Registers_arm6411getRegisterEi>:\n"
            "   140001000: 04e0e3e0 \tcntd\tx0\n"
            "   140001004: d65f03c0 \tret\n"
        )
        _, errors, allowed, offending = verify_isa.verify_arm64(gated)
        self.assertEqual(errors, [])
        self.assertEqual(len(allowed), 1)
        self.assertEqual(offending, [])


if __name__ == "__main__":
    unittest.main()
