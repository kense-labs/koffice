"""Offline CLI provider tests. Each invocation uses a private temporary HOME."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
CLI = Path(os.environ.get("KOFFICE_CLI", ROOT / "target/bin/koffice-cli")).resolve()


def short_write():
    # Limit only the child. A partial stage must never replace the old bytes.
    import resource
    signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
    resource.setrlimit(resource.RLIMIT_FSIZE, (512, 512))


@unittest.skipUnless(os.name == "posix", "provider currently requires POSIX file permissions")
class CompatibilityTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="KOffice 兼容 ")
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.root = self.home / ".koffice-compat"
        self.env = dict(HOME=str(self.home), USERPROFILE=str(self.home), PATH="/usr/bin:/bin",
                        TMPDIR=str(self.home), TEMP=str(self.home), TMP=str(self.home))

    def run_cli(self, *args, binary=CLI, error=None, limit=False, **flags):
        process = subprocess.run([binary, *args, "--json"], env={**self.env, **flags},
                                 cwd=self.home, capture_output=True, timeout=30,
                                 preexec_fn=short_write if limit else None)
        self.assertEqual(process.returncode, 1 if error else 0, process.stdout + process.stderr)
        result = json.loads(process.stdout)
        self.assertIs(result["ok"], error is None)
        if error:
            self.assertEqual(result["error"]["code"], error)
            return
        return result["data"]

    def install(self, **flags):
        return self.run_cli("compat", "install", **flags)

    def test_installed_program_creates_and_validates_document(self):
        self.assertFalse(self.run_cli("compat", "status")["available"])
        self.assertFalse(self.root.exists())
        info = self.install(ASTER_OFFLINE="OFF", ASTER_NO_AUTO_INSTALL="no", KOFFICE_NO_AUTO_INSTALL="0")
        binary = self.root / info["version"] / "koffice-cli"
        self.assertEqual(info["path"], str(binary))
        for item in (binary, binary.parent, self.root):
            self.assertEqual(item.stat().st_mode & 0o777, 0o700)
        doc = self.home / "原生组件.docx"
        self.run_cli("create", doc, binary=binary)
        self.assertTrue(doc.read_bytes().startswith(b"PK"))
        self.run_cli("validate", doc, binary=binary)
        self.assertEqual(info, self.run_cli("compat", "status", binary=binary))

    def test_policy_and_configuration_precedence(self):
        for value in ("", "ON", "1", "True"):
            self.install(error="use.office.auto_install_disabled", ASTER_NO_AUTO_INSTALL=value)
        self.install(error="use.first_use.policy_invalid", KOFFICE_NO_AUTO_INSTALL="permitted")
        self.install(error="use.office.install_root_invalid", HOME=".")
        self.assertFalse(self.root.exists())
        fake = self.home / "fake"
        fake.write_text("#!/bin/sh\ntouch invoked\n")
        fake.chmod(0o700)
        self.install(error="use.office.explicit_provider_invalid", KOFFICE_COMPAT_EXECUTABLE=str(fake),
                     ASTER_OFFICECLI_EXECUTABLE=str(CLI))
        self.assertFalse((self.home / "invoked").exists())
        info = self.install(ASTER_OFFICECLI_EXECUTABLE=str(CLI), ASTER_OFFLINE="true")
        self.assertEqual(info["source"], "environment")
        self.assertFalse(self.root.exists())

    def test_failed_repair_retains_previous_bytes_and_removes_stage(self):
        info = self.install()
        binary = Path(info["path"])
        binary.write_bytes(b"earlier build")
        previous = binary.stat()
        self.install(limit=True, error="use.office.install_failed")
        self.assertEqual(binary.read_bytes(), b"earlier build")
        self.assertEqual(previous.st_ino, binary.stat().st_ino)
        self.assertEqual(list(binary.parent.iterdir()), [binary])
        self.assertEqual(info, self.install())
        binary.chmod(0o600)
        self.assertFalse(self.run_cli("compat", "status")["available"])
        self.assertEqual(info, self.install())
        self.assertEqual(binary.stat().st_mode & 0o777, 0o700)
        self.assertEqual(binary.read_bytes(), CLI.read_bytes())

    def test_unsafe_directory(self):
        other = self.home / "isolated"
        other.mkdir(mode=0o700)
        self.root.symlink_to(other, target_is_directory=True)
        self.install(error="use.office.install_failed")
        self.assertEqual(list(other.iterdir()), [])
        self.root.unlink()
        self.root.mkdir(mode=0o755)
        self.root.chmod(0o755)
        self.install(error="use.office.install_failed")
        self.assertEqual(list(self.root.iterdir()), [])

    def test_parallel_installers(self):
        with ThreadPoolExecutor(max_workers=4) as pool:
            results = list(pool.map(lambda _: self.install(), range(4)))
        self.assertEqual(results, [results[0]] * len(results))
        binary = Path(results[0]["path"])
        self.assertEqual(binary.read_bytes(), CLI.read_bytes())
        self.assertEqual(list(binary.parent.iterdir()), [binary])


if __name__ == "__main__":
    unittest.main()
