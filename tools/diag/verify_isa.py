#!/usr/bin/env python3
"""Verify Manta executable CPU-tier ISA contracts from disassembly.

Supported single-tier contracts:
  - base:   x86-64 SSE2 baseline; forbids POPCNT, SSSE3, SSE4.1, SSE4.2,
            LZCNT, BMI1, BMI2 (including PEXT/PDEP), AVX/VEX, AVX-512/EVEX.
  - sse42:  x86-64-v2; requires POPCNT; forbids LZCNT, BMI1, BMI2, AVX, AVX-512.
  - avx2:   x86-64-v3 minus PEXT/PDEP (safe on slow-PEXT AMD Zen 1/2 & Excavator);
            requires POPCNT and AVX2 (YMM/VEX); forbids PEXT, PDEP, and AVX-512.
  - pext:   x86-64-v3 + fast BMI2 PEXT; requires POPCNT, PEXT, LZCNT, BMI1, AVX2;
            forbids AVX-512.
  - avx512: x86-64-v4 + fast BMI2 PEXT; requires POPCNT, PEXT, and AVX-512.
  - arm64:  baseline ARMv8-A with NEON; forbids SVE, dotprod, AES, and SHA
            outside explicit runtime-gated library helpers.
"""

from __future__ import annotations

import argparse
import glob
import os
import re
import shutil
import subprocess
import sys
from collections import Counter
from pathlib import Path

# x86 objdump prints bytes in hex pairs; AArch64 prints one 32-bit word.
INSTRUCTION = re.compile(
    r"^\s*([0-9a-f]+):\s+(?:(?:[0-9a-f]{2}\s+)+|[0-9a-f]{8}\s+)([a-z][a-z0-9.]*)\b(.*)$",
    re.IGNORECASE,
)
SYMBOL = re.compile(r"^([0-9a-f]+)\s+<(.+)>:\s*$", re.IGNORECASE)
SECTION_HDR = re.compile(r"^Disassembly of section\s+([^:\s]+):\s*$")

UNIVERSAL_SECTION_MAP: dict[str, str] = {
    ".mt_base": "base",
    ".mt_sse4": "sse42",
    ".mt_avx2": "avx2",
    ".mt_pext": "pext",
}
UNIVERSAL_REGIONS: tuple[str, ...] = ("shared", "base", "sse42", "avx2", "pext")
FATHOM_FUNCTIONS: frozenset[str] = frozenset({
    "tb_init",
    "tb_free",
    "tb_probe_wdl_impl",
    "tb_probe_root_impl",
})
COLD_FRAGMENT = re.compile(r"\.cold(?:\.\d+)?$")
ALIGNMENT = 64
ALIGNED_SHARE = 0.95

# Strip objdump trailing comments (`# ...`) and symbol annotations (`<...>`)
# before inspecting operands for register widths (ymm/zmm/k-masks).
COMMENT_RE = re.compile(r"(?:#|//).*$")
SYM_ANNOT_RE = re.compile(r"<[^>]*>")
YMM_REG_RE = re.compile(r"(?<![a-z0-9_])%?ymm\d+\b", re.IGNORECASE)
ZMM_REG_RE = re.compile(r"(?<![a-z0-9_])%?zmm\d+\b", re.IGNORECASE)
EVEX_KMASK_RE = re.compile(r"(?:\{k[1-7]\}|(?<![a-z0-9_])%?k[0-7]\b)", re.IGNORECASE)

# Baseline ARMv8-A + NEON forbids optional extensions not guaranteed everywhere.
ARM64_FORBIDDEN: dict[str, re.Pattern[str]] = {
    "sve": re.compile(
        r"^(?:ptrues?|whilel[eost]|ptest|cnt[bhwd]|inc[bhwd]|dec[bhwd]|ld1[bhwd]|st1[bhwd]|ld1r[bhwd])$"
    ),
    "dotprod": re.compile(r"^(?:[su]dot|usdot|sudot)$"),
    "aes": re.compile(r"^aes(?:e|d|mc|imc)$"),
    "sha": re.compile(r"^sha(?:1[chmp]|1su[01]|256h2?|256su[01]|512h2?|512su[01])$"),
}

# Library helpers whose extension instructions execute only behind a runtime check.
ARM64_RUNTIME_GATED: frozenset[str] = frozenset({
    "_ZNK9libunwind15Registers_arm6411getRegisterEi",
})

