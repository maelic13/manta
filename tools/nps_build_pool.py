#!/usr/bin/env python3
"""Build N independent Zig PGO (or plain) binaries of one tier for pooled NPS reads.

Portable Python port of Rarog's `tools/nps_build_pool.ps1` adapted for Zig/Manta.
Empirical check (A.4.3) showed independent Zig `-Dpgo=true` builds produce
distinct `.profdata` and distinct instructions (`code_compare.py`: 5 differing
chunks), so PGO builds must be pooled across independent builds and refused if
two copies hash identically.

For `--no-pgo` plain builds, copies are checked for PE content identity (zeroing
link timestamps/checksum) and kept as N copies so `nps_read.py` still smooths
per-process OS variance.

Usage:
    python tools/nps_build_pool.py --tier pext --out-dir local/tools/pools/head \\
        --expect-fingerprint <bench13_nodes> [--builds 4] [--no-pgo]
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import pathlib
import shutil
import struct
import subprocess
import sys
import tempfile

TOOLS_DIR = pathlib.Path(__file__).resolve().parent
REPO_ROOT = TOOLS_DIR.parent
sys.path.insert(0, str(TOOLS_DIR))
import harness_common as hc  # noqa: E402


def pe_content_hash(path: pathlib.Path) -> str:
    """SHA-256 of a PE image with link timestamps and checksum zeroed (non-PE falls back to raw SHA-256)."""
    data = bytearray(path.read_bytes())
    if len(data) >= 0x40 and data[:2] == b"MZ":
        pe = struct.unpack_from("<I", data, 0x3C)[0]
        if pe + 24 + 68 <= len(data) and data[pe : pe + 4] == b"PE\x00\x00":
            data[pe + 8 : pe + 12] = b"\x00\x00\x00\x00"  # COFF TimeDateStamp
            data[pe + 24 + 64 : pe + 24 + 68] = b"\x00\x00\x00\x00"  # OptionalHeader CheckSum
    return hashlib.sha256(data).hexdigest().upper()


def git_info(repo_root: pathlib.Path) -> tuple[str, bool]:
    sha = subprocess.run(
        ["git", "-C", str(repo_root), "rev-parse", "HEAD"], capture_output=True, text=True, check=True
    ).stdout.strip()
    dirty = bool(
        subprocess.run(
            ["git", "-C", str(repo_root), "status", "--porcelain"], capture_output=True, text=True, check=True
        ).stdout.strip()
    )
    return sha, dirty


def zig_version_string() -> str:
    return subprocess.run(["zig", "version"], capture_output=True, text=True, check=True).stdout.strip()


def validate_build_args(raw_args: list[str] | None) -> list[str]:
    out: list[str] = []
    for item in raw_args or []:
        cleaned = item.strip()
        if not cleaned.startswith("-D") or len(cleaned) < 3 or any(ch.isspace() for ch in cleaned):
            raise hc.HarnessError(f"Invalid --build-arg {item!r}: expected a single Zig -D option (e.g. -Deval-rebuild=true).")
        out.append(cleaned)
    return out


def build_pool(args: argparse.Namespace) -> int:
    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    sha, dirty = git_info(REPO_ROOT)
    if dirty and not args.allow_dirty:
        raise hc.HarnessError(
            "working tree is dirty - refusing to build an unidentifiable pool (--allow-dirty to override locally)"
        )
    if dirty:
        print("WARNING: DIRTY TREE - this pool is not reproducible and must not back a recorded result", file=sys.stderr)

    zig_ver = zig_version_string()
    extra_build_args = validate_build_args(args.build_args)
    ext = ".exe" if sys.platform == "win32" else ""
    tier = args.tier
    pgo = not args.no_pgo
    rows: list[tuple[str, str]] = []
    seen_hashes: set[str] = set()
    plain_content_hash: str | None = None

    for idx in range(1, args.builds + 1):
        with tempfile.TemporaryDirectory(prefix=f"manta_pool_{tier}_{idx}_") as tmp_cache:
            build_cmd = [
                "zig",
                "build",
                f"-Dtier={tier}",
                f"--cache-dir",
                tmp_cache,
            ]
            if pgo:
                build_cmd.append("-Dpgo=true")
            if args.tune:
                build_cmd.append("-Dtune=true")
            build_cmd.extend(extra_build_args)
            print(f"[{idx}/{args.builds}] {' '.join(build_cmd)}")
            res = subprocess.run(build_cmd, cwd=str(REPO_ROOT), check=False)
            if res.returncode != 0:
                raise hc.HarnessError(f"zig build failed on copy {idx} (exit {res.returncode})")

        built = REPO_ROOT / "zig-out" / "bin" / f"manta{ext}"
        if not built.is_file():
            raise hc.HarnessError(f"Expected built binary at {built}")
        dest_name = f"{tier}-{idx}{ext}"
        dest = out_dir / dest_name
        shutil.copy2(built, dest)

        raw_sha = hc.file_sha256(dest)
        if pgo:
            if raw_sha in seen_hashes:
                raise hc.HarnessError(
                    f"{dest_name} hashed identically to an earlier PGO copy ({raw_sha[:12]}); "
                    "PGO profile did not vary across builds"
                )
        else:
            content_sha = pe_content_hash(dest)
            if plain_content_hash is None:
                plain_content_hash = content_sha
            elif content_sha != plain_content_hash:
                raise hc.HarnessError(
                    f"Non-PGO build {dest_name} differed in content hash ({content_sha[:12]} vs {plain_content_hash[:12]})"
                )
        seen_hashes.add(raw_sha)

        bench = hc.run_manta_bench(dest, depth=args.depth, repeats=1)
        if bench["nodes"] != args.expect_fingerprint:
            raise hc.HarnessError(
                f"{dest_name} benched {bench['nodes']} at depth {args.depth}, expected {args.expect_fingerprint}"
            )
        print(f"  {dest_name}: sha256 {raw_sha[:12]}... bench {args.depth} = {bench['nodes']} ({bench['nps']:,} nps)")
        rows.append((raw_sha, dest_name))

    manifest_path = out_dir / f"manifest-{tier}.txt"
    lines = [
        f"tier        : {tier}",
        f"pgo         : {pgo}",
        f"tune        : {args.tune}",
        f"build_args  : {' '.join(extra_build_args) if extra_build_args else 'none'}",
        f"builds      : {args.builds}",
        f"depth       : {args.depth}",
        f"fingerprint : {args.expect_fingerprint}",
        f"git_sha     : {sha}",
        f"git_dirty   : {dirty}",
        f"zig         : {zig_ver}",
        f"created_utc : {datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')}",
        "",
        *[f"{digest}  {name}" for digest, name in rows],
    ]
    manifest_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"Pool manifest written: {manifest_path}")
    return 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument(
        "--tier",
        required=True,
        choices=("base", "sse42", "avx2", "pext", "avx512", "universal", "native", "arm64"),
    )
    ap.add_argument("--builds", type=int, default=4)
    ap.add_argument("--out-dir", required=True, type=pathlib.Path)
    ap.add_argument("--expect-fingerprint", required=True, type=int)
    ap.add_argument("--depth", type=int, default=13)
    ap.add_argument("--no-pgo", action="store_true")
    ap.add_argument("--tune", action="store_true")
    ap.add_argument(
        "--build-arg",
        action="append",
        default=[],
        dest="build_args",
        help="Extra Zig -D build option (repeatable, e.g. --build-arg=-Deval-rebuild=true)",
    )
    ap.add_argument("--allow-dirty", action="store_true")
    args = ap.parse_args(argv)
    if args.builds < 2:
        raise SystemExit("--builds must be at least 2 for pooled spread.")
    try:
        return build_pool(args)
    except hc.HarnessError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
