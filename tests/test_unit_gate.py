"""Runner controls must never make an incomplete suite eligible for release."""
from contextlib import redirect_stdout
import io
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import gate_unit


class UnitGateTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = root = Path(folder.name)
        for name in ("packages", "assets", "tests"):
            (root / name).mkdir()
        for name in ("k.kcl", "k.lock"):
            (root / name).write_text("test")
        (root / "tests/sample.k").write_text("fn test_first() {}\nfn test_second() {}\n")
        self.out = root / "target/verification/unit"
        self.out.mkdir(parents=True)
        (self.out / "report.json").write_text('{"ok":true}')
        (self.out / "tests.json").write_text('{"ok":true}')

    def run_gate(self, workers, **mock_file):
        with patch.object(gate_unit, "ROOT", self.root), patch.object(gate_unit, "k_compiler"), \
                patch.object(gate_unit, "tool_env"), patch.object(gate_unit.subprocess, "run"), \
                patch.dict(os.environ, KOFFICE_UNIT_WORKERS=workers), \
                patch.object(gate_unit, "_run_one_file", **mock_file):
            gate_unit.main()

    def test_invalid_concurrency_invalidates_old_evidence(self):
        for workers in ("0", "9", "invalid"):
            with self.subTest(workers=workers), self.assertRaises(ValueError):
                self.run_gate(workers)
            self.assertFalse((self.out / "report.json").exists())
            self.assertFalse((self.out / "tests.json").exists())

    def test_timeout_names_file_and_propagates(self):
        log = io.StringIO()
        with redirect_stdout(log), self.assertRaises(TimeoutError):
            self.run_gate("1", side_effect=TimeoutError("timeout"))
        self.assertIn("tests/sample.k", log.getvalue())
        self.assertFalse((self.out / "report.json").exists())

    def test_duplicate_test_cannot_replace_missing_test(self):
        duplicate = dict(ok=True, passed=2, failed=0, skipped=0, filtered_out=0,
                         tests=[dict(name="tests/sample.k::test_first")] * 2)
        with redirect_stdout(io.StringIO()), self.assertRaisesRegex(RuntimeError, "Unit test mismatch"):
            self.run_gate("1", return_value=duplicate)
        self.assertFalse((self.out / "report.json").exists())


if __name__ == "__main__":
    unittest.main()
