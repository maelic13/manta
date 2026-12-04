#!/usr/bin/env python3
"""Stage and SHA-256-verify the pinned Colosseum CLI binary for Manta.

Reads `tools/colosseum/colosseum.pin.json` and ensures `tools/bin/colosseum-cli(.exe)`
matches the exact pinned SHA-256 and version. Can stage from a local verified
copy (`--copy-from`), or download the pinned release archive and verify both the
archive SHA-256 and extracted executable SHA-256.
"""

from __future__ import annotations

import argparse
import pathlib
import shutil
import sys
import tempfile
import urllib.request
import zipfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import harness_common as hc  # noqa: E402


def stage_colosseum(
    *,
    pin_path: pathlib.Path = hc.DEFAULT_COLOSSEUM_PIN,
    dest: pathlib.Path = hc.DEFAULT_COLOSSEUM_CLI,
    copy_from: pathlib.Path | None = None,
    check_only: bool = False,
) -> hc.ColosseumCliInfo:
    pin = hc.load_colosseum_pin(pin_path)
    expected_sha = str(pin["sha256"]).upper()

    if dest.is_file():
        actual = hc.file_sha256(dest)
        if actual == expected_sha:
            return hc.assert_colosseum_cli(dest, pin_path)
        if check_only:
            raise hc.HarnessError(
                f"Staged {dest} has SHA-256 {actual}, expected {expected_sha}."
            )

    if check_only:
        raise hc.HarnessError(f"Colosseum CLI not staged at {dest}.")

    dest.parent.mkdir(parents=True, exist_ok=True)
    if copy_from is not None:
        if not copy_from.is_file():
            raise hc.HarnessError(f"--copy-from file not found: {copy_from}")
        src_sha = hc.file_sha256(copy_from)
        if src_sha != expected_sha:
            raise hc.HarnessError(
                f"Source binary {copy_from} SHA-256 {src_sha} does not match pin {expected_sha}."
            )
        shutil.copy2(copy_from, dest)
        return hc.assert_colosseum_cli(dest, pin_path)

    archive = pin.get("archive")
    if not archive or not archive.get("url"):
        raise hc.HarnessError(f"{pin_path} does not specify a release archive URL.")

    with tempfile.TemporaryDirectory() as tmp_dir:
        zip_path = pathlib.Path(tmp_dir) / archive["asset"]
        print(f"Downloading {archive['url']} ...")
        urllib.request.urlretrieve(archive["url"], zip_path)
        zip_sha = hc.file_sha256(zip_path)
        if zip_sha != str(archive["sha256"]).upper():
            raise hc.HarnessError(
                f"Downloaded archive SHA-256 {zip_sha} does not match pinned {archive['sha256']}."
            )
        with zipfile.ZipFile(zip_path) as zf:
            members = [m for m in zf.namelist() if pathlib.PurePosixPath(m).name == dest.name]
            if not members:
                raise hc.HarnessError(f"Archive {archive['asset']} does not contain {dest.name}.")
            extracted = pathlib.Path(tmp_dir) / dest.name
            with zf.open(members[0]) as src, extracted.open("wb") as out:
                shutil.copyfileobj(src, out)
        bin_sha = hc.file_sha256(extracted)
        if bin_sha != expected_sha:
            raise hc.HarnessError(
                f"Extracted binary SHA-256 {bin_sha} does not match pinned {expected_sha}."
            )
        shutil.copy2(extracted, dest)

    return hc.assert_colosseum_cli(dest, pin_path)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pin", type=pathlib.Path, default=hc.DEFAULT_COLOSSEUM_PIN)
    parser.add_argument("--dest", type=pathlib.Path, default=hc.DEFAULT_COLOSSEUM_CLI)
    parser.add_argument("--copy-from", type=pathlib.Path, default=None, help="stage from a verified local binary")
    parser.add_argument("--check", action="store_true", help="verify staged binary without downloading")
    args = parser.parse_args(argv)
    try:
        info = stage_colosseum(
            pin_path=args.pin,
            dest=args.dest,
            copy_from=args.copy_from,
            check_only=args.check,
        )
        print(f"Staged OK: {info.path} ({info.version}, {info.sha256[:12]}...)")
        return 0
    except hc.HarnessError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
