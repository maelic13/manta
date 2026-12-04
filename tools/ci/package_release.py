#!/usr/bin/env python3
"""Package, unpack, and verify Manta release archives across all 5 platforms.

Release archive contract (`docs/PLAN.md` A.2.4, `docs/PROCESS_MIGRATION.md` §7.2):
  - Windows: `manta-<version>-windows-{x64,arm64}.zip`
  - Linux:   `manta-<version>-linux-{x64,arm64}.tar.gz`
  - macOS:   `manta-<version>-macos-arm64.tar.gz`

Each archive contains a single top-level folder `manta-<version>-<os>-<arch>/`
holding exactly five files:
  1. `manta-<version>-<os>-<arch>[.exe]` (mode 0755 on Unix tarballs)
  2. `LICENSE`
  3. `LICENSE-Fathom`
  4. `README.md`
  5. `CHANGELOG.md`
"""

from __future__ import annotations

import argparse
import hashlib
import os
import pathlib
import stat
import sys
import tarfile
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[2]

PLATFORMS: tuple[tuple[str, str], ...] = (
    ("linux", "x64"),
    ("linux", "arm64"),
    ("windows", "x64"),
    ("windows", "arm64"),
    ("macos", "arm64"),
)

COMPANION_FILES: tuple[tuple[str, pathlib.PurePosixPath], ...] = (
    ("LICENSE", pathlib.PurePosixPath("LICENSE")),
    ("LICENSE-Fathom", pathlib.PurePosixPath("third_party/fathom/LICENSE")),
    ("README.md", pathlib.PurePosixPath("README.md")),
    ("CHANGELOG.md", pathlib.PurePosixPath("CHANGELOG.md")),
)


class PackageError(RuntimeError):
    pass


def folder_name(version: str, os_name: str, arch: str) -> str:
    if (os_name, arch) not in PLATFORMS:
        raise PackageError(f"unsupported platform: {os_name}-{arch}")
    return f"manta-{version}-{os_name}-{arch}"


def binary_filename(version: str, os_name: str, arch: str) -> str:
    folder = folder_name(version, os_name, arch)
    return f"{folder}.exe" if os_name == "windows" else folder


def archive_filename(version: str, os_name: str, arch: str) -> str:
    folder = folder_name(version, os_name, arch)
    ext = "zip" if os_name == "windows" else "tar.gz"
    return f"{folder}.{ext}"


def expected_members(folder: str, is_zip: bool) -> list[str]:
    bin_name = f"{folder}.exe" if is_zip else folder
    names = [f"{folder}/{bin_name}"]
    names.extend(f"{folder}/{dest_name}" for dest_name, _ in COMPANION_FILES)
    return sorted(names)


def _validate_safe_member(member_name: str) -> pathlib.PurePosixPath:
    posix = pathlib.PurePosixPath(member_name)
    if posix.is_absolute() or ".." in posix.parts:
        raise PackageError(f"unsafe archive member path: {member_name!r}")
    return posix


