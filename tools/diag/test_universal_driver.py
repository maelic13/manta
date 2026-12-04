"""Unit tests for `tools/universal_driver.py`."""

import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import universal_driver  # noqa: E402

SAMPLE_WIN_ASM = """\t.globl\t@feat.00
@feat.00 = 0
\t.text
\t.p2align\t6
.Lstart.main:
\txorl\t%eax, %eax
\tretq
\t.section\t.rdata$.refptr.TB_LARGEST,"dr",discard,.refptr.TB_LARGEST
\t.globl\t.refptr.TB_LARGEST
.refptr.TB_LARGEST:
\t.quad\tTB_LARGEST
\t.globl\tmain
\t.def\tmain;
\t.scl\t2;
\t.type\t32;
\t.endef
main = .Lstart.main
"""

SAMPLE_ELF_ASM = """\t.text
\t.p2align\t6
start.main:
\txorl\t%eax, %eax
\tretq
\t.section\t.text.unlikely.,"ax",@progbits
\t.p2align\t6
.Lcold:
\tud2
\t.globl\tmain
\t.type\tmain,@function
.set main, start.main
"""


class UniversalDriverTests(unittest.TestCase):
    def test_rewrites_windows_and_elf_tier_asm(self):
        win_with_mem = SAMPLE_WIN_ASM.replace(
            "\txorl\t%eax, %eax\n",
            "\tcallq\tmemcpy\n\tjmp\tmemset\n\txorl\t%eax, %eax\n",
        )
        win_out, count = universal_driver.rewrite_tier_asm(win_with_mem, "pext", is_windows=True)
        self.assertEqual(count, 1)
        self.assertIn('.section .mt_pext,"xr"', win_out)
        self.assertIn(".globl\tmanta_pext_main", win_out)
        self.assertIn("manta_pext_main = .Lstart.main", win_out)
        self.assertIn(".def\tmanta_pext_main;", win_out)
        self.assertIn("\tcallq\tmanta_pext_memcpy", win_out)
        self.assertIn("\tjmp\tmanta_pext_memset", win_out)
        self.assertNotIn("\t.text\n", win_out)

        elf_with_mem = SAMPLE_ELF_ASM.replace(
            "\txorl\t%eax, %eax\n",
            "\tcallq\tmemmove@PLT\n\txorl\t%eax, %eax\n",
        )
        elf_out, elf_count = universal_driver.rewrite_tier_asm(elf_with_mem, "sse42", is_windows=False)
        self.assertEqual(elf_count, 2)
        self.assertIn('.section .mt_sse4,"ax",@progbits', elf_out)
        self.assertIn(".globl\tmanta_sse42_main", elf_out)
        self.assertIn(".set manta_sse42_main, start.main", elf_out)
        self.assertIn("\tcallq\tmanta_sse42_memmove", elf_out)
        self.assertNotIn(".text.unlikely.", elf_out)

    def test_rejects_unexpected_global_initializer_or_fathom_definition(self):
        bad_global = SAMPLE_WIN_ASM + "\t.globl\textra_symbol\nextra_symbol:\n\tretq\n"
        with self.assertRaises(RuntimeError) as ctx:
            universal_driver.rewrite_tier_asm(bad_global, "base", is_windows=True)
        self.assertIn("unexpected globals", str(ctx.exception))

        bad_init = SAMPLE_ELF_ASM + '\t.section\t.init_array,"aw",@init_array\n\t.quad\t0\n'
        with self.assertRaises(RuntimeError) as ctx:
            universal_driver.rewrite_tier_asm(bad_init, "avx2", is_windows=False)
        self.assertIn("load-time initializers", str(ctx.exception))

        bad_fathom = SAMPLE_ELF_ASM + "tb_init:\n\tretq\n"
        with self.assertRaises(RuntimeError) as ctx:
            universal_driver.rewrite_tier_asm(bad_fathom, "pext", is_windows=False)
        self.assertIn("Fathom symbols", str(ctx.exception))

    def test_allowed_shared_globals_match_only_safe_metadata_and_constants(self):
        self.assertTrue(universal_driver.is_allowed_shared_global("@feat.00"))
        self.assertTrue(universal_driver.is_allowed_shared_global(".refptr.TB_LARGEST"))
        self.assertTrue(universal_driver.is_allowed_shared_global("__real@3ff0000000000000"))
        self.assertTrue(universal_driver.is_allowed_shared_global("__xmm@0f0f0f0f"))
        self.assertFalse(universal_driver.is_allowed_shared_global("main"))
        self.assertFalse(universal_driver.is_allowed_shared_global("__real@xyz"))

    def test_parse_tier_bc_requires_all_four_tiers(self):
        parsed = universal_driver.parse_tier_bc_args(
            ["base=a.bc", "sse42=b.bc", "avx2=c.bc", "pext=d.bc"]
        )
        self.assertEqual(set(parsed.keys()), {"base", "sse42", "avx2", "pext"})
        with self.assertRaises(ValueError):
            universal_driver.parse_tier_bc_args(["base=a.bc", "pext=d.bc"])


if __name__ == "__main__":
    unittest.main()
