"""Exercise real file inputs, exact byte bounds, and failure without publication."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
CLI = Path(os.environ.get("KOFFICE_CLI", ROOT / "target/bin/koffice")).resolve()
MIB = 1024 * 1024


class InputLimits(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="KOffice 输入 ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.doc = self.root / "合同 文件.docx"
        self.plan = self.root / "操作 JSON.json"
        self.book = self.root / "月报.xlsx"
        self.output = self.root / "新文件.docx"
        self.invoke("create", self.doc)
        self.invoke("create", self.book)
        self.original = self.doc.read_bytes()
        self.spreadsheet = self.book.read_bytes()

    def invoke(self, *args, error=None):
        proc = subprocess.run([CLI, *args, "--json"], cwd=self.root, stdin=subprocess.DEVNULL,
                              capture_output=True, timeout=20)
        payload = json.loads(proc.stdout)
        self.assertEqual(proc.returncode, int(error is not None), (args, proc.stderr[:256], str(payload)[:400]))
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertEqual(payload["ok"], error is None)
        if error:
            self.assertEqual(payload["error"]["code"], "use." + error)
            self.assertEqual(self.doc.read_bytes(), self.original)
            self.assertEqual(self.book.read_bytes(), self.spreadsheet)
            self.assertFalse(self.output.exists())
            return payload["error"]
        return payload["data"]

    def test_accept_exact_batch_limit_reject_one_more_byte(self):
        request = {"schemaVersion": 1, "mutations": [{"operation": "add-paragraph", "parent": "/body", "text": "甲"}]}
        raw = json.dumps(request, ensure_ascii=False).encode("utf-8")
        self.plan.write_bytes(raw.ljust(8 * MIB, b" "))
        args = ["batch", self.doc, "--input", self.plan, "--output", self.output]
        receipt = self.invoke(*args)
        self.assertEqual(receipt["result"], {"applied": 1, "paths": ["/body/p[1]"]})
        self.assertEqual(self.invoke("get", self.output, "/body/p[1]")["node"]["text"], "甲")
        self.output.unlink()
        with self.plan.open("ab") as out:
            out.write(b"\n")
        self.invoke(*args, error="office.batch_input_too_large")

    def test_oversized_raw_template_csv_and_packages(self):
        with self.plan.open("wb") as out:
            out.truncate(8 * MIB + 1)
        self.invoke("raw-set", self.doc, "/word/document.xml", "--input", self.plan, "--output", self.output,
                    error="office.raw_input_too_large")
        self.invoke("merge", self.doc, self.output, "--data", "@" + self.plan.name, error="office.template_data_limit")
        self.invoke("import", self.book, "/Sheet1", self.plan, "--format", "csv",
                    error="office.spreadsheet_import_input_too_large")
        package = self.root / "超出上限.docx"
        with package.open("wb") as out:
            out.truncate(20 * MIB + 1)
        self.invoke("get", package, "/body", error="office.package_invalid")
        self.assertEqual(package.stat().st_size, 20 * MIB + 1)

    def test_mismatched_options_never_insert_a_paragraph(self):
        for flag, value in (("--name", "Rows"), ("--rows", "1"), ("--columns", "2")):
            with self.subTest(flag=flag):
                self.invoke("add", self.doc, "/body", "--type", "paragraph", flag, value,
                            error="cli.invalid_usage")

    @unittest.skipUnless(hasattr(os, "mkfifo"), "requires a POSIX FIFO")
    def test_file_options_reject_unopened_pipes_without_waiting(self):
        os.mkfifo(self.plan)
        self.invoke("batch", self.doc, "--input", self.plan, error="office.file_read_failed")
        self.invoke("raw-set", self.doc, "/word/document.xml", "--input", self.plan, error="office.file_read_failed")
        self.invoke("merge", self.doc, self.output, "--data", "@" + self.plan.name, error="office.file_read_failed")
        self.invoke("get", self.plan, "/body", error="office.package_invalid")


if __name__ == "__main__":
    unittest.main()