def package_archive(
    binary: pathlib.Path,
    version: str,
    os_name: str,
    arch: str,
    out_dir: pathlib.Path,
    repo_root: pathlib.Path = ROOT,
) -> pathlib.Path:
    if not binary.is_file():
        raise PackageError(f"binary not found: {binary}")
    folder = folder_name(version, os_name, arch)
    bin_name = binary_filename(version, os_name, arch)
    arch_name = archive_filename(version, os_name, arch)

    sources: list[tuple[str, pathlib.Path, int]] = [(f"{folder}/{bin_name}", binary, 0o755)]
    for dest_name, rel_src in COMPANION_FILES:
        src = repo_root / rel_src
        if not src.is_file():
            raise PackageError(f"required release file missing: {src}")
        sources.append((f"{folder}/{dest_name}", src, 0o644))
    sources.sort(key=lambda item: item[0])

    out_dir.mkdir(parents=True, exist_ok=True)
    archive_path = out_dir / arch_name

    if os_name == "windows":
        with zipfile.ZipFile(archive_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
            for arcname, src, mode in sources:
                info = zipfile.ZipInfo(arcname)
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = (stat.S_IFREG | mode) << 16
                zf.writestr(info, src.read_bytes())
    else:
        with tarfile.open(archive_path, "w:gz") as tf:
            for arcname, src, mode in sources:
                data = src.read_bytes()
                ti = tarfile.TarInfo(name=arcname)
                ti.size = len(data)
                ti.mode = mode
                ti.uid = 0
                ti.gid = 0
                ti.uname = ""
                ti.gname = ""
                import io

                tf.addfile(ti, io.BytesIO(data))

    return archive_path


def inspect_archive(archive_path: pathlib.Path) -> tuple[str, str]:
    """Validate archive structure and return `(folder, binary_member)`."""
    name = archive_path.name
    if name.endswith(".zip"):
        is_zip = True
        folder = name[: -len(".zip")]
    elif name.endswith(".tar.gz"):
        is_zip = False
        folder = name[: -len(".tar.gz")]
    else:
        raise PackageError(f"unsupported archive extension: {name}")

    want = expected_members(folder, is_zip)
    bin_member = f"{folder}/{folder}.exe" if is_zip else f"{folder}/{folder}"

    if is_zip:
        with zipfile.ZipFile(archive_path, "r") as zf:
            file_members: list[str] = []
            for info in zf.infolist():
                _validate_safe_member(info.filename)
                if info.is_dir():
                    continue
                file_members.append(info.filename)
    else:
        with tarfile.open(archive_path, "r:gz") as tf:
            file_members = []
            bin_mode: int | None = None
            for ti in tf.getmembers():
                _validate_safe_member(ti.name)
                if ti.isdir():
                    continue
                if not ti.isfile():
                    raise PackageError(f"{name}: unexpected non-regular entry {ti.name!r}")
                file_members.append(ti.name)
                if ti.name == bin_member:
                    bin_mode = ti.mode
            if bin_mode is None:
                raise PackageError(f"{name}: missing binary member {bin_member}")
            if (bin_mode & 0o111) != 0o111:
                raise PackageError(
                    f"{name}: binary {bin_member} mode {oct(bin_mode)} is not executable (want 0o755)"
                )

    got = sorted(file_members)
    if got != want:
        raise PackageError(f"{name}: archive members mismatch:\n  got:  {got}\n  want: {want}")
    return folder, bin_member


def unpack_archive(archive_path: pathlib.Path, dest_dir: pathlib.Path) -> pathlib.Path:
    if not archive_path.is_file():
        raise PackageError(f"archive not found: {archive_path}")
    _, bin_member = inspect_archive(archive_path)
    dest_dir.mkdir(parents=True, exist_ok=True)
    dest_root = dest_dir.resolve()

    if archive_path.name.endswith(".zip"):
        with zipfile.ZipFile(archive_path, "r") as zf:
            for info in zf.infolist():
                if info.is_dir():
                    continue
                rel = _validate_safe_member(info.filename)
                target = (dest_root / pathlib.Path(*rel.parts)).resolve()
                if dest_root not in target.parents:
                    raise PackageError(f"extracted path escapes destination: {info.filename!r}")
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(zf.read(info))
    else:
        with tarfile.open(archive_path, "r:gz") as tf:
            for ti in tf.getmembers():
                if ti.isdir():
                    continue
                rel = _validate_safe_member(ti.name)
                target = (dest_root / pathlib.Path(*rel.parts)).resolve()
                if dest_root not in target.parents:
                    raise PackageError(f"extracted path escapes destination: {ti.name!r}")
                target.parent.mkdir(parents=True, exist_ok=True)
                extracted = tf.extractfile(ti)
                if extracted is None:
                    raise PackageError(f"cannot read tar member {ti.name!r}")
                target.write_bytes(extracted.read())
                if os.name != "nt":
                    os.chmod(target, ti.mode & 0o777)

    bin_path = dest_root / pathlib.Path(*pathlib.PurePosixPath(bin_member).parts)
    if not bin_path.is_file():
        raise PackageError(f"extracted binary missing: {bin_path}")
    return bin_path


def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def verify_bundle(
    bundle_dir: pathlib.Path,
    version: str,
    expected_nodes: int,
    write_checksums: bool = False,
) -> list[str]:
    if not bundle_dir.is_dir():
        raise PackageError(f"bundle directory not found: {bundle_dir}")

    expected_archives = [archive_filename(version, os_name, arch) for os_name, arch in PLATFORMS]
    present_files = sorted(p.name for p in bundle_dir.iterdir() if p.is_file())
    present_archives = sorted(
        name for name in present_files if not name.endswith(".nodes") and name != "SHA256SUMS"
    )
    if present_archives != sorted(expected_archives):
        raise PackageError(
            f"bundle archives mismatch:\n  got:  {present_archives}\n  want: {sorted(expected_archives)}"
        )

    observed_nodes: set[int] = set()
    checksum_lines: list[str] = []
    for name in expected_archives:
        archive_path = bundle_dir / name
        inspect_archive(archive_path)
        nodes_path = bundle_dir / f"{name}.nodes"
        if not nodes_path.is_file():
            raise PackageError(f"missing fingerprint file: {nodes_path.name}")
        raw = nodes_path.read_text(encoding="ascii").strip()
        if not raw.isdigit():
            raise PackageError(f"{nodes_path.name}: non-integer node count {raw!r}")
        nodes = int(raw)
        observed_nodes.add(nodes)
        if nodes != expected_nodes:
            raise PackageError(
                f"{name}: bench fingerprint {nodes} differs from declared {expected_nodes}"
            )
        checksum_lines.append(f"{sha256_file(archive_path)}  {name}")

    if observed_nodes != {expected_nodes}:
        raise PackageError(f"bundle fingerprints disagree: {sorted(observed_nodes)}")

    if write_checksums:
        for name in expected_archives:
            (bundle_dir / f"{name}.nodes").unlink()
        (bundle_dir / "SHA256SUMS").write_bytes(("\n".join(checksum_lines) + "\n").encode("ascii"))

    return checksum_lines


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    p_pkg = sub.add_parser("package", help="Package a single platform release archive")
    p_pkg.add_argument("--binary", required=True, type=pathlib.Path)
    p_pkg.add_argument("--version", required=True)
    p_pkg.add_argument("--os", dest="os_name", required=True, choices=("windows", "linux", "macos"))
    p_pkg.add_argument("--arch", required=True, choices=("x64", "arm64"))
    p_pkg.add_argument("--out-dir", required=True, type=pathlib.Path)
    p_pkg.add_argument("--root", default=ROOT, type=pathlib.Path)

    p_unp = sub.add_parser("unpack", help="Unpack and validate a release archive")
    p_unp.add_argument("--archive", required=True, type=pathlib.Path)
    p_unp.add_argument("--dest", required=True, type=pathlib.Path)

    p_ver = sub.add_parser("verify-bundle", help="Verify all 5 release archives and fingerprints")
    p_ver.add_argument("--bundle-dir", required=True, type=pathlib.Path)
    p_ver.add_argument("--version", required=True)
    p_ver.add_argument("--expected-nodes", required=True, type=int)
    p_ver.add_argument("--write-checksums", action="store_true")

    args = parser.parse_args(argv)
    try:
        if args.command == "package":
            out = package_archive(
                args.binary, args.version, args.os_name, args.arch, args.out_dir, args.root
            )
            print(out.as_posix())
        elif args.command == "unpack":
            bin_path = unpack_archive(args.archive, args.dest)
            print(bin_path.as_posix())
        elif args.command == "verify-bundle":
            lines = verify_bundle(
                args.bundle_dir, args.version, args.expected_nodes, args.write_checksums
            )
            for line in lines:
                print(line)
            print(f"verified 5 archives at {args.expected_nodes} nodes")
    except PackageError as err:
        print(f"package_release: {err}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
