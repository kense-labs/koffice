"""Exercise the desktop binary on disposable UTF-8 text files."""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

from toolchain import ROOT, require_current_build


class DesktopText(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        require_current_build()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)

    def desktop(self, paths, actions, error=None):
        script = self.work / "actions.json"
        state = self.work / "state.json"
        script.write_text(json.dumps(actions, ensure_ascii=False), encoding="utf-8")
        cmd = [ROOT / "target/bin/koffice"]
        for path in paths:
            cmd.extend(["--open", path])
        proc = subprocess.run(cmd + ["--script", script, "--output-state", state],
                              capture_output=True, text=True, timeout=30)
        if error:
            self.assertEqual(proc.returncode, 1, proc.stderr)
            self.assertIn(error, proc.stderr)
            return
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(state.read_bytes())

    def test_same_session_history_and_preservation(self):
        table = self.work / "报 表.CSV"
        note = self.work / "合同.TXT"
        table.write_bytes(b'\xef\xbb\xbf001,"a,b",\r\n"two\r\nlines",=A1,3')
        note.write_bytes("原文\r\n第二行".encode("utf-8-sig"))
        saved = self.desktop([table, note], [
            dict(action="ime_commit", text="附录"), dict(action="switch_tab", index=0),
            dict(action="set_cell", row=0, col=2, text='say "hi"'),
            dict(action="save"), dict(action="set_cell", row=1, col=2, text="new"),
            dict(action="shortcut", key="z"), dict(action="shortcut", key="y"),
            dict(action="switch_tab", index=1), dict(action="save"),
            dict(action="switch_tab", index=0), dict(action="save")])
        self.assertEqual(saved["saveCount"], 2)
        self.assertFalse(saved["dirty"])
        self.assertEqual(note.read_bytes(), "原文\r\n第二行\r\n附录\r\n".encode("utf-8-sig"))
        self.assertEqual(table.read_bytes(), b'\xef\xbb\xbf001,"a,b","say ""hi"""\r\n"two\r\nlines",=A1,"new"')

    def test_expand_empty_and_reopen(self):
        path = self.work / "表.tsv"
        path.write_bytes(b"")
        self.desktop([path], [dict(action="set_cell", row=2, col=2, text="0001"), dict(action="save")])
        self.desktop([path], [dict(action="select_cell", row=0, col=1),
                              dict(action="ime_commit", text="=1+2"), dict(action="save")])
        self.assertEqual(path.read_bytes(), b'\t"=1+2"\n\n\t\t"0001"')

    def test_html_append_and_undo_saved_edit(self):
        path = self.work / "测试.htm"
        raw = b"<html><body><p></p></body></html>"
        path.write_bytes(raw)
        self.desktop([path], [dict(action="ime_commit", text="<script>&"),
                              dict(action="save")])
        self.assertEqual(path.read_bytes(), raw.replace(b"</body>", b"<p>&lt;script&gt;&amp;</p></body>"))
        before = path.read_bytes()
        self.desktop([path], [dict(action="ime_commit", text="extra"), dict(action="save"),
                              dict(action="shortcut", key="z"), dict(action="save")])
        self.assertEqual(path.read_bytes(), before)

    def test_legacy_sheet_history(self):
        for ext in ("xls", "ods"):
            with self.subTest(ext=ext):
                path = self.work / ("地 区." + ext)
                raw = (ROOT / "verification/fixtures/text" / ("list." + ext)).read_bytes()
                path.write_bytes(raw)
                edit = dict(action="set_cell", row=1, col=1, text="杭州")
                save = dict(action="save")
                state = self.desktop([path], [edit, save, dict(action="shortcut", key="z"), save])
                self.assertEqual(state["saveCount"], 2)
                self.assertEqual(path.read_bytes(), raw)
                self.desktop([path], [edit, dict(action="shortcut", key="z"), dict(action="shortcut", key="y"), save])
                changed = path.read_bytes()
                self.assertNotEqual(changed, raw)
                self.assertEqual(self.desktop([path], [])["sheetCount"], 1)
                for rejected in [dict(action="set_cell", row=1, col=1, formula="A1"),
                                 dict(action="set_cell", row=5, col=5, text="out")]:
                    self.desktop([path], [rejected, save], "invalid_text_file_edit")
                    self.assertEqual(path.read_bytes(), changed)

    def test_xls_unsupported_and_truncated(self):
        path = self.work / "旧.xls"
        raw = (ROOT / "verification/fixtures/text/list.xls").read_bytes()
        path.write_bytes(raw)
        self.desktop([path], [dict(action="set_cell", row=1, col=1, text="无法等长替换"),
                              dict(action="save")], "invalid_text_file_edit")
        self.assertEqual(path.read_bytes(), raw)
        for damaged in [raw[:512], raw[:-512], raw[:76] + b"\xff"*4 + raw[80:],
                        raw[:1028] + b"\x01\x00\x00\x00" + raw[1032:],
                        raw.replace(b"\x04\x02\x0d\x00", b"\x06\x00\x0d\x00")]:
            path.write_bytes(damaged)
            self.desktop([path], [dict(action="save")], "document_parse_failed")
            self.assertEqual(path.read_bytes(), damaged)

    def test_ods_rejects_unsupported_structures(self):
        path = self.work / "原件.ods"
        with ZipFile(ROOT / "verification/fixtures/text/list.ods") as book:
            parts = {k: book.read(k) for k in book.namelist()}
        for a, b in [(b"<table:table-row>", b'<table:table-row table:number-rows-repeated="5">'),
                     (b"<table:table-cell ", b'<table:table-cell table:formula="of:=1" '),
                     (b"<table:table ", b'<table:table table:protected="true" '),
                     (b"<text:p>", b"<text:p><text:span/>")]:
            with ZipFile(path, "w", compression=ZIP_DEFLATED) as out:
                for k, data in parts.items():
                    out.writestr(k, data.replace(a, b, 1) if k == "content.xml" else data)
            before = path.read_bytes()
            self.desktop([path], [dict(action="save")], "document_parse_failed")
            self.assertEqual(path.read_bytes(), before)

    def test_invalid_files_unchanged(self):
        for ext, raw in [("txt", b"abc\x00"), ("txt", b"\xff"), ("csv", b'"unterminated'),
                         ("csv", b'a,"b"x'), ("tsv", b'a"b'), ("csv", b"x"*2049),
                         ("html", b"<html><body><p><b>complex</b></p></body></html>"),
                         ("htm", b"<html><body><script>bad</script></body></html>")]:
            with self.subTest(ext=ext, sample=raw[:20]):
                path = self.work / ("bad." + ext)
                path.write_bytes(raw)
                self.desktop([path], [dict(action="save")], "document_parse_failed")
                self.assertEqual(path.read_bytes(), raw)


if __name__ == "__main__":
    unittest.main()
