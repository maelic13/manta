#!/usr/bin/env python3
"""Four-tier universal x86-64 binary builder for Manta (`zig build -Dtier=universal`).

Combines four independently compiled 64-byte-aligned x86-64 tiers (`base`,
`sse42`, `avx2`, `pext`), one shared baseline Fathom library, and the baseline
CPUID/XGETBV dispatcher (`universal/dispatch.zig`) into a single executable.

Post-optimization (and post-PGO when `--pgo` is enabled), each tier's assembly
is rewritten before assembling so that:
  1. All tier code lands in its own dedicated executable section
     (`.mt_base`, `.mt_sse4`, `.mt_avx2`, `.mt_pext`) aligned to 64 bytes,
     preserving bit-exact machine code and enabling 100% instruction-to-tier
     attribution on both Windows PE and Linux ELF (even when stripped).
  2. Its entry point `main` is renamed to `manta_<tier>_main`, and any
     unexpected global symbols, Fathom definitions, or load-time initializers
     (`.CRT$X*`, `.init_array`, `.ctors`, etc.) fail the build immediately.
  3. The final link runs once at `-mcpu=x86_64` with one baseline Fathom copy.
"""

from __future__ import annotations

import argparse
import pathlib
import re
import sys
import tempfile

# Share PGO and CPU-tier helpers with `tools/pgo_driver.py`.
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import pgo_driver  # noqa: E402

UNIVERSAL_TIERS: tuple[str, ...] = ("base", "sse42", "avx2", "pext")

TIER_SECTIONS: dict[str, str] = {
    "base": ".mt_base",
    "sse42": ".mt_sse4",
    "avx2": ".mt_avx2",
    "pext": ".mt_pext",
}

FATHOM_SYMBOLS: frozenset[str] = frozenset({
    "tb_init",
    "tb_free",
    "tb_probe_wdl_impl",
    "tb_probe_root_impl",
})

INIT_SECTION_PREFIXES: tuple[str, ...] = (
    ".CRT$X",
    ".init_array",
    ".preinit_array",
    ".ctors",
    ".fini_array",
    ".dtors",
)

GLOBL_RE = re.compile(r"^\.globl\s+([^\s#]+)")
LABEL_RE = re.compile(r"^([A-Za-z0-9_.$@]+):(?:\s|#|$)")
SECTION_RE = re.compile(r"^\.section\s+([^\s,#]+)")
MAIN_GLOBL_RE = re.compile(r"^\.globl\s+main(?:\s|#|$)")
MAIN_LABEL_RE = re.compile(r"^main:(?:\s|#|$)")
MAIN_ASSIGN_RE = re.compile(r"^main\s*=")
MAIN_SET_RE = re.compile(r"^\.(?:set|equ)\s+main\s*,")
MAIN_DEF_RE = re.compile(r"^\.def\s+main;")
MAIN_ELF_ATTR_RE = re.compile(r"^\.(?:type|size)\s+main,")
MEMOP_CALL_RE = re.compile(
    r"^(\s*(?:callq?|jmpq?)\s+)(memcpy|memset|memmove)(?:@PLT)?(\s*(?:#.*)?)$"
)
MEMOP_RIP_RE = re.compile(r"\b(memcpy|memset|memmove)\(%rip\)")


def is_allowed_shared_global(name: str) -> bool:
    """Globals safe to share across tiers: COFF metadata, mingw refptrs, value constants."""
    if name == "@feat.00" or name.startswith(".refptr."):
        return True
    for prefix in ("__real@", "__xmm@", "__ymm@", "__zmm@"):
        if name.startswith(prefix):
            hex_part = name[len(prefix) :]
            if hex_part and all(ch in "0123456789abcdefABCDEF" for ch in hex_part):
                return True
    return False