# x86-64 instruction families above the SSE2 baseline.
# Note: `tzcnt` (`f3 0f bc`) is allowed on `base` because CPUs without BMI1
# execute it as `bsf` with identical behavior for non-zero inputs.
X86_FAMILIES: dict[str, re.Pattern[str]] = {
    "popcnt": re.compile(r"^popcnt[qlw]?$"),
    "ssse3": re.compile(
        r"^(?:pshufb|palignr|ph(?:add|sub)(?:w|d|sw)|pabs[bwd]|psign[bwd]|pmaddubsw|pmulhrsw)$"
    ),
    "sse4.1": re.compile(
        r"^(?:blendv?p[sd]|pblend(?:w|vb)|dpp[sd]|(?:insert|extract)ps|pextr[bdq]|pinsr[bdq]"
        r"|pm(?:ax|in)(?:sb|sd|ud|uw)|pmov[sz]x(?:bw|bd|bq|wd|wq|dq)|pmul(?:dq|ld)|ptest"
        r"|round[ps][sd]|mpsadbw|packusdw|pcmpeqq|phminposuw|movntdqa)$"
    ),
    "sse4.2": re.compile(r"^(?:pcmpgtq|pcmp[ei]str[im]|crc32[bwlq]?)$"),
    "lzcnt": re.compile(r"^lzcnt[qlw]?$"),
    "bmi1": re.compile(r"^(?:andn|bextr|blsi|blsmsk|blsr)[qlw]?$"),
    "bmi2_other": re.compile(r"^(?:bzhi|mulx|rorx|sarx|shlx|shrx)[qlw]?$"),
    "pext": re.compile(r"^pext[qlwd]?$"),
    "pdep": re.compile(r"^pdep[qlwd]?$"),
    # Every VEX or EVEX mnemonic starts with `v` (excluding `verr`/`verw`).
    "avx": re.compile(r"^v(?!err$|erw$)[a-z0-9]+$"),
    # AVX-512 opmask instructions (`kmov*`, `kand*`, `kor*`, `kxor*`, `knot*`, `ktest*`, `kshift*`).
    "avx512_k": re.compile(r"^k(?:mov|add|andn?|or|xnor|xor|not|ortest|test|shift[lr]|unpck)[bwdq]$"),
}

TIER_FORBIDDEN: dict[str, tuple[str, ...]] = {
    "base": (
        "popcnt",
        "ssse3",
        "sse4.1",
        "sse4.2",
        "lzcnt",
        "bmi1",
        "bmi2_other",
        "pext",
        "pdep",
        "avx",
        "avx512",
    ),
    "sse42": ("lzcnt", "bmi1", "bmi2_other", "pext", "pdep", "avx", "avx512"),
    "avx2": ("pext", "pdep", "avx512"),
    "pext": ("avx512",),
    "avx512": (),
}

TIER_REQUIRED: dict[str, tuple[str, ...]] = {
    "base": (),
    "sse42": ("popcnt",),
    "avx2": ("popcnt", "ymm"),
    "pext": ("popcnt", "pext", "lzcnt", "bmi1", "ymm"),
    "avx512": ("popcnt", "pext", "avx512"),
}


def find_objdump(explicit: str | None = None) -> str | None:
    if explicit:
        return explicit
    found = shutil.which("llvm-objdump")
    if found:
        return found
    if os.name == "nt":
        candidates = [
            r"C:\Program Files\LLVM\bin\llvm-objdump.exe",
            r"C:\msys64\clang64\bin\llvm-objdump.exe",
            r"C:\msys64\clangarm64\bin\llvm-objdump.exe",
            r"C:\Program Files\Microsoft Visual Studio\*\*\VC\Tools\Llvm\*\bin\llvm-objdump.exe",
            r"C:\Program Files\Microsoft Visual Studio\*\*\VC\Tools\Llvm\bin\llvm-objdump.exe",
        ]
        for pattern in candidates:
            for hit in sorted(glob.glob(pattern)):
                if Path(hit).is_file():
                    return hit
    return shutil.which("objdump")


def disassemble(objdump: str, path: Path) -> str:
    result = subprocess.run([objdump, "-d", str(path)], check=False, capture_output=True, text=True)
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or f"{objdump} exited {result.returncode}")
    return result.stdout


def clean_operands(operands: str) -> str:
    text = COMMENT_RE.sub("", operands)
    return SYM_ANNOT_RE.sub("", text)


def parse_instructions(text: str) -> list[tuple[str, str, str, str]]:
    """Return `(symbol, mnemonic, cleaned_operands, raw_line)` for each instruction."""
    symbol = ""
    out: list[tuple[str, str, str, str]] = []
    for line in text.splitlines():
        sym = SYMBOL.match(line)
        if sym:
            symbol = sym.group(2)
            continue
        inst = INSTRUCTION.match(line)
        if inst:
            mnem = inst.group(2).lower()
            ops = clean_operands(inst.group(3))
            out.append((symbol, mnem, ops, line.strip()))
    return out


