import pathlib
import sys
import tarfile
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import package_release
from package_release import PackageError


def make_fake_repo(root: pathlib.Path) -> pathlib.Path:
    (root / "third_party" / "fathom").mkdir(parents=True)
    (root / "LICENSE").write_text("GPL-3.0\n", encoding="utf-8")
    (root / "third_party" / "fathom" / "LICENSE").write_text("MIT\n", encoding="utf-8")
    (root / "README.md").write_text("# Manta\n", encoding="utf-8")
    (root / "CHANGELOG.md").write_text("# Changelog\n", encoding="utf-8")
    return root


class PackageReleaseTests(unittest.TestCase):
    def test_windows_zip_roundtrip_and_exact_members(self):
        with tempfile.TemporaryDirectory() as td:
            root = make_fake_repo(pathlib.Path(td) / "repo")
            fake_bin = pathlib.Path(td) / "manta.exe"
            fake_bin.write_bytes(b"MZ-fake-binary")
            out_dir = pathlib.Path(td) / "out"

            archive = package_release.package_archive(
                fake_bin, "1.3.0", "windows", "x64", out_dir, repo_root=root
            )
            self.assertEqual(archive.name, "manta-1.3.0-windows-x64.zip")

            unpacked_bin = package_release.unpack_archive(archive, pathlib.Path(td) / "unpacked")
            self.assertEqual(unpacked_bin.name, "manta-1.3.0-windows-x64.exe")
            self.assertEqual(unpacked_bin.read_bytes(), b"MZ-fake-binary")
            folder = unpacked_bin.parent
            self.assertTrue((folder / "LICENSE").is_file())
            self.assertTrue((folder / "LICENSE-Fathom").is_file())
            self.assertTrue((folder / "README.md").is_file())
            self.assertTrue((folder / "CHANGELOG.md").is_file())

    def test_unix_tarball_preserves_exec_bit_and_verifies_bundle(self):
        with tempfile.TemporaryDirectory() as td:
            root = make_fake_repo(pathlib.Path(td) / "repo")
            bundle = pathlib.Path(td) / "bundle"
            fake_bin = pathlib.Path(td) / "manta"
            fake_bin.write_bytes(b"\x7fELF-fake")

            for os_name, arch in package_release.PLATFORMS:
                archive = package_release.package_archive(
                    fake_bin, "1.3.0", os_name, arch, bundle, repo_root=root
                )
                (bundle / f"{archive.name}.nodes").write_bytes(b"355879\n")

            lines = package_release.verify_bundle(bundle, "1.3.0", 355879, write_checksums=True)
            self.assertEqual(len(lines), 5)
            self.assertTrue((bundle / "SHA256SUMS").is_file())
            self.assertEqual(list(bundle.glob("*.nodes")), [])

    def test_non_executable_tarball_rejected(self):
        with tempfile.TemporaryDirectory() as td:
            tar_path = pathlib.Path(td) / "manta-1.3.0-linux-x64.tar.gz"
            folder = "manta-1.3.0-linux-x64"
            with tarfile.open(tar_path, "w:gz") as tf:
                import io

                for member in package_release.expected_members(folder, is_zip=False):
                    ti = tarfile.TarInfo(name=member)
                    ti.size = 1
                    ti.mode = 0o644
                    tf.addfile(ti, io.BytesIO(b"x"))
            with self.assertRaises(PackageError) as ctx:
                package_release.inspect_archive(tar_path)
            self.assertIn("not executable", str(ctx.exception))

    def test_path_traversal_and_extra_files_rejected(self):
        with tempfile.TemporaryDirectory() as td:
            zip_path = pathlib.Path(td) / "manta-1.3.0-windows-x64.zip"
            with zipfile.ZipFile(zip_path, "w") as zf:
                zf.writestr("../escape.txt", "bad")
            with self.assertRaises(PackageError):
                package_release.inspect_archive(zip_path)

            zip_extra = pathlib.Path(td) / "manta-1.3.0-windows-arm64.zip"
            folder = "manta-1.3.0-windows-arm64"
            with zipfile.ZipFile(zip_extra, "w") as zf:
                for member in package_release.expected_members(folder, is_zip=True):
                    zf.writestr(member, "ok")
                zf.writestr(f"{folder}/EXTRA.txt", "nope")
            with self.assertRaises(PackageError):
                package_release.inspect_archive(zip_extra)

    def test_bundle_rejects_disagreeing_fingerprint(self):
        with tempfile.TemporaryDirectory() as td:
            root = make_fake_repo(pathlib.Path(td) / "repo")
            bundle = pathlib.Path(td) / "bundle"
            fake_bin = pathlib.Path(td) / "manta"
            fake_bin.write_bytes(b"bin")
            for idx, (os_name, arch) in enumerate(package_release.PLATFORMS):
                archive = package_release.package_archive(
                    fake_bin, "1.3.0", os_name, arch, bundle, repo_root=root
                )
                nodes = 355879 if idx != 2 else 999999
                (bundle / f"{archive.name}.nodes").write_bytes(f"{nodes}\n".encode("ascii"))
            with self.assertRaises(PackageError):
                package_release.verify_bundle(bundle, "1.3.0", 355879)


if __name__ == "__main__":
    unittest.main()