def rewrite_tier_asm(asm_text: str, tier: str, is_windows: bool) -> tuple[str, int]:
    """Isolate one tier's assembly into `.mt_<tier>` and rename `main` -> `manta_<tier>_main`.

    Returns `(rewritten_asm, p2align6_count)`. Raises `RuntimeError` if:
      - `main` global or definition is missing,
      - any unexpected global symbol is exported,
      - any load-time initializer section is present, or
      - any Fathom symbol is defined inside the tier.
    """
    if tier not in TIER_SECTIONS:
        raise ValueError(f"unsupported universal tier: {tier!r}")
    sec_name = TIER_SECTIONS[tier]
    sec_dir = f'.section {sec_name},"xr"' if is_windows else f'.section {sec_name},"ax",@progbits'
    entry = f"manta_{tier}_main"

    out_lines: list[str] = []
    saw_globl = False
    saw_def = False
    p2align6_count = 0
    unexpected_globals: list[str] = []
    init_sections: list[str] = []
    fathom_defs: list[str] = []

    for line in asm_text.splitlines():
        stripped = line.strip()

        if stripped.startswith(".p2align") and re.match(r"^\.p2align\s+6\b", stripped):
            p2align6_count += 1

        sec_m = SECTION_RE.match(stripped)
        if sec_m:
            raw_sec = sec_m.group(1).strip('"')
            for bad_prefix in INIT_SECTION_PREFIXES:
                if raw_sec.startswith(bad_prefix):
                    init_sections.append(raw_sec)
            if raw_sec == ".text" or raw_sec.startswith(".text.") or raw_sec.startswith(".text$"):
                out_lines.append(f"\t{sec_dir}")
                out_lines.append("\t.p2align\t6")
                continue

        if (
            stripped == ".text"
            or stripped.startswith(".text\t")
            or stripped.startswith(".text ")
            or stripped.startswith(".text#")
        ):
            out_lines.append(f"\t{sec_dir}")
            out_lines.append("\t.p2align\t6")
            continue

        globl_m = GLOBL_RE.match(stripped)
        if globl_m:
            sym = globl_m.group(1)
            if sym == "main":
                saw_globl = True
                out_lines.append(f"\t.globl\t{entry}")
                continue
            if not is_allowed_shared_global(sym):
                unexpected_globals.append(sym)
            out_lines.append(line)
            continue

        lbl_m = LABEL_RE.match(stripped)
        if lbl_m and lbl_m.group(1) in FATHOM_SYMBOLS:
            fathom_defs.append(lbl_m.group(1))

        if MAIN_LABEL_RE.match(stripped):
            saw_def = True
            out_lines.append(f"{entry}:")
            continue
        if MAIN_ASSIGN_RE.match(stripped):
            saw_def = True
            out_lines.append(re.sub(r"^(\s*)main(\s*=)", rf"\g<1>{entry}\g<2>", line, count=1))
            continue
        if MAIN_SET_RE.match(stripped):
            saw_def = True
            out_lines.append(re.sub(r"(\.(?:set|equ)\s+)main(\s*,)", rf"\g<1>{entry}\g<2>", line, count=1))
            continue
        if MAIN_DEF_RE.match(stripped):
            out_lines.append(re.sub(r"(\.def\s+)main;", rf"\g<1>{entry};", line, count=1))
            continue
        if MAIN_ELF_ATTR_RE.match(stripped):
            out_lines.append(re.sub(r"(\.(?:type|size)\s+)main,", rf"\g<1>{entry},", line, count=1))
            continue

        updated = re.sub(r"(\.seh_proc\s+)main\b", rf"\g<1>{entry}", line)
        updated = re.sub(r"(\.Lfunc_end\d+-)main\b", rf"\g<1>{entry}", updated)
        # Redirect tier memory intrinsics to tier-local vector implementations in `.mt_<tier>`.
        updated = MEMOP_CALL_RE.sub(rf"\g<1>manta_{tier}_\g<2>\g<3>", updated)
        updated = MEMOP_RIP_RE.sub(rf"manta_{tier}_\g<1>(%rip)", updated)
        out_lines.append(updated)

    if unexpected_globals:
        raise RuntimeError(f"tier {tier} exports unexpected globals: {sorted(set(unexpected_globals))}")
    if init_sections:
        raise RuntimeError(f"tier {tier} contains forbidden load-time initializers: {sorted(set(init_sections))}")
    if fathom_defs:
        raise RuntimeError(f"tier {tier} defines Fathom symbols (must be shared baseline): {sorted(set(fathom_defs))}")
    if not (saw_globl and saw_def):
        raise RuntimeError(f"tier {tier} assembly did not export `main` (globl={saw_globl}, def={saw_def})")
    if p2align6_count == 0:
        raise RuntimeError(f"tier {tier} assembly contains no `.p2align 6` 64-byte function alignments")

    return "\n".join(out_lines) + "\n", p2align6_count