def verify_universal(text: str) -> tuple[dict[str, dict[str, int]], list[str], Counter[str]]:
    """Verify per-section ISA isolation, dispatcher instructions, 64B alignment, and single Fathom."""
    region_counts: dict[str, Counter[str]] = {r: Counter() for r in UNIVERSAL_REGIONS}
    region_insts: Counter[str] = Counter()
    region_first_addr: dict[str, int] = {}
    region_funcs: dict[str, list[tuple[int, str]]] = {r: [] for r in UNIVERSAL_REGIONS}
    offenders: Counter[str] = Counter()
    shared_mnemonics: Counter[str] = Counter()

    cur_region = "shared"
    cur_symbol = ""
    for line in text.splitlines():
        sec = SECTION_HDR.match(line)
        if sec:
            cur_region = UNIVERSAL_SECTION_MAP.get(sec.group(1), "shared")
            cur_symbol = ""
            continue
        sym = SYMBOL.match(line)
        if sym:
            addr = int(sym.group(1), 16)
            cur_symbol = sym.group(2)
            region_funcs[cur_region].append((addr, cur_symbol))
            continue
        inst = INSTRUCTION.match(line)
        if not inst:
            continue
        addr = int(inst.group(1), 16)
        mnem = inst.group(2).lower()
        ops = clean_operands(inst.group(3))

        region_insts[cur_region] += 1
        if cur_region not in region_first_addr:
            region_first_addr[cur_region] = addr
        if cur_region == "shared":
            shared_mnemonics[mnem] += 1

        contract = "base" if cur_region == "shared" else cur_region
        forbidden = set(TIER_FORBIDDEN[contract])
        tags = classify_x86(mnem, ops)
        for tag in tags:
            region_counts[cur_region][tag] += 1
        for fam in tags & forbidden:
            offenders[f"{cur_region}:{fam} in <{cur_symbol or '?'}>"] += 1

    errors: list[str] = []
    observed_all: dict[str, dict[str, int]] = {}
    for region in UNIVERSAL_REGIONS:
        contract = "base" if region == "shared" else region
        counts = region_counts[region]
        observed_all[region] = {
            key: counts[key]
            for key in ("popcnt", "lzcnt", "bmi1", "bmi2_other", "pext", "pdep", "avx", "ymm", "avx512")
        }
        if region_insts[region] == 0:
            errors.append(f"universal binary contains no `{region}` code section")
            continue
        for req in TIER_REQUIRED[contract]:
            if counts[req] == 0:
                errors.append(f"{region}: contains no required `{req}` instructions")
        for fam in TIER_FORBIDDEN[contract]:
            if counts[fam] > 0:
                errors.append(f"{region}: contains {counts[fam]} forbidden `{fam}` instructions")
        if region != "shared":
            first_addr = region_first_addr[region]
            if first_addr % ALIGNMENT != 0:
                errors.append(
                    f"{region}: section starts at {first_addr:#x} ({first_addr % ALIGNMENT} mod {ALIGNMENT})"
                )
            funcs = [
                (addr, name)
                for addr, name in region_funcs[region]
                if not COLD_FRAGMENT.search(name) and not name.startswith(".mt_")
            ]
            if funcs:
                aligned = sum(1 for addr, _ in funcs if addr % ALIGNMENT == 0)
                if aligned < ALIGNED_SHARE * len(funcs):
                    errors.append(
                        f"{region}: only {aligned} of {len(funcs)} functions start on a {ALIGNMENT}-byte line"
                    )
            for _, name in region_funcs[region]:
                if name in FATHOM_FUNCTIONS:
                    errors.append(f"{region}: Fathom function `{name}` must live only in shared `.text`")

    if region_insts["shared"] > 0:
        if shared_mnemonics["cpuid"] == 0:
            errors.append("shared: runtime CPUID detection (`cpuid`) is missing")
        if shared_mnemonics["xgetbv"] == 0:
            errors.append("shared: runtime OSXSAVE/XCR0 check (`xgetbv`) is missing")

    return observed_all, errors, offenders


def classify_x86(mnemonic: str, operands: str) -> set[str]:
    """Return all ISA feature tags observed on one x86-64 instruction."""
    tags: set[str] = set()
    for name, regex in X86_FAMILIES.items():
        if regex.match(mnemonic):
            if name == "avx512_k":
                tags.add("avx512")
            else:
                tags.add(name)
    if YMM_REG_RE.search(operands):
        tags.add("ymm")
        tags.add("avx")
    if ZMM_REG_RE.search(operands) or EVEX_KMASK_RE.search(operands):
        tags.add("avx512")
    return tags


def classify_arm64_forbidden(mnemonic: str) -> str | None:
    for family, regex in ARM64_FORBIDDEN.items():
        if regex.match(mnemonic):
            return family
    return None


