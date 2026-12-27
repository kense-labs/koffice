"""Check byte locations in real PDF page text and original Markdown source."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
CLI = Path(os.environ.get("KOFFICE_CLI", ROOT / "target/bin/koffice")).resolve()


class FindSources(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="检索 资料 ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def command(self, *args, error=None):
        result = subprocess.run([CLI, *args, "--json"], cwd=self.root,
                                capture_output=True, timeout=20)
        payload = json.loads(result.stdout)
        self.assertEqual(result.returncode, int(error is not None), (args, payload, result.stderr[:200]))
        self.assertEqual(payload["schemaVersion"], 1)
        self.assertEqual(payload["ok"], error is None)
        if error:
            self.assertEqual(payload["error"]["code"], "use." + error, args)
            return payload["error"].get("details")
        return payload["data"]

    def find(self, path, *args, count, returned=None, scope="/"):
        original = path.read_bytes()
        result = self.command("find", path, *args)
        self.assertEqual(path.read_bytes(), original)
        if returned is None:
            returned = count
        hits = result["result"]["matches"]
        self.assertEqual(len(hits), returned)
        self.assertEqual(result, dict(
            operation="find-text", path=scope, matches=count, truncated=count > returned,
            result=dict(path=scope, mode="regex" if "--regex" in args else "literal",
                        matchCount=count, truncated=count > returned, matches=hits)))
        self.assertEqual([h["occurrence"] for h in hits], list(range(1, returned + 1)))
        return hits

    def test_markdown_exact_source_bytes(self):
        path = self.root / "笔记.MArKdOwN"
        raw = "# 😀\r\n* **甲乙** 甲乙\r\n`甲乙`".encode()
        path.write_bytes(raw)
        self.command("validate", path)
        hits = self.find(path, "--find", "甲乙", "--limit", "2", count=3, returned=2)
        self.assertEqual([h["offset"] for h in hits], [12, 21])
        self.assertEqual([h["length"] for h in hits], [6, 6])
        for hit in hits:
            self.assertEqual(hit["part"], "/")
            self.assertNotIn("pageIndex", hit)
            start = hit["offset"]
            self.assertEqual(raw[start:start + hit["length"]].decode(), hit["text"])
        hit, = self.find(path, "/", "--find", r"乙\r\n`甲", "--regex", count=1)
        self.assertEqual(hit["text"], "乙\r\n`甲")
        self.assertEqual(hit["length"], 9)
        self.find(path, "--find", "甲丙", count=0)
        details = self.command("find", path, "/page[1]", "--find", "甲", error="office.node_not_found")
        self.assertEqual(details, {"path": "/page[1]"})
        self.assertEqual(path.read_bytes(), raw)

    def test_pdf_fixture(self):
        pdf = self.root / "单页.PdF"
        pdf.write_bytes((ROOT / "verification/fixtures/pdf/page_01.pdf").read_bytes())
        hit, = self.find(pdf, "--find", "PDF", count=1)
        self.assertEqual(hit, dict(occurrence=1, text="PDF", part="/page[1]",
                                   pageIndex=0, offset=8, length=3))
        self.find(pdf, "--find", "pdf", count=0)
        for scope in ("/page[2]", "/page[0]", "/page[01]", "/page[1]/text", "/page[+1]", "/body"):
            details = self.command("find", pdf, scope, "--find", "PDF", error="office.node_not_found")
            self.assertEqual(details, {"path": scope})

    def test_exported_pdf_page_scopes(self):
        deck = self.root / "演示.pptx"
        pdf = self.root / "三 页.pdf"
        self.command("create", deck)
        for title in ("北京 😀 第1页", "台北 😀 第2页", "上海 😀 第3页"):
            self.command("add", deck, "/", "--type", "slide", "--text", title)
        self.assertEqual(self.command("export-pdf", deck, "-o", pdf)["pageCount"], 3)
        pages = self.find(pdf, "--find", ".+", "--regex", count=3)
        self.assertEqual([h["text"] for h in pages],
                         ["Slide 1 北京 😀 第1页", "Slide 2 台北 😀 第2页", "Slide 3 上海 😀 第3页"])
        hits = self.find(pdf, "--find", "😀", "--limit", "2", count=3, returned=2)
        self.assertEqual([(h["pageIndex"], h["offset"], h["length"]) for h in hits],
                         [(0, 15, 4), (1, 15, 4)])
        hits = self.find(pdf, "/", "--find", "第[0-9]页", "--regex", count=3)
        self.assertEqual([h["part"] for h in hits], ["/page[1]", "/page[2]", "/page[3]"])
        self.assertEqual([h["text"] for h in hits], ["第1页", "第2页", "第3页"])
        self.assertEqual([h["offset"] for h in hits], [20, 20, 20])
        hit, = self.find(pdf, "/page[2]", "--find", "台北", count=1, scope="/page[2]")
        self.assertEqual((hit["pageIndex"], hit["offset"], hit["length"]), (1, 8, 6))
        self.find(pdf, "/page[1]", "--find", "上海", count=0, scope="/page[1]")
        self.find(pdf, "--find", r"页\s*Slide", "--regex", count=0)

    def test_invalid_sources_and_search_limits(self):
        md = self.root / "notes.md"
        pdf = self.root / "broken.pdf"
        pdf.write_bytes(b"not a PDF")
        self.command("find", pdf, "--find", "PDF", error="office.pdf_invalid")
        self.command("find", md, "--find", "x", error="office.file_not_found")
        for raw in (b"x\x00", b"x\xff"):
            md.write_bytes(raw)
            self.command("find", md, "--find", "x", error="office.markdown_invalid")
        md.write_bytes(b"x" * 201)
        self.find(md, "--find", "x", count=201, returned=50)
        self.find(md, "--find", "x", "--limit", "200", count=201, returned=200)
        self.command("find", md, "--find", "x", "--limit", "201", error="cli.invalid_usage")
        self.command("find", md, "--find", "(", "--regex", error="office.text_regex_invalid")
        self.command("find", md, "--find", "x*", "--regex", error="office.text_regex_empty_match")
        md.write_bytes(b"x" * 100001)
        self.command("find", md, "--find", "x", error="office.text_replacement_limit")
        with md.open("wb") as out:
            out.truncate(128 * 1024 * 1024 + 1)
        self.command("find", md, "--find", "x", error="office.file_too_large")


if __name__ == "__main__":
    unittest.main()