def rewrite_memops_asm(asm_text: str, tier: str, is_windows: bool) -> str:
    """Redirect `tier_memops.c` code sections into the tier's `.mt_<tier>` section."""
    sec_name = TIER_SECTIONS[tier]
    sec_dir = f'.section {sec_name},"xr"' if is_windows else f'.section {sec_name},"ax",@progbits'
    out_lines: list[str] = []
    for line in asm_text.splitlines():
        stripped = line.strip()
        sec_m = SECTION_RE.match(stripped)
        if sec_m:
            raw_sec = sec_m.group(1).strip('"')
            if raw_sec == ".text" or raw_sec.startswith(".text.") or raw_sec.startswith(".text$"):
                out_lines.append(f"\t{sec_dir}")
                out_lines.append("\t.p2align\t6")
                continue
        if (
            stripped == ".text"
            or stripped.startswith(".text\t")
            or stripped.startswith(".text ")
            or stripped.startswith(".text#")
        ):
            out_lines.append(f"\t{sec_dir}")
            out_lines.append("\t.p2align\t6")
            continue
        out_lines.append(line)
    return "\n".join(out_lines) + "\n"


def parse_tier_bc_args(items: list[str]) -> dict[str, pathlib.Path]:
    mapping: dict[str, pathlib.Path] = {}
    for item in items:
        if "=" not in item:
            raise ValueError(f"--tier-bc must be `<tier>=<path>`, got {item!r}")
        tier, raw_path = item.split("=", 1)
        if tier not in UNIVERSAL_TIERS:
            raise ValueError(f"unsupported universal tier {tier!r}; expected one of {UNIVERSAL_TIERS}")
        if tier in mapping:
            raise ValueError(f"duplicate --tier-bc for tier {tier!r}")
        mapping[tier] = pathlib.Path(raw_path)
    missing = [t for t in UNIVERSAL_TIERS if t not in mapping]
    if missing:
        raise ValueError(f"missing --tier-bc entries for: {missing}")
    return mapping


