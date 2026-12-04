#!/usr/bin/env python3
"""Bitcode-driven LLVM PGO driver for Manta (`zig build -Dpgo=true`).

Consumes unoptimized whole-program Zig LLVM bitcode (`--verbose-llvm-bc`),
compiles and trains an instrumented binary on `bench <depth>` using system
`clang` + `llvm-profdata`, recompiles the bitcode with `-fprofile-use` and
64-byte function alignment (`-mllvm -align-all-functions=6`), and links the
final executable through `zig cc` so it shares the exact CRT and linker of
ordinary Zig builds.
"""

from __future__ import annotations

import argparse
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile


def zig_cpu_for_tier(tier: str, arch: str) -> str:
    mapping = {
        "base": "x86_64",
        "sse42": "x86_64_v2",
        "avx2": "x86_64_v3",
        "pext": "x86_64_v3",
        "avx512": "x86_64_v4",
        "native": "native",
        "arm64": "baseline",
    }
    if tier not in mapping:
        raise ValueError(f"unsupported tier: {tier!r}")
    if tier == "arm64" and arch != "aarch64":
        raise ValueError(f"tier {tier!r} does not match arch {arch!r}")
    return mapping[tier]


def clang_arch_flags(tier: str, arch: str) -> list[str]:
    if arch == "x86_64":
        mapping = {
            "base": ["-march=x86-64"],
            "sse42": ["-march=x86-64-v2"],
            "avx2": ["-march=x86-64-v3"],
            "pext": ["-march=x86-64-v3"],
            "avx512": ["-march=x86-64-v4"],
            "native": ["-march=native"],
        }
        if tier not in mapping:
            raise ValueError(f"unsupported x86_64 tier: {tier!r}")
        return mapping[tier] + ["-fomit-frame-pointer"]
    if arch == "aarch64":
        if tier == "native":
            return ["-mcpu=native"]
        if tier == "arm64":
            return ["-march=armv8-a"]
        raise ValueError(f"unsupported aarch64 tier: {tier!r}")
    raise ValueError(f"unsupported arch: {arch!r}")


def find_tool(explicit: str | None, env_var: str, name: str) -> str:
    if explicit:
        return explicit
    from_env = os.environ.get(env_var)
    if from_env:
        return from_env
    found = shutil.which(name)
    if found:
        return found
    raise RuntimeError(f"required PGO tool `{name}` not found on PATH (or via {env_var})")


def find_profile_runtime(clang: str, arch: str, os_tag: str) -> str:
    """Locate `libclang_rt.profile` matching the exact `clang` installation."""
    candidates: list[str] = []
    if os_tag == "macos":
        candidates.extend(["libclang_rt.profile_osx.a", f"libclang_rt.profile-{arch}.a", "libclang_rt.profile.a"])
    else:
        candidates.extend([f"libclang_rt.profile-{arch}.a", "libclang_rt.profile.a"])

    for name in candidates:
        res = subprocess.run([clang, f"--print-file-name={name}"], capture_output=True, text=True, check=True)
        resolved = res.stdout.strip()
        if resolved and resolved != name and pathlib.Path(resolved).is_file():
            return resolved

    res = subprocess.run([clang, "--print-resource-dir"], capture_output=True, text=True, check=True)
    res_dir = pathlib.Path(res.stdout.strip())
    if res_dir.is_dir():
        for name in candidates:
            for hit in sorted(res_dir.rglob(name)):
                if hit.is_file():
                    return str(hit)

    raise RuntimeError(
        f"cannot locate libclang_rt.profile for {clang} ({arch}/{os_tag}); "
        "ensure compiler-rt profile library is installed alongside clang"
    )


