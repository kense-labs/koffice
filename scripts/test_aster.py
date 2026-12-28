"""Controls for the replacement decision. No signed evidence or products are generated."""
import copy
from pathlib import Path
import unittest
from unittest.mock import patch

import gate_aster as a
import gate_ga as ga


class ReplacementChecks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        rows = ga.inventory(ga.ROOT)
        cls.data = dict(matrix=[dict(r, missing=r["required"].copy()) for r in rows.values()], ok=False)
        cls.lock = ga.parse(a.baseline.LOCK.read_bytes())

    def test_every_requirement_once(self):
        groups = a.group_rows(self.data)
        self.assertEqual({k: len(rows) for k, rows in groups.items()},
                         dict(editors=291, files=2, cli=30, mcp=23, sdk=10, collab=1, enterprise=8))
        self.assertEqual(sum(len(r["missing"]) for rows in groups.values() for r in rows), 1079)
        self.assertEqual(sum(r["id"].startswith("scenario.") for r in groups["editors"]), 278)

    def test_duplicate_absent_and_untrusted_scope(self):
        rows = self.data["matrix"]
        for changed in (rows[:-1], rows + rows[:1], [*rows[:-1], dict(rows[-1], required=["linux"])],
                        [dict(rows[0], verified=[dict(scope="enterprise")]), *rows[1:]]):
            with self.assertRaises(ValueError):
                a.group_rows(dict(matrix=changed))

    def test_summary_and_partial_observations_cannot_clear_missing_receipts(self):
        data = copy.deepcopy(self.data)
        data.update(ok=True, missing_receipts=0)
        row = data["matrix"][0]
        row["stage"]["macos"] = "observed"
        self.assertEqual(a.group_rows(data)["editors"][0]["missing"], list(ga.PLATFORMS))
        row["stage"]["macos"] = "verified"
        with self.assertRaises(ValueError):
            a.group_rows(data)

    def test_templates_must_have_individual_checks(self):
        rows = {k: dict(kind=kind, surface=v, passed=kind=="extension") for kind in ("extension","template")
                for k,v in self.lock[kind+"s"].items()}
        self.assertEqual(a.check_files(rows, self.lock), list(self.lock["templates"]))
        rows.pop("blank-document")
        with self.assertRaises(ValueError):
            a.check_files(rows, self.lock)

    def test_untrusted_markdown_summary(self):
        data = dict(revision=self.lock["revision"], matrix_sha256=self.lock["markdown_matrix_sha256"],
                    diagnostic_only=True, ok=False, inputs={}, rows=[], summary=dict(complete=234))
        with patch.object(a.md, "reference", return_value=([dict(id="1")], self.lock)):
            with patch.object(a, "sha256_file", return_value="fixed"):
                with self.assertRaisesRegex(ValueError, "stale"):
                    a.markdown_summary(data)
                data["inputs"] = {str(p.relative_to(a.ROOT)): "fixed" for p in
                                  (a.md.APP, a.md.SDK / "sdk.json", a.md.LOCK, Path(a.md.__file__).resolve())}
                with self.assertRaisesRegex(ValueError, "row count"):
                    a.markdown_summary(data)
                data["rows"] = [dict(id="2")]
                with self.assertRaisesRegex(ValueError, "changed ACL"):
                    a.markdown_summary(data)

    def test_markdown_save_evidence_and_remaining_gaps_are_recomputed(self):
        case = dict(id="source-save", command="save", shortcut="Control+S", mode="source", initial="A",
                    dialog=False, expected=dict(markdown=["A", "**A**", "**A**"], saved=["**A**"], counts={}))
        desktop = dict(actions=a.md.inputs(case), exit=0, trigger="edited", file="**A**",
                       state=dict(mdMode=1, mdPromptOpen=False, saveCount=1, dirty=False, mdBytes=5, contentGen=1))
        engine = dict(comparison="save_match", accepted=True, callbackCount=1, saved=["**A**"], mode=1,
                      dirtyBefore=True, dirtyAfter=False, saving=False, undoDepth=1, redoDepth=0,
                      history=["A", "**A**", "**A**"])
        row = dict(**case, desktop=desktop, engine=engine, gaps=["native_selection_and_focus"], scenario_passed=False)
        data = dict(revision=self.lock["revision"], matrix_sha256=self.lock["markdown_matrix_sha256"],
                    diagnostic_only=True, ok=False, rows=[row],
                    inputs={str(p.relative_to(a.ROOT)): "fixed" for p in
                            (a.md.APP, a.md.SDK / "sdk.json", a.md.LOCK, Path(a.md.__file__).resolve())})
        with patch.object(a.md, "reference", return_value=([case], self.lock)), patch.object(a, "sha256_file", return_value="fixed"):
            self.assertEqual(a.markdown_summary(data)["failures"], [])
            for bad in (dict(engine=dict(engine, callbackCount=2)), dict(engine=dict(engine, saved=["A"])),
                        dict(gaps=[]), dict(scenario_passed=True),
                        dict(desktop=dict(desktop, state=dict(desktop["state"], saveCount=True)))):
                with self.assertRaisesRegex(ValueError, "inconsistent observation"):
                    a.markdown_summary(dict(data, rows=[{**row, **bad}]))

    def test_native_link_needs_exact_document_and_utf16_selection(self):
        from hashlib import sha256
        link = dict(window=1, saves=1, reopened=True, utf16_selection=[1, 7],
                    sha256=sha256("[合同📋审阅](acb)".encode()).hexdigest())
        a.package_release.check_markdown_link(dict(native_markdown_link=link))
        for field, bad in (("window", 0), ("saves", True), ("saves", 2), ("reopened", False),
                           ("utf16_selection", [1, 6]), ("utf16_selection", [True, 7]), ("sha256", "0"*64)):
            with self.assertRaises(SystemExit):
                a.package_release.check_markdown_link(dict(native_markdown_link={**link, field: bad}))

    def test_markdown_focus_needs_matching_dispatch_and_persisted_history(self):
        from hashlib import sha256
        from test_aster_markdown_interactions import EMPTY
        rows = {name: dict(window=8, responder=8, key=key, caret=3, saves=1, generation=6,
                           sha256=sha256(text.encode()).hexdigest(), reopened=True)
                for name, key, text in (("md-selection", "Z", "**Z**"),
                                        ("md-cell", "X", EMPTY.replace("|  |", "| X |", 1)))}
        check = a.package_release.check_markdown_focus
        check(dict(native_markdown_focus=rows))
        for name, row in rows.items():
            with self.assertRaises(SystemExit):
                check(dict(native_markdown_focus={name: row}))
            for field, bad in (("window", 0), ("responder", 9), ("key", "y"), ("caret", 2),
                               ("generation", 4), ("saves", True), ("sha256", "0"*64), ("reopened", False)):
                with self.subTest(name=name, field=field), self.assertRaises(SystemExit):
                    check(dict(native_markdown_focus={**rows, name: {**row, field: bad}}))

    def test_native_sheet_dialog_requires_focus_return_and_system_preference(self):
        for reduced in (False, True):
            samples = [dict(phase=phase, dialog=dialog, reduced=reduced)
                       for phase, dialog in (("open", 5), ("close", 0), ("return", 5))]
            a.package_release.check_sheet_format(dict(sheet_format_dialog=samples))
            for bad in (None, [], samples[:2], samples[::-1], [*samples[:2], dict(samples[2], dialog=0)],
                        [samples[0], dict(samples[1], dialog=False), samples[2]],
                        [dict(samples[0], reduced=1), *samples[1:]]):
                with self.assertRaises(SystemExit):
                    a.package_release.check_sheet_format(dict(sheet_format_dialog=bad))

    def test_native_driver_waits_only_before_first_dispatch(self):
        import gate_native_e2e as native
        from subprocess import CompletedProcess
        args = ["koffice", "--gui-max-frames", "100"]
        idle = CompletedProcess(args, 0, stderr="")
        ready = CompletedProcess(args, 0, stderr="KOFFICE_APPKIT_READY window=7")
        with patch.object(native, "run", side_effect=[idle, idle, ready]) as run:
            self.assertIs(native.run_driver(args, ".", {}, 60), ready)
            self.assertEqual([call.args[0][-1] for call in run.call_args_list], ["100", "250", "500"])
            self.assertEqual(args[-1], "100")
        invalid = CompletedProcess(args, 0, stderr="KOFFICE_APPKIT_READY window=0")
        with patch.object(native, "run", return_value=invalid) as run:
            with self.assertRaises(RuntimeError):
                native.run_driver(args, ".", {}, 60)
            self.assertEqual(run.call_count, 1)

    def test_native_pdf_text_needs_caret_and_reopen(self):
        sample = dict(window=7, saves=2, caret=3, reopened=True, text="acbd", sha256="4"*64)
        a.package_release.check_pdf_text(dict(native_pdf_text=sample))
        for change in (dict(window=True), dict(saves=1), dict(caret=4), dict(reopened=False),
                       dict(caret=3.0), dict(text="acdb"), dict(sha256="0"*63)):
            with self.assertRaises(SystemExit):
                a.package_release.check_pdf_text(dict(native_pdf_text={**sample, **change}))

    def test_native_word_requires_both_directions_and_find_at_all_widths(self):
        native = dict(word_narrow_zoom=[], word_narrow_find=[], word_narrow_proofing=[], word_font_search=[])
        for width in (320, 375, 420):
            for phase, dialog in (("open", 7), ("close", 0), ("return", 7)):
                native["word_narrow_proofing"].append(dict(width=width, phase=phase, dialog=dialog,
                                                           locale="en-US" if width == 375 else "zh-CN"))
            native["word_font_search"].append(dict(width=width, family="Noto Sans S Chinese", generation=3,
                                                   saves=1, reopened=True, rangeMatched=True))
            native["word_narrow_find"].append(dict(width=width, dialog=1))
            for name, pct in (("minus", 80), ("plus", 100), ("view", 110)):
                native["word_narrow_zoom"].append(dict(width=width, action="word-"+name, zoomPct=pct))
        a.package_release.check_native_word(native)
        for field in native:
            for index in range(len(native[field])):
                data = copy.deepcopy(native)
                del data[field][index]
                with self.assertRaises(SystemExit):
                    a.package_release.check_native_word(data)
        for field, invalid in (("rangeMatched", False), ("generation", 1), ("saves", True),
                               ("family", "Noto Sans"), ("reopened", False), ("width", 1280)):
            data = copy.deepcopy(native)
            data["word_font_search"][1][field] = invalid
            with self.subTest(field=field), self.assertRaises(SystemExit):
                a.package_release.check_native_word(data)
        for index, change in ((1, {"dialog": False}), (2, {"dialog": 0}), (4, {"locale": "zh-CN"}),
                              (7, {"phase": "return"}), (8, {"width": 420.0})):
            data = copy.deepcopy(native)
            data["word_narrow_proofing"][index].update(change)
            with self.assertRaises(SystemExit):
                a.package_release.check_native_word(data)
        for value in (True, 0, 1.0):
            native["word_narrow_find"][0]["dialog"] = value
            with self.assertRaises(SystemExit):
                a.package_release.check_native_word(native)

    def test_multiple_failures_keep_successful_sibling_probes(self):
        with patch.object(a, "report", return_value={}), \
                patch.object(a, "markdown_summary", return_value={"failures": []}), \
                patch.object(a.aster_journeys, "check_report", return_value={"mismatches": 1}), \
                patch.object(a, "native_report", side_effect=ValueError("no window")), \
                patch.object(a.package_release, "check_bombadil_report", side_effect=SystemExit("stale")), \
                patch.object(a.package_release, "check_markdown_walk"):
            items, gaps = a.probe("editors", self.lock, {})
        self.assertEqual(set(items), {"markdown", "journeys", "bombadil_markdown"})
        self.assertEqual(gaps, ["1 mismatched journey assertions", "native: ValueError: no window",
                                "bombadil: SystemExit: stale"])

    def test_duplicate_report_keys(self):
        with self.assertRaises(ValueError):
            ga.parse(b'{"ok":false,"ok":true}')


if __name__ == "__main__":
    unittest.main()