def build_universal(args: argparse.Namespace) -> int:
    tier_bcs = parse_tier_bc_args(args.tier_bc)
    for tier, path in tier_bcs.items():
        if not path.is_file():
            raise RuntimeError(f"bitcode for tier {tier} not found: {path}")

    is_windows = args.os == "windows"
    target_flags = ["-target", args.zig_target] if args.zig_target else []
    train_link = pgo_driver.link_extra_flags(args.os, static=False)
    final_link = pgo_driver.link_extra_flags(args.os, static=args.static)

    clang: str | None = None
    profdata_tool: str | None = None
    prof_lib: str | None = None
    if args.pgo:
        clang = pgo_driver.find_tool(args.clang, "CLANG", "clang")
        profdata_tool = pgo_driver.find_tool(args.llvm_profdata, "LLVM_PROFDATA", "llvm-profdata")
        prof_lib = pgo_driver.find_profile_runtime(clang, "x86_64", args.os)

    output_path = pathlib.Path(args.output)
    output_path.parent.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="manta-universal-") as tmp:
        work = pathlib.Path(tmp)

        # 1. Single shared baseline Fathom (`-mcpu=x86_64`, 64-byte aligned).
        tbprobe_obj = work / "tbprobe.o"
        syzygy_obj = work / "syzygy_abi.o"
        for src, obj in ((args.tbprobe, tbprobe_obj), (args.syzygy_abi, syzygy_obj)):
            pgo_driver.run_checked(
                [
                    args.zig,
                    "cc",
                    "-O3",
                    "-std=c11",
                    *target_flags,
                    "-mcpu=x86_64",
                    "-mllvm",
                    "-align-all-functions=6",
                    "-I",
                    args.fathom_inc,
                    "-c",
                    src,
                    "-o",
                    str(obj),
                ]
            )

        # On static Linux PGO builds, the training binary runs on the host runner
        # against the host clang's `libclang_rt.profile` (typically glibc), while
        # the final production executable links statically against musl.
        train_target_flags = [] if (args.os == "linux" and args.static) else target_flags
        train_tbprobe_obj = tbprobe_obj
        train_syzygy_obj = syzygy_obj
        if args.pgo and train_target_flags != target_flags:
            train_tbprobe_obj = work / "tbprobe_train.o"
            train_syzygy_obj = work / "syzygy_abi_train.o"
            for src, obj in ((args.tbprobe, train_tbprobe_obj), (args.syzygy_abi, train_syzygy_obj)):
                pgo_driver.run_checked(
                    [
                        args.zig,
                        "cc",
                        "-O3",
                        "-std=c11",
                        *train_target_flags,
                        "-mcpu=x86_64",
                        "-I",
                        args.fathom_inc,
                        "-c",
                        src,
                        "-o",
                        str(obj),
                    ]
                )

        # 2. Baseline CPUID/XGETBV dispatcher (`-mcpu=x86_64`, SSE2 only).
        dispatch_obj = work / "dispatch.o"
        pgo_driver.run_checked(
            [
                args.zig,
                "build-obj",
                "-OReleaseFast",
                "-fllvm",
                "-lc",
                "-fstrip",
                *target_flags,
                "-mcpu=x86_64",
                f"-femit-bin={dispatch_obj}",
                args.dispatch,
            ]
        )

        # 3. Build, optionally PGO-train, isolate, and assemble all 4 tiers.
        tier_objs: list[pathlib.Path] = []
        train_nodes: dict[str, int] = {}
        for tier in UNIVERSAL_TIERS:
            zig_cpu = pgo_driver.zig_cpu_for_tier(tier, "x86_64")
            bc_path = tier_bcs[tier]
            raw_asm = work / f"manta_{tier}_raw.s"
            rew_asm = work / f"manta_{tier}_rew.s"
            tier_obj = work / f"manta_{tier}.o"

            if args.pgo:
                assert clang is not None and profdata_tool is not None and prof_lib is not None
                arch_flags = pgo_driver.clang_arch_flags(tier, "x86_64")
                prof_dir = work / f"profraw_{tier}"
                prof_dir.mkdir()
                gen_obj = work / f"manta_{tier}_gen.o"
                ext = ".exe" if is_windows else ""
                train_bin = work / f"manta_{tier}_train{ext}"

                pgo_driver.run_checked(
                    [
                        clang,
                        "-O3",
                        *arch_flags,
                        "-mllvm",
                        "-align-all-functions=6",
                        "-Wno-override-module",
                        f"-fprofile-generate={prof_dir}",
                        "-c",
                        str(bc_path),
                        "-o",
                        str(gen_obj),
                    ],
                    filter_feature_warnings=True,
                )
                pgo_driver.run_checked(
                    [
                        args.zig,
                        "cc",
                        *train_target_flags,
                        f"-mcpu={zig_cpu}",
                        str(gen_obj),
                        str(train_tbprobe_obj),
                        str(train_syzygy_obj),
                        *pgo_driver.profile_link_flags(args.os, prof_lib),
                        *train_link,
                        "-o",
                        str(train_bin),
                    ]
                )
                nodes = pgo_driver.run_training_bench(train_bin, args.train_depth)
                train_nodes[tier] = nodes
                profraws = sorted(prof_dir.glob("*.profraw"))
                if not profraws:
                    raise RuntimeError(f"tier {tier} PGO training emitted no .profraw files")
                profdata = work / f"manta_{tier}.profdata"
                pgo_driver.run_checked(
                    [profdata_tool, "merge", "-o", str(profdata), *[str(p) for p in profraws]]
                )
                print(f"universal_driver: trained {tier} on bench {args.train_depth} ({nodes} nodes)", flush=True)

                pgo_driver.run_checked(
                    [
                        clang,
                        "-O3",
                        "-g0",
                        *arch_flags,
                        "-mllvm",
                        "-align-all-functions=6",
                        "-Wno-override-module",
                        f"-fprofile-use={profdata}",
                        "-S",
                        str(bc_path),
                        "-o",
                        str(raw_asm),
                    ],
                    filter_feature_warnings=True,
                )
            else:
                pgo_driver.run_checked(
                    [
                        args.zig,
                        "cc",
                        "-O3",
                        "-g0",
                        *target_flags,
                        f"-mcpu={zig_cpu}",
                        "-fomit-frame-pointer",
                        "-mllvm",
                        "-align-all-functions=6",
                        "-Wno-override-module",
                        "-Wno-unused-command-line-argument",
                        "-S",
                        str(bc_path),
                        "-o",
                        str(raw_asm),
                    ]
                )

            rewritten, aligned_count = rewrite_tier_asm(raw_asm.read_text(encoding="utf-8"), tier, is_windows)
            rew_asm.write_text(rewritten, encoding="utf-8")
            pgo_driver.run_checked(
                [
                    args.zig,
                    "cc",
                    *target_flags,
                    f"-mcpu={zig_cpu}",
                    "-c",
                    str(rew_asm),
                    "-o",
                    str(tier_obj),
                ]
            )
            tier_objs.append(tier_obj)

            # Tier-local vectorized memcpy/memset/memmove placed inside `.mt_<tier>`.
            mem_raw_asm = work / f"manta_{tier}_memops_raw.s"
            mem_rew_asm = work / f"manta_{tier}_memops_rew.s"
            mem_obj = work / f"manta_{tier}_memops.o"
            pgo_driver.run_checked(
                [
                    args.zig,
                    "cc",
                    "-O3",
                    "-g0",
                    "-std=c11",
                    "-fno-builtin",
                    *target_flags,
                    f"-mcpu={zig_cpu}",
                    "-fomit-frame-pointer",
                    "-mllvm",
                    "-align-all-functions=6",
                    "-Wno-unused-command-line-argument",
                    f"-DMANTA_MEMCPY=manta_{tier}_memcpy",
                    f"-DMANTA_MEMSET=manta_{tier}_memset",
                    f"-DMANTA_MEMMOVE=manta_{tier}_memmove",
                    "-S",
                    args.tier_memops,
                    "-o",
                    str(mem_raw_asm),
                ]
            )
            mem_rew_asm.write_text(
                rewrite_memops_asm(mem_raw_asm.read_text(encoding="utf-8"), tier, is_windows),
                encoding="utf-8",
            )
            pgo_driver.run_checked(
                [
                    args.zig,
                    "cc",
                    *target_flags,
                    f"-mcpu={zig_cpu}",
                    "-c",
                    str(mem_rew_asm),
                    "-o",
                    str(mem_obj),
                ]
            )
            tier_objs.append(mem_obj)
            print(
                f"universal_driver: isolated {tier} into {TIER_SECTIONS[tier]} "
                f"({aligned_count} x 64B alignments + tier memops)",
                flush=True,
            )

        if train_nodes and len(set(train_nodes.values())) != 1:
            raise RuntimeError(f"PGO training tiers disagreed on bench {args.train_depth} nodes: {train_nodes}")

        # 4. Link once at baseline x86-64 so CRT/compiler_rt stays baseline-clean.
        pgo_driver.run_checked(
            [
                args.zig,
                "cc",
                *target_flags,
                "-mcpu=x86_64",
                str(dispatch_obj),
                *[str(obj) for obj in tier_objs],
                str(tbprobe_obj),
                str(syzygy_obj),
                *final_link,
                "-o",
                str(output_path),
            ]
        )

    return 0


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    ap = argparse.ArgumentParser(description="Build Manta's 4-tier universal x86-64 binary.")
    ap.add_argument("--zig", required=True, help="Path to zig executable")
    ap.add_argument("--dispatch", required=True, help="Path to universal/dispatch.zig")
    ap.add_argument("--tier-memops", required=True, help="Path to universal/tier_memops.c")
    ap.add_argument("--tbprobe", required=True, help="Path to third_party/fathom/tbprobe.c")
    ap.add_argument("--syzygy-abi", required=True, help="Path to src/engine/syzygy_abi.c")
    ap.add_argument("--fathom-inc", required=True, help="Path to third_party/fathom include dir")
    ap.add_argument("--tier-bc", action="append", required=True, help="`<tier>=<bc_path>` (base, sse42, avx2, pext)")
    ap.add_argument("--os", required=True, choices=("windows", "linux"), help="Target OS tag")
    ap.add_argument("--output", required=True, help="Destination universal executable path")
    ap.add_argument("--zig-target", default="", help="Optional explicit -target triple for zig cc")
    ap.add_argument("--static", action="store_true", help="Link static musl CRT on Linux")
    ap.add_argument("--pgo", action="store_true", help="Train and apply per-tier LLVM PGO")
    ap.add_argument("--train-depth", type=int, default=13, help="Bench depth for PGO training (default: 13)")
    ap.add_argument("--clang", default=None, help="Explicit clang binary path")
    ap.add_argument("--llvm-profdata", default=None, help="Explicit llvm-profdata binary path")
    return ap.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        return build_universal(args)
    except Exception as err:
        print(f"universal_driver: error: {err}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
