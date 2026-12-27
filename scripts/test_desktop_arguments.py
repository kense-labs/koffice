"""Direct launch through koffice must check all flags before opening or writing files."""
import argparse
import json
from hashlib import sha256
from pathlib import Path
import subprocess
import tempfile
import unittest


class DesktopArguments(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="KOffice 启动 ")
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name)

    def run_app(self, *args):
        return subprocess.run([APP, *args], cwd=self.work, capture_output=True, timeout=30)

    def data(self, *args):
        result = self.run_app(*args)
        self.assertEqual(result.returncode, 0, result.stderr or result.stdout)
        reply = json.loads(result.stdout)
        self.assertTrue(reply["ok"])
        return reply

    def test_reject_invalid_launch_before_any_effect(self):
        source = self.work / "source.md"
        source.write_bytes(b"# Title\n")
        for args in [
                ("--typo",), ("--output", "out.md", "create", "source.md"),
                ("--open",), ("--open", ""), ("--open", "--script", "missing"),
                ("--width", "0"), ("--height", "-3"), ("--width", "six"),
                ("--dpr", "3"), ("--width", "100", "--width", "200"),
                ("--gui-max-frames", "-1"), ("--surface", "unknown"), ("--theme", "purple"),
                ("--open", source, "--output-state", "out.json", "--typo"),
                ("--open", source, "--output-state", "out.json", "--output-state", "copy.json"),
                ("--home", "--library"), ("--library", "garbage"),
                ("--script", "ignored.json"), ("--output-state", "ignored.json"),
                ("--create-template", "blank-markdown", "new.md", "--home"),
                ("--open", source, "--room-port", "70000"),
                ("--open", source, "--room-bind", "127.0.0.1"),
                ("--open", source, "--headless-capture", "out.png", "--dpr", "2", "--width", "2049")]:
            with self.subTest(args=args):
                result = self.run_app(*args, "--json")
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertFalse(result.stderr)
                reply = json.loads(result.stdout)
                self.assertEqual(reply["schemaVersion"], 1)
                self.assertIs(reply["ok"], False)
                self.assertEqual(reply["error"]["code"], "use.cli.invalid_usage")
                self.assertEqual(list(self.work.iterdir()), [source])
                self.assertEqual(source.read_bytes(), b"# Title\n")

    def test_export_paths_must_be_disjoint_from_workspace(self):
        source = self.work / "原 件.md"
        source.write_bytes(b"# Original\n")
        script = self.work / "script.json"
        script.write_bytes(b"[]")
        second = self.work / "other.md"
        second.write_bytes(b"# Other\n")
        nested = self.work / "child"
        nested.mkdir()
        for args in [
                ("--output-state", "./原 件.md"),
                ("--headless-capture", source),
                ("--headless-capture", nested / ".." / second.name),
                ("--output-state", second),
                ("--headless-capture", "new", "--output-state", "./new"),
                ("--output-state", "new", "--headless-capture", nested / ".." / "new"),
                ("--output-state", script), ("--headless-capture", script)]:
            with self.subTest(args=args):
                result = self.run_app("--open", source, "--open", second, "--script", script, *args, "--json")
                self.assertEqual(result.returncode, 2, result.stdout)
                self.assertEqual(json.loads(result.stdout)["error"]["code"], "use.cli.invalid_usage")
                self.assertFalse((self.work / "new").exists())
                self.assertEqual(source.read_bytes(), b"# Original\n")
                self.assertEqual(second.read_bytes(), b"# Other\n")
                self.assertEqual(script.read_bytes(), b"[]")

    def test_capture_from_unrelated_directory(self):
        png = self.work / "预览 图.png"
        source = self.work / "样本.md"
        source.write_bytes(b"# Preview\n")
        self.data("--open", source, "--headless-capture", png, "--width=640", "--height", "420",
                  "--dpr", "2", "--theme", "dark", "--locale=en-US")
        image = png.read_bytes()
        self.assertEqual(image[:8], b"\x89PNG\r\n\x1a\n")
        self.assertEqual(int.from_bytes(image[16:20], "big"), 1280)
        self.assertEqual(int.from_bytes(image[20:24], "big"), 840)
        self.assertEqual(source.read_bytes(), b"# Preview\n")

    def test_machine_readable_runtime_failures_and_native_state(self):
        source = self.work / "invoice.md"
        source.write_bytes(b"# Input\n")
        script = self.work / "bad.json"
        script.write_bytes(b"[")
        large = self.work / "too-big.json"
        with large.open("wb") as stream:
            stream.truncate(128 * 1024 * 1024 + 1)
        for options, code in [
                (("--open", "missing.md"), "use.office.open_failed"),
                (("--open", source, "--script", script), "use.office.script_failed"),
                (("--open", source, "--script", large), "use.office.file_too_large"),
                (("--open", source, "--script", "missing"), "use.office.file_read_failed"),
                (("--open", source, "--output-state", "absent/state.json"), "use.office.state_output_failed"),
                (("--create-template", "blank-markdown", source), "use.office.template_create_failed")]:
            with self.subTest(options=options):
                run = self.run_app("--json", *options)
                self.assertEqual(run.returncode, 1, run.stdout)
                self.assertFalse(run.stderr)
                reply = json.loads(run.stdout)
                self.assertEqual(reply["schemaVersion"], 1)
                self.assertFalse(reply["ok"])
                self.assertEqual(reply["error"]["code"], code)
                self.assertEqual(source.read_bytes(), b"# Input\n")
        state = self.work / "saved.json"
        raw = self.data("--open", source)
        envelope = self.data("--json", "--open", source, "--output-state", state)
        self.assertEqual(envelope["schemaVersion"], 1)
        self.assertEqual(envelope["data"], json.loads(state.read_bytes()))
        self.assertEqual(envelope["data"], raw)
        created = self.data("--json", "--create-template", "blank-markdown", "new.md")
        self.assertTrue(created["data"]["created"])
        self.assertEqual((self.work / "new.md").read_bytes(), b"")

    def test_validates_the_entire_script_before_the_first_save(self):
        self.data("create", "book.xlsx", "--json")
        source = self.work / "book.xlsx"
        original = source.read_bytes()
        script = self.work / "操作.json"
        prefix = '[{"action":"set_cell","text":"do not echo"}, {"action":"save"},'
        for invalid in [
                '{"action":"select_text","start":0}',
                '{"action":"select_text","start":0,"paragraph":0}',
                '{"action":"open_dialog","kind":0}', '{"action":"open_dialog","kind":7}',
                '{"action":"open_pane","pane":4}', '{"action":"open_pane","pane":4294967295}',
                '{"action":"select_range","rows":0,"cols":1}',
                '{"action":"select_range","rows":32,"cols":33}',
                '{"action":"fill_range","rows":1024,"cols":2,"text":"too many"}',
                '{"action":"input","type":"key","key":"s","mods":17}',
                '{"action":"input","type":"key","key":"s","mods":129}',
                '{"action":"input","type":"key","key":"s","mods":130}',
                '{"action":"shortcut","key":"s","mods":9}',
                '{"action":"set_cell","row":"1","text":"X"}',
                '{"action":"set_cell","roww":1,"text":"X"}',
                '{"action":"set_cell","text":"a","number":"2"}',
                '{"action":"set_cell","row":0,"row":1,"text":"X"}',
                '{"action":"set_cell","row":1048576,"text":"X"}',
                '{"action":"set_cell","col":16384,"text":"X"}',
                '{"action":"set_cell","number":1}',
                '{"action":"set_cell","text":"X","operationId":""}',
                '{"action":"set_cell","text":"X","operationId":"\\t"}',
                '{"action":"save","action":"save"}',
                '{"action":"unknown"}', '{"action":"shortcut"}',
                '{"action":"input","type":"text","text":"' + "文" * 86 + '"}',
                '{"action":"input","type":"key","key":"' + "A" * 33 + '"}',
                '{"action":"input","type":"click","x":0}', '{"action":"ime_commit","text":null}',
                '{"action":"save","extra":false}', '{"action":', '1', 'null']:
            with self.subTest(action=invalid):
                script.write_text(prefix + invalid + "]", encoding="utf-8")
                result = self.run_app("--open", source, "--script", script, "--json")
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertFalse(result.stderr)
                self.assertNotIn(b"do not echo", result.stdout)
                error = json.loads(result.stdout)["error"]
                self.assertEqual(error["code"], "use.office.script_failed")
                self.assertEqual(error["details"]["stepIndex"], 2)
                self.assertEqual(error["details"]["phase"], "validation")
                if '"rows":32,' in invalid or '"rows":1024,' in invalid:
                    self.assertEqual(error["details"]["reason"], "invalid_range")
                self.assertEqual(source.read_bytes(), original)
        for raw in [b"{}", b"[] trailing", b"[nul", b'["\\uE', b'[{"action":"save"},]', b'[1.0e']:
            with self.subTest(raw=raw):
                script.write_bytes(raw)
                result = self.run_app("--open", source, "--script", script, "--json")
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertEqual(json.loads(result.stdout)["error"]["code"], "use.office.script_failed")
                self.assertEqual(source.read_bytes(), original)

    def test_script_failure_distinguishes_validation_and_execution(self):
        self.data("create", "book.xlsx", "--json")
        source = self.work / "book.xlsx"
        original = source.read_bytes()
        script = self.work / "steps.json"
        for last, phase, reason in [
                ({"action": "switch_sheet", "index": -1}, "validation", "invalid_script_action"),
                ({"action": "switch_sheet", "name": "private tab"}, "execution", "invalid_sheet")]:
            with self.subTest(phase=phase):
                actions = [{"action": "set_cell", "text": "private value"}, {"action": "save"}, last]
                script.write_text(json.dumps(actions), encoding="utf-8")
                result = self.run_app("--open", source, "--script", script, "--json")
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertEqual(result.stderr, b"")
                self.assertNotIn(b"private", result.stdout)
                error = json.loads(result.stdout)["error"]
                self.assertEqual(error["code"], "use.office.script_failed")
                self.assertEqual(error["details"], {"phase": phase, "reason": reason, "stepIndex": 2})
                if phase == "validation":
                    self.assertEqual(source.read_bytes(), original)
                else:
                    self.assertNotEqual(source.read_bytes(), original)
                    text = self.data("view", source, "text", "--json")["data"]["result"]
                    self.assertEqual(text["blocks"], [{"path": "/Sheet1/A1", "text": "private value"}])
        script.write_bytes(b"[] trailing")
        result = self.run_app("--open", source, "--script", script, "--json")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(json.loads(result.stdout)["error"]["details"],
                         {"phase": "validation", "reason": "invalid_script"})

    def test_scripted_outputs_keep_all_inputs_and_reserved_destinations(self):
        script = self.work / "步骤.json"
        source = self.work / "样 本.md"
        source.write_bytes(b"# Title\n")
        other = self.work / "other.md"
        other.write_bytes(b"# Other\n")
        nested = self.work / "sub"
        nested.mkdir()
        cases = [("./样 本.md", ()), ("sub/../other.md", ()), ("./步骤.json", ()),
                 ("./export.json", ("--output-state", "export.json")),
                 ("sub/../export.png", ("--headless-capture", "export.png"))]
        for name, options in cases:
            with self.subTest(output=name):
                content = json.dumps([{"action": "ime_commit", "text": "unsaved"}, {"action": "save"},
                                      {"action": "export_pdf", "output": name}]).encode("utf-8")
                script.write_bytes(content)
                result = self.run_app("--open", source, "--open", other, "--script", script, "--json", *options)
                self.assertEqual(result.returncode, 1, result.stdout)
                error = json.loads(result.stdout)["error"]
                self.assertEqual(error["code"], "use.office.script_failed")
                self.assertEqual(error["details"]["stepIndex"], 2)
                self.assertEqual(error["details"]["phase"], "validation")
                self.assertEqual(script.read_bytes(), content)
                self.assertEqual(source.read_bytes(), b"# Title\n")
                self.assertEqual(other.read_bytes(), b"# Other\n")
                self.assertFalse((self.work / "export.json").exists())
                self.assertFalse((self.work / "export.png").exists())
        script.write_bytes(b'[{"action":"export_pdf","output":"new.pdf"}]')
        state = self.data("--open", source, "--script", script, "--json")["data"]
        raw = (self.work / "new.pdf").read_bytes()
        self.assertTrue(raw.startswith(b"%PDF-"))
        self.assertEqual(state["lastPdfExportBytes"], len(raw))
        self.assertEqual(state["lastPdfExports"],
                         [{"path": "new.pdf", "bytes": len(raw), "sha256": sha256(raw).hexdigest()}])
        script.write_bytes(b'[]')
        state = self.data("--open", source, "--script", script, "--json")["data"]
        self.assertEqual((state["lastPdfExportBytes"], state["lastPdfExports"]), (0, []))

    def test_discover_script_and_edit_the_selected_cell(self):
        desktop = self.data("schema", "--json")["data"]["desktop"]
        schema = desktop["scriptSchema"]
        self.assertEqual(schema["type"], "array")
        self.assertEqual(schema["maxItems"], 100000)
        variants = schema["items"]["oneOf"]
        self.assertTrue(all(s["additionalProperties"] is False for s in variants))
        cells = [s for s in variants if s["properties"]["action"]["const"] == "set_cell"]
        self.assertCountEqual([s["required"] for s in cells], [["action", value] for value in ("text", "formula", "number")])
        self.assertTrue(all(s["properties"]["row"]["maximum"] == 1048575 for s in cells))
        self.assertTrue(all(s["properties"]["col"]["maximum"] == 16383 for s in cells))
        events = {s["properties"]["type"]["const"]: s for s in variants if s["properties"]["action"]["const"] == "input"}
        self.assertEqual(events["text"]["properties"]["text"]["x-maxUtf8Bytes"], 256)
        self.assertEqual(events["key"]["properties"]["key"]["x-maxUtf8Bytes"], 32)
        self.assertEqual(events["click"]["required"], ["action", "type", "x", "y"])
        self.data("create", "sheet.xlsx", "--json")
        actions = [{"action": "select_cell", "row": 2, "col": 1},
                   {"action": "set_cell", "text": "选中 B3"}, {"action": "save"}]
        (self.work / "steps.json").write_text(json.dumps(actions), encoding="utf-8")
        info = self.data("--open", "sheet.xlsx", "--script", "steps.json", "--json")
        self.assertEqual(info["data"]["eventsProcessed"], 3)
        read = self.data("get", "sheet.xlsx", "/Sheet1/B3", "--json")
        self.assertEqual(read["data"]["node"]["text"], "选中 B3")

    def test_narrow_word_proofing_requires_selection(self):
        source = Path(__file__).resolve().parents[1] / "verification/fixtures/docx/doc_01.docx"
        doc = self.work / "word.docx"
        doc.write_bytes(source.read_bytes())
        script = self.work / "selection.json"
        for width in (320, 375, 420):
            for end in (0, 3):
                with self.subTest(width=width, end=end):
                    steps = [dict(action="select_text", paragraph=1, start=0, end=end),
                             dict(action="input", type="click", x=56, y=709)]
                    script.write_text(json.dumps(steps), encoding="utf-8")
                    state = self.data("--open", doc, "--script", script, "--width", str(width),
                                      "--height", "720", "--json")["data"]
                    self.assertEqual(state["dialog"], 7 if end else 0)
                    self.assertFalse(state["dirty"])
                    self.assertEqual(doc.read_bytes(), source.read_bytes())

    def test_controls_take_priority_over_file_switching(self):
        other = self.work / "notes.md"
        other.write_text("# Notes\n", encoding="utf-8")
        script = self.work / "toolbar.json"

        def click(x, y=16):
            return dict(action="input", type="click", x=x, y=y)

        def run(paths, *steps, width=1280):
            script.write_text(json.dumps(steps), encoding="utf-8")
            args = [arg for path in paths for arg in ("--open", path)]
            return self.data(*args, "--script", script, "--width", str(width), "--json")["data"]

        for ext, edit, undo in [
                ("md", dict(action="type_text", text="test"), click(22)),
                ("docx", dict(action="type_text", text="test"), click(18)),
                ("xlsx", dict(action="set_cell", row=0, col=0, number="42"), click(18)),
                ("pptx", dict(action="add_slide", text="test"), click(35, 65))]:
            with self.subTest(ext=ext):
                file = self.work / ("编辑." + ext)
                if ext == "md":
                    file.write_bytes(other.read_bytes())
                else:
                    self.data("create", file, "--json")
                state = run([other, file], edit, undo)
                self.assertEqual((state["activeTab"], state["undoDepth"], state["redoDepth"]), (1, 0, 1))
                if ext != "md":
                    first = dict(action="switch_tab", index=0)
                    state = run([file, other], first, click(357), click(357), width=375)
                    self.assertEqual(state["activeTab"], 0)

        doc = self.work / "编辑.docx"
        state = run([other, doc], dict(action="shortcut", key="f"), click(18))
        self.assertEqual(state["activeTab"], 1)
        self.assertNotEqual(state["dialog"], 0)
        state = run([other, doc], dict(action="switch_tab", index=0), click(190, 12))
        self.assertEqual(state["activeTab"], 1)

    def test_disabled_pdf_arrows_do_not_switch_to_other_open_files(self):
        from test_pdf_desktop import fixture
        source = self.work / "报告.pdf"
        source.write_bytes(fixture())
        paths = [source]
        for index in range(3):
            path = self.work / f"{index}.md"
            path.write_bytes(b"")
            paths.append(path)
        script = self.work / "nav.json"
        steps = [dict(action="switch_tab", index=0)]
        for page, x in [(0, 563), (2, 663)]:
            steps.extend([dict(action="select_pdf_page", index=page), dict(action="input", type="click", x=x, y=15)])
            script.write_text(json.dumps(steps), encoding="utf-8")
            args = [arg for path in paths for arg in ("--open", path)]
            state = self.data(*args, "--width", "900", "--script", script, "--json")["data"]
            self.assertEqual(state["activeTab"], 0)
            self.assertEqual((state["pdfPage"], state["dirty"]), (page + 1, False))

    def test_sheet_and_pdf_histories_remain_independent_between_tabs(self):
        from test_pdf_desktop import fixture
        from test_pdf_insert import inspect_pages
        from test_sheet_alignment import OTHER, REDO, SAVE, UNDO, click, parts, seed, style

        pdf = self.work / "附件.pdf"
        pdf.write_bytes(fixture())
        workbook = self.work / "工作簿.xlsx"
        original = seed(APP, workbook)
        book_tab = dict(action="switch_tab", index=0)
        pdf_tab = dict(action="switch_tab", index=1)
        steps = [book_tab, click(2), pdf_tab, dict(action="insert_blank_page"),
                 book_tab, UNDO, pdf_tab, UNDO, book_tab, REDO, SAVE, pdf_tab, REDO, SAVE]
        script = self.work / "multi.json"
        script.write_text(json.dumps(steps), encoding="utf-8")
        info = self.data("--open", workbook, "--open", pdf, "--script", script, "--json")["data"]
        self.assertEqual((info["activeTab"], info["pdfPage"], info["pdfPages"]), (1, 2, 4))
        self.assertFalse(info["dirty"])
        self.assertEqual(inspect_pages(pdf.read_bytes()), [3, "blank", 4, 5])
        self.assertEqual(self.data("--open", pdf, "--json")["data"]["pdfPages"], 4)
        saved = parts(workbook)
        self.assertEqual(saved[OTHER], original[OTHER])
        aligned = style(saved, "A1").find("{*}alignment")
        self.assertEqual((aligned.get("horizontal"), aligned.get("wrapText")), ("right", "1"))

    def test_discover_and_run_direct_desktop_options(self):
        catalog = self.data("schema", "--json")["data"]
        desktop = catalog["desktop"]
        self.assertEqual(desktop["program"], "koffice")
        flags = {f["name"]: f for f in desktop["options"]}
        self.assertEqual(len(flags), len(desktop["options"]))
        self.assertTrue(flags["--open"]["repeatable"])
        self.assertEqual(flags["--create-template"]["arity"], 2)
        self.assertEqual(flags["--theme"]["choices"], ["light", "dark"])
        self.assertEqual(flags["--width"]["type"], "integer")
        self.assertIn("pdf", flags["--surface"]["choices"])
        self.assertFalse(flags["--output-state"]["repeatable"])
        self.assertEqual(self.data("--json", "--home")["data"]["view"], "home")
        self.assertEqual(self.data("--library", "--json")["data"]["view"], "library")
        made = self.run_app("--create-template", "blank-markdown", "空 白.md")
        self.assertEqual(made.returncode, 0, made.stderr)
        self.assertEqual((self.work / "空 白.md").read_bytes(), b"")
        (self.work / "第二.md").write_bytes(b"# Another\n")
        result = self.data("--open", "空 白.md", "--open=第二.md", "--width=980", "--height", "640",
                           "--locale", "zh-CN", "--theme=light", "--output-state", "状态.json")
        self.assertEqual(result, json.loads((self.work / "状态.json").read_bytes()))
        self.assertEqual(result["tabCount"], 2)
        self.assertEqual(self.data("--json", "version")["data"]["app"], "koffice")
        self.assertNotEqual(self.run_app("cli", "schema", "--json").returncode, 0)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True, type=Path)
    APP = parser.parse_args().app.resolve()
    unittest.main(argv=["test_desktop_arguments"])
