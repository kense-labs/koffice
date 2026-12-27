"""Exercise archive verification on tiny, disposable SDK trees."""
import io
from pathlib import Path
import tarfile
import tempfile
import unittest

from sdk_package import LIBRARY, archive, inventory, unpack_verified


class DeliveryTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.base = Path(folder.name)
        self.source = self.base / "source"
        (self.source / "lib").mkdir(parents=True)
        (self.source / LIBRARY).write_bytes(b"library")
        (self.source / "README.md").write_bytes(b"readme")
        self.files = inventory(self.source)
        self.bundle = self.base / "package.tar.gz"

    def test_deterministic_roundtrip(self):
        second = self.base / "repacked.tar.gz"
        archive(self.source, self.bundle, self.files)
        (self.source / LIBRARY).chmod(0o755)
        archive(self.source, second, dict(reversed(list(self.files.items()))))
        self.assertEqual(second.read_bytes(), self.bundle.read_bytes())
        root = self.base / "unpacked"
        unpack_verified(self.bundle, root, self.files)
        self.assertEqual(inventory(root), self.files)
        self.assertEqual((root / LIBRARY).stat().st_mode & 0o777, 0o755)
        self.assertEqual((root / "README.md").stat().st_mode & 0o777, 0o644)

    def test_only_requested_tools_are_executable(self):
        tools = {"bin/ledger-client"}
        (self.source / "bin").mkdir()
        (self.source / "bin/ledger-client").write_bytes(b"client")
        files = inventory(self.source)
        archive(self.source, self.bundle, files, tools)
        with self.assertRaisesRegex(RuntimeError, "Mode mismatch"):
            unpack_verified(self.bundle, self.base / "wrong", files)
        root = self.base / "unpacked"
        unpack_verified(self.bundle, root, files, tools)
        self.assertEqual((root / "bin/ledger-client").stat().st_mode & 0o777, 0o755)
        self.assertEqual((root / LIBRARY).stat().st_mode & 0o777, 0o644)

    def test_changed_bytes_and_missing_entries(self):
        for name in ("changed", "missing"):
            with self.subTest(name=name):
                (self.source / LIBRARY).write_bytes(b"other")
                if name == "missing":
                    (self.source / LIBRARY).unlink()
                archive(self.source, self.bundle, inventory(self.source))
                with self.assertRaisesRegex(RuntimeError, "differs"):
                    unpack_verified(self.bundle, self.base / name, self.files)

    def test_reject_bad_paths_links_modes_and_duplicates(self):
        for i, (path, kind, mode, count) in enumerate((
            ("README.md", tarfile.REGTYPE, 0o644, 1),
            ("koffice/../outside", tarfile.REGTYPE, 0o644, 1),
            ("koffice/README.md", tarfile.SYMTYPE, 0o644, 1),
            ("koffice/README.md", tarfile.REGTYPE, 0o755, 1),
            ("koffice/README.md", tarfile.REGTYPE, 0o644, 2),
        )):
            with self.subTest(path=path, kind=kind, mode=mode, count=count):
                with tarfile.open(self.bundle, "w:gz") as tar:
                    entry = tarfile.TarInfo(path)
                    entry.type, entry.mode = kind, mode
                    for _ in range(count):
                        tar.addfile(entry, io.BytesIO())
                with self.assertRaises((RuntimeError, FileExistsError)) as failure:
                    unpack_verified(self.bundle, self.base / str(i), self.files)
                self.assertNotIn("differs", str(failure.exception))
                self.assertFalse((self.base / "outside").exists())


if __name__ == "__main__":
    unittest.main()