def run_training_bench(binary: pathlib.Path, depth: int) -> int:
    """Run `bench <depth>` cleanly without closing stdin early, returning searched nodes."""
    proc = subprocess.Popen(
        [str(binary)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
        bufsize=1,
    )
    assert proc.stdin is not None and proc.stdout is not None and proc.stderr is not None
    nodes: int | None = None
    try:
        proc.stdin.write(f"bench {depth}\n")
        proc.stdin.flush()
        for raw in proc.stdout:
            line = raw.rstrip("\r\n")
            match = re.match(r"^Nodes searched\s*:\s*(\d+)$", line)
            if match:
                nodes = int(match.group(1))
            if line.startswith("Nodes/second"):
                break
        proc.stdin.write("quit\n")
        proc.stdin.flush()
        rc = proc.wait(timeout=30)
        stderr_text = proc.stderr.read()
        if rc != 0:
            raise RuntimeError(f"PGO training binary exited with {rc}: {stderr_text.strip()}")
        if not nodes or nodes <= 0:
            raise RuntimeError("PGO training bench reported no searched nodes")
        return nodes
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()


def link_extra_flags(os_tag: str, static: bool = False) -> list[str]:
    if os_tag == "linux":
        flags = ["-lpthread", "-lm"]
        if static:
            flags = ["-static", *flags]
        return flags
    return []


def profile_link_flags(os_tag: str, prof_lib: str) -> list[str]:
    """Return linker flags that force the LLVM profile runtime initializer into the training binary."""
    if os_tag == "linux":
        return ["-Wl,-u,__llvm_profile_runtime", prof_lib]
    return [prof_lib]


def run_checked(cmd: list[str], filter_feature_warnings: bool = False) -> None:
    if not filter_feature_warnings:
        res = subprocess.run(cmd)
        if res.returncode != 0:
            raise RuntimeError(f"command failed ({res.returncode}): {' '.join(cmd)}")
        return
    res = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")
    if res.returncode != 0:
        if res.stderr:
            sys.stderr.write(res.stderr)
        raise RuntimeError(f"command failed ({res.returncode}): {' '.join(cmd)}")
    for line in res.stderr.splitlines():
        if "is not a recognized feature for this target" in line:
            continue
        if line.strip():
            sys.stderr.write(line + "\n")


def build_pgo(args: argparse.Namespace) -> int:
    clang = find_tool(args.clang, "CLANG", "clang")
    profdata_tool = find_tool(args.llvm_profdata, "LLVM_PROFDATA", "llvm-profdata")
    zig_cpu = zig_cpu_for_tier(args.tier, args.arch)
    arch_flags = clang_arch_flags(args.tier, args.arch)
    target_flags = ["-target", args.zig_target] if args.zig_target else []
    train_target_flags = [] if (args.os == "linux" and args.static) else target_flags
    train_link = link_extra_flags(args.os, static=False)
    final_link = link_extra_flags(args.os, static=args.static)

    output_path = pathlib.Path(args.output)
    output_path.parent.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="manta-pgo-") as tmp:
        work = pathlib.Path(tmp)
        tbprobe_obj = work / "tbprobe.o"
        syzygy_obj = work / "syzygy_abi.o"

        for src, obj in ((args.tbprobe, tbprobe_obj), (args.syzygy_abi, syzygy_obj)):
            run_checked(
                [
                    args.zig,
                    "cc",
                    "-O3",
                    "-std=c11",
                    *target_flags,
                    f"-mcpu={zig_cpu}",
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

        if args.profile_in:
            profdata = pathlib.Path(args.profile_in)
            if not profdata.is_file():
                raise RuntimeError(f"specified PGO profile not found: {profdata}")
        else:
            prof_lib = find_profile_runtime(clang, args.arch, args.os)
            prof_dir = work / "profraw"
            prof_dir.mkdir()
            gen_obj = work / "manta_gen.o"
            ext = ".exe" if args.os == "windows" else ""
            train_bin = work / f"manta_train{ext}"
            train_tb = tbprobe_obj
            train_syz = syzygy_obj
            if train_target_flags != target_flags:
                train_tb = work / "tbprobe_train.o"
                train_syz = work / "syzygy_abi_train.o"
                for src, obj in ((args.tbprobe, train_tb), (args.syzygy_abi, train_syz)):
                    run_checked(
                        [
                            args.zig,
                            "cc",
                            "-O3",
                            "-std=c11",
                            *train_target_flags,
                            f"-mcpu={zig_cpu}",
                            "-I",
                            args.fathom_inc,
                            "-c",
                            src,
                            "-o",
                            str(obj),
                        ]
                    )

            run_checked(
                [
                    clang,
                    "-O3",
                    *arch_flags,
                    "-mllvm",
                    "-align-all-functions=6",
                    "-Wno-override-module",
                    f"-fprofile-generate={prof_dir}",
                    "-c",
                    args.bc,
                    "-o",
                    str(gen_obj),
                ],
                filter_feature_warnings=True,
            )
            run_checked(
                [
                    args.zig,
                    "cc",
                    *train_target_flags,
                    f"-mcpu={zig_cpu}",
                    str(gen_obj),
                    str(train_tb),
                    str(train_syz),
                    *profile_link_flags(args.os, prof_lib),
                    *train_link,
                    "-o",
                    str(train_bin),
                ]
            )
            nodes = run_training_bench(train_bin, args.train_depth)
            profraws = sorted(prof_dir.glob("*.profraw"))
            if not profraws:
                raise RuntimeError(f"training run produced no .profraw files in {prof_dir}")
            profdata = pathlib.Path(args.profile_out) if args.profile_out else (work / "manta.profdata")
            profdata.parent.mkdir(parents=True, exist_ok=True)
            run_checked([profdata_tool, "merge", "-o", str(profdata), *[str(p) for p in profraws]])
            print(f"pgo_driver: trained on bench {args.train_depth} ({nodes} nodes) -> {profdata}")

        pgo_obj = work / "manta_pgo.o"
        run_checked(
            [
                clang,
                "-O3",
                *arch_flags,
                "-mllvm",
                "-align-all-functions=6",
                "-Wno-override-module",
                f"-fprofile-use={profdata}",
                "-c",
                args.bc,
                "-o",
                str(pgo_obj),
            ],
            filter_feature_warnings=True,
        )
        run_checked(
            [
                args.zig,
                "cc",
                *target_flags,
                f"-mcpu={zig_cpu}",
                str(pgo_obj),
                str(tbprobe_obj),
                str(syzygy_obj),
                *final_link,
                "-o",
                str(output_path),
            ]
        )
    return 0


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    ap = argparse.ArgumentParser(description="Build a 64-byte-aligned LLVM PGO Manta executable from Zig bitcode.")
    ap.add_argument("--zig", required=True, help="Path to zig executable")
    ap.add_argument("--bc", required=True, help="Path to unoptimized Zig LLVM bitcode (--verbose-llvm-bc)")
    ap.add_argument("--tbprobe", required=True, help="Path to third_party/fathom/tbprobe.c")
    ap.add_argument("--syzygy-abi", required=True, help="Path to src/engine/syzygy_abi.c")
    ap.add_argument("--fathom-inc", required=True, help="Path to third_party/fathom include dir")
    ap.add_argument("--tier", required=True, help="Resolved Manta CPU tier")
    ap.add_argument("--arch", required=True, help="Target architecture (x86_64 or aarch64)")
    ap.add_argument("--os", required=True, help="Target OS tag (windows, linux, macos)")
    ap.add_argument("--output", required=True, help="Destination executable path")
    ap.add_argument("--train-depth", type=int, default=13, help="Bench depth for PGO training (default: 13)")
    ap.add_argument("--profile-in", default="", help="Optional existing .profdata to reuse without training")
    ap.add_argument("--profile-out", default="", help="Optional path to save merged .profdata")
    ap.add_argument("--clang", default=None, help="Explicit clang binary path")
    ap.add_argument("--llvm-profdata", default=None, help="Explicit llvm-profdata binary path")
    ap.add_argument("--zig-target", default="", help="Optional explicit -target triple for zig cc")
    ap.add_argument("--static", action="store_true", help="Link static musl CRT on Linux")
    return ap.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        return build_pgo(args)
    except Exception as error:
        print(f"pgo_driver: error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
