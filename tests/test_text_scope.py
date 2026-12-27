"""Exercise the same scoped search and replacement contract on either native CLI."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from zipfile import ZipFile


ROOT = Path(__file__).resolve().parents[1]
CLI = Path(os.environ.get("KOFFICE_CLI", ROOT / "target/bin/koffice-cli")).resolve()
TEXT = "Q1 Q2 Q3"


class TextScopeTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.env = dict(PATH="/usr/bin:/bin", HOME=str(self.home), TMPDIR=str(self.home),
                        USERPROFILE=str(self.home), TEMP=str(self.home), TMP=str(self.home))

    def call(self, *args, error=None):
        before = {p.name: p.read_bytes() for p in self.home.iterdir()} if error else None
        p = subprocess.run([CLI, *args, "--json"], cwd=self.home, env=self.env, input=b"",
                           capture_output=True, timeout=15)
        self.assertEqual(p.returncode, int(bool(error)), (args, p.stderr, p.stdout[:400]))
        reply = json.loads(p.stdout)
        self.assertIs(reply["ok"], not error)
        if error:
            self.assertEqual(reply["error"]["code"], error)
            self.assertEqual({p.name: p.read_bytes() for p in self.home.iterdir()}, before)
            return reply["error"]
        return reply["data"]

    def exercise(self, source, first, second, target, part):
        # The identical text outside target must not be counted or rewritten.
        base = (self.home / source).read_bytes()
        found = self.call("find", source, target, "--find", "Q([1-3])", "--regex", "--limit", "2")
        self.assertEqual(found["result"], {
            "path": target, "mode": "regex", "matchCount": 3, "truncated": True,
            "matches": [{"occurrence": 1, "text": "Q1", "part": part},
                        {"occurrence": 2, "text": "Q2", "part": part}],
        })
        dest = "结果 " + source
        edit = self.call("set", source, target, "--find", "Q([1-3])", "--regex", "--occurrence", "2",
                         "--replace", "第${1}季 & <Q>", "--output", dest)
        self.assertEqual(edit["result"], {"path": target, "mode": "regex", "matchCount": 1, "changed": True,
                                          "changedParts": [part], "occurrence": 2})
        self.assertEqual((self.home / source).read_bytes(), base)
        self.assertEqual(self.call("get", dest, first)["node"]["text"], TEXT)
        self.assertEqual(self.call("get", dest, second)["node"]["text"], "Q1 第2季 & <Q> Q3")
        with ZipFile(self.home / source) as original, ZipFile(self.home / dest) as edited:
            self.assertEqual(set(original.namelist()), set(edited.namelist()))
            changed = [name for name in original.namelist() if original.read(name) != edited.read(name)]
            self.assertEqual(changed, [part.lstrip("/")])
        missing = self.call("set", source, target, "--find", "Q", "--occurrence", "4", "--replace", "bad",
                            error="use.office.text_occurrence_missing")
        self.assertEqual(missing["details"], {"matches": 3, "occurrence": 4})
        for pattern, code in [("a*", "text_regex_empty_match"), ("(", "text_regex_invalid")]:
            self.call("set", source, target, "--find", pattern, "--regex", "--replace", "bad",
                      error="use.office." + code)
        unchanged = self.call("set", source, target, "--find", "Q", "--replace", "Q")
        self.assertFalse(unchanged["result"]["changed"])
        self.assertEqual(unchanged["result"]["matchCount"], 3)
        self.assertEqual(unchanged["result"]["changedParts"], [])
        self.assertEqual((self.home / source).read_bytes(), base)

    def test_word_run(self):
        source = "notes.docx"
        self.call("create", source)
        # The initial paragraph count depends on the blank document template.
        a, b = [self.call("add", source, "/body", "--type", "paragraph", "--text", TEXT)["path"]
                for _ in range(2)]
        self.exercise(source, a, b, b + "/r[1]", "/word/document.xml")
        self.call("set", source, "/body/p[987]", "--find", "Q", "--replace", "bad",
                  error="use.office.node_not_found")

    def test_unicode_regex_occurrence(self):
        source = "正则.docx"
        self.call("create", source)
        content = "中文 １２３\u00a0Q4 🙂"
        path = self.call("add", source, "/body", "--type", "paragraph", "--text", content)["path"]
        for pattern, expected in [(r"\w+", ["中文", "１２３", "Q4"]), (r"\d+", ["１２３", "4"]),
                                  (r"[^\s]+", ["中文", "１２３", "Q4", "🙂"]),
                                  (r"[\s\S]", list(content)), (r"\xA0.", ["\u00a0Q"])]:
            found = self.call("find", source, path, "--find", pattern, "--regex")["result"]
            self.assertEqual([m["text"] for m in found["matches"]], expected, pattern)
        self.call("set", source, path, "--find", r"\w+", "--regex", "--occurrence", "1", "--replace", "EDIT")
        self.assertEqual(self.call("get", source, path)["node"]["text"], "EDIT １２３\u00a0Q4 🙂")

    def test_sheet_range(self):
        source = "book.xlsx"
        self.call("create", source)
        for addr in ("A1", "A2"):
            self.call("set", source, "/Sheet1/" + addr, "--text", TEXT)
        self.exercise(source, "/Sheet1/A1", "/Sheet1/A2", "/Sheet1/A2:B2", "/xl/worksheets/sheet1.xml")
        for addr, flag, value in [("C1", "--number", "123"), ("C2", "--formula", '"Q1"'), ("C3", "--bool", "true")]:
            self.call("set", source, "/Sheet1/" + addr, flag, value)
        result = self.call("find", source, "/Sheet1/C1:C4", "--find", ".+", "--regex")
        self.assertEqual(result["result"]["matchCount"], 0)
        self.call("set", source, "/Wrong/A1", "--find", "Q", "--replace", "bad",
                  error="use.office.node_not_found")

    def test_second_slide_table_paragraph(self):
        source = "slides.pptx"
        self.call("create", source)
        cells = []
        for _ in range(2):
            page = self.call("add", source, "/", "--type", "slide", "--text", TEXT)["path"]
            table = self.call("add", source, page, "--type", "table", "--rows", "1", "--columns", "1")["path"]
            cells.append(table + "/tr[1]/tc[1]")
            self.call("set", source, cells[-1], "--text", TEXT)
        self.exercise(source, cells[0], cells[1], cells[1] + "/paragraph[1]", "/ppt/slides/slide2.xml")
        result = self.call("set", source, "/", "--find", "Q2", "--replace", "new")
        self.assertEqual(result["result"]["matchCount"], 4)
        self.assertEqual(result["result"]["changedParts"], ["/ppt/slides/slide1.xml", "/ppt/slides/slide2.xml"])


if __name__ == "__main__":
    unittest.main()
