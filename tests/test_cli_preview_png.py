"""Verify image contents and receipts against real document edits."""
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import unittest
import zipfile
import zlib

CLI = Path(os.environ.get("KOFFICE_CLI", Path(__file__).resolve().parents[1] / "target/bin/koffice-cli")).resolve()


class PngPreview(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.doc = self.root / "本期 文件.docx"
        self.invoke("create", self.doc)

    def invoke(self, *args, error=None, cli=CLI):
        proc = subprocess.run([cli, *args, "--json"], cwd=self.root, capture_output=True,
                              encoding="utf-8", timeout=30, stdin=subprocess.DEVNULL)
        self.assertEqual(proc.returncode, int(error is not None), proc.stderr or proc.stdout)
        data = json.loads(proc.stdout)
        if error:
            self.assertEqual(data["error"]["code"], error)
        else:
            return data["data"]

    def capture(self, file, name, alias="png"):
        html = self.invoke("view", file, "html")["result"]["content"].encode()
        data = self.invoke("view", file, alias, "--output", name)
        self.assertEqual(data["view"], "screenshot")
        receipt = data["result"]
        raw = (self.root / name).read_bytes()
        self.assertEqual(receipt["kind"], {".docx": "word", ".pptx": "presentation",
                                           ".xlsx": "spreadsheet"}[file.suffix])
        self.assertEqual(receipt["outputPath"], name)
        self.assertEqual(receipt["mediaType"], "image/png")
        self.assertEqual(receipt["byteLength"], len(raw))
        self.assertEqual(receipt["sha256"], sha256(raw).hexdigest())
        self.assertEqual(receipt["sourceHtmlSha256"], sha256(html).hexdigest())
        self.assertGreaterEqual(receipt["rendererElapsedMs"], 0)
        self.assertEqual(raw[:8], b"\x89PNG\r\n\x1a\n")
        at = 8
        stream = bytearray()
        while at < len(raw):
            size, kind = struct.unpack_from(">I4s", raw, at)
            end = at + 8 + size
            self.assertEqual(zlib.crc32(raw[at+4:end]), struct.unpack_from(">I", raw, end)[0])
            if kind == b"IHDR":
                width, height, *spec = struct.unpack(">II5B", raw[at+8:end])
                self.assertEqual((width, height), (receipt["widthPx"], receipt["heightPx"]))
                self.assertEqual(spec, [8, 6, 0, 0, 0])
                self.assertTrue(0 < height <= 4096)
            elif kind == b"IDAT":
                stream.extend(raw[at+8:end])
            at = end + 4
        self.assertEqual(kind, b"IEND")
        pixels = zlib.decompress(stream)
        stride = 1 + width * 4
        self.assertEqual(len(pixels), stride * height)
        self.assertFalse(any(pixels[::stride]))
        return [pixels[y+1:y+stride] for y in range(0, len(pixels), stride)]

    def test_docx_text_and_prefixes(self):
        empty = self.capture(self.doc, "空白.png")
        self.invoke("add", self.doc, "/body", "--type", "paragraph", "--text", "预算 <&> sales")
        before = self.capture(self.doc, "预算 导出.PNG", "screenshot")
        self.assertNotEqual(before, empty)
        self.assertEqual(before, self.capture(self.doc, "alias.png"))
        with zipfile.ZipFile(self.doc) as package:
            parts = {name: package.read(name) for name in package.namelist()}
        xml = parts["word/document.xml"]
        self.assertIn(b"<w:t", xml)
        parts["word/document.xml"] = xml.replace(b"xmlns:w=", b"xmlns:word=")\
            .replace(b"<w:", b"<word:").replace(b"</w:", b"</word:").replace(b" w:", b" word:")
        renamed = self.root / "换前缀.docx"
        with zipfile.ZipFile(renamed, "w") as package:
            for key, content in parts.items():
                package.writestr(key, content)
        self.assertEqual(before, self.capture(renamed, "prefix.png"))
        self.invoke("add", self.doc, "/body", "--type", "paragraph", "--text", "综合成本" * 120)
        wrapped = self.capture(self.doc, "换行.png")
        self.assertGreater(len(wrapped), len(before))
        self.assertEqual(wrapped[:75], before[:75])
        self.assertEqual(wrapped[-1], before[-1])

    def test_missing_glyph_is_identifiable(self):
        self.invoke("add", self.doc, "/body", "--type", "paragraph", "--text", "\U0001fae0")
        original = self.capture(self.doc, "emoji.png")
        self.invoke("set", self.doc, "/body/p[1]", "--text", "[U+1FAE0]")
        self.assertEqual(original, self.capture(self.doc, "label.png"))

    def test_sheet_and_second_slide_change_pixels(self):
        book = self.root / "表.xlsx"
        self.invoke("create", book)
        self.invoke("set", book, "/Sheet1/A1", "--text", "蓝")
        blue = self.capture(book, "blue.png")
        self.invoke("set", book, "/Sheet1/A1", "--text", "绿")
        green = self.capture(book, "green.png")
        self.assertNotEqual(blue, green)
        self.assertEqual(blue[:80], green[:80])
        deck = self.root / "报告.pptx"
        self.invoke("create", deck)
        self.invoke("add", deck, "/", "--type", "slide", "--text", "Overview")
        self.invoke("add", deck, "/", "--type", "slide", "--text", "预算")
        before = self.capture(deck, "before.png")
        self.invoke("set", deck, "/slide[2]/shape[1]", "--text", "收入")
        after = self.capture(deck, "after.png")
        self.assertEqual(before[:140], after[:140])
        self.assertNotEqual(before[140:], after[140:])

    @unittest.skipIf(os.name == "nt", "Creating symlinks can require privileges on Windows")
    def test_dangling_link_is_an_existing_output(self):
        target = self.root / "link.png"
        missing = self.root / "missing.png"
        target.symlink_to(missing)
        self.invoke("view", self.doc, "png", "--output", target, error="use.office.screenshot_output_exists")
        self.assertTrue(target.is_symlink())
        self.assertFalse(missing.exists())

    def test_error_does_not_publish_file(self):
        target = self.root / "输出.png"
        args = ("view", self.doc, "png", "--output", target)
        detached = self.root / CLI.name
        shutil.copy2(CLI, detached)
        self.invoke(*args, cli=detached, error="use.office.screenshot_font_invalid")
        self.assertFalse(target.exists())
        fonts = self.root / "assets/fonts"
        fonts.mkdir(parents=True)
        (fonts / "noto-sans-regular.ttf").write_bytes(b"not a font")
        self.invoke(*args, cli=detached, error="use.office.screenshot_font_invalid")
        self.assertFalse(target.exists())
        self.invoke("view", self.doc, "png", "--output", "missing/file.png",
                    error="use.office.screenshot_output_failed")
        self.invoke("add", self.doc, "/body", "--type", "paragraph", "--text", "x\n" * 180)
        self.invoke(*args, error="use.office.screenshot_artifact_too_large")
        self.assertFalse(target.exists())
        self.doc.write_bytes(b"")
        self.invoke(*args, error="use.office.package_invalid")
        self.assertFalse(target.exists())


if __name__ == "__main__":
    unittest.main()