def verify_x86(tier: str, text: str) -> tuple[dict[str, int], list[str], Counter[str]]:
    counts: Counter[str] = Counter()
    offenders: Counter[str] = Counter()
    forbidden = set(TIER_FORBIDDEN[tier])

    inst_count = 0
    for symbol, mnemonic, operands, _ in parse_instructions(text):
        inst_count += 1
        tags = classify_x86(mnemonic, operands)
        for tag in tags:
            counts[tag] += 1
        hit_forbidden = tags & forbidden
        for fam in hit_forbidden:
            offenders[f"{fam} in <{symbol or '?'}>"] += 1

    errors: list[str] = []
    if inst_count == 0:
        errors.append("disassembly contained zero instructions")
        return {}, errors, offenders

    for req in TIER_REQUIRED[tier]:
        if counts[req] == 0:
            errors.append(f"{tier} tier contains no required `{req}` instructions")
    for fam in TIER_FORBIDDEN[tier]:
        if counts[fam] > 0:
            errors.append(f"{tier} tier contains {counts[fam]} forbidden `{fam}` instructions")

    observed = {
        key: counts[key]
        for key in (
            "popcnt",
            "ssse3",
            "sse4.1",
            "sse4.2",
            "lzcnt",
            "bmi1",
            "bmi2_other",
            "pext",
            "pdep",
            "avx",
            "ymm",
            "avx512",
        )
    }
    return observed, errors, offenders


def verify_arm64(
    text: str, require_prefetch: bool = False
) -> tuple[dict[str, int], list[str], list[str], list[str]]:
    counts: Counter[str] = Counter()
    allowed: list[str] = []
    offending: list[str] = []
    inst_count = 0

    for symbol, mnemonic, _, raw_line in parse_instructions(text):
        inst_count += 1
        family = classify_arm64_forbidden(mnemonic)
        if family:
            if symbol in ARM64_RUNTIME_GATED:
                allowed.append(f"{family} in <{symbol}>: {raw_line}")
                continue
            offending.append(f"{family} in <{symbol or '?'}>: {raw_line}")
            counts[family] += 1
        if mnemonic == "prfm":
            counts["prfm"] += 1

    errors: list[str] = []
    if inst_count == 0:
        errors.append("disassembly contained zero instructions")
        return {}, errors, allowed, offending

    if require_prefetch and counts["prfm"] == 0:
        errors.append("arm64 tier contains no `prfm` instruction")
    for fam in ARM64_FORBIDDEN:
        if counts[fam] > 0:
            errors.append(f"arm64 tier contains {counts[fam]} forbidden `{fam}` instructions")

    observed = {"prfm": counts["prfm"], **{fam: counts[fam] for fam in ARM64_FORBIDDEN}}
    return observed, errors, allowed, offending


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--tier",
        required=True,
        choices=("base", "sse42", "avx2", "pext", "avx512", "universal", "arm64"),
    )
    parser.add_argument("--binary", required=True, type=Path)
    parser.add_argument("--objdump", help="Explicit llvm-objdump or objdump executable")
    parser.add_argument(
        "--require-prefetch",
        action="store_true",
        help="Require at least one `prfm` instruction on arm64",
    )
    args = parser.parse_args(argv)

    objdump = find_objdump(args.objdump)
    if not objdump:
        print("ERROR: neither llvm-objdump nor objdump was found; pass --objdump", file=sys.stderr)
        return 2
    if not args.binary.is_file():
        print(f"ERROR: binary not found: {args.binary}", file=sys.stderr)
        return 2

    try:
        text = disassemble(objdump, args.binary)
    except RuntimeError as err:
        print(f"ERROR: {err}", file=sys.stderr)
        return 2

    if args.tier == "arm64":
        observed, errors, allowed, offending = verify_arm64(text, require_prefetch=args.require_prefetch)
        for entry in allowed:
            print(f"allowed (runtime-gated): {entry}")
        for entry in offending[:20]:
            print(f"forbidden: {entry}", file=sys.stderr)
        print(f"{args.tier}: " + " ".join(f"{k}={v}" for k, v in observed.items()))
    elif args.tier == "universal":
        observed_all, errors, offenders = verify_universal(text)
        for entry, count in offenders.most_common(20):
            print(f"forbidden: {count} x {entry}", file=sys.stderr)
        for region in UNIVERSAL_REGIONS:
            obs = observed_all[region]
            print(f"{region}: " + " ".join(f"{k}={v}" for k, v in obs.items()))
    else:
        observed, errors, offenders = verify_x86(args.tier, text)
        for entry, count in offenders.most_common(20):
            print(f"forbidden: {count} x {entry}", file=sys.stderr)
        print(f"{args.tier}: " + " ".join(f"{k}={v}" for k, v in observed.items()))
    if errors:
        for err in errors:
            print(f"FAIL: {err}", file=sys.stderr)
        return 1

    print("ISA contract: PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
