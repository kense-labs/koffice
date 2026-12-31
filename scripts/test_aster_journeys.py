"""Independent controls for the non-matrix inventory and its partial projections."""
from copy import deepcopy
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import aster_journeys as j


class AsterJourneys(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        rows, cls.revision = j.reference()
        cls.rows = {r["name"]: r for r in rows}

    def test_callback_value_is_independent_of_exported_cache(self):
        row = self.rows["recalculated-results-reach-the-existing-change-callback"]
        data = {key: j.expected(row, key) for key in j.PROBES[row["name"]][1].split()}
        self.assertEqual(j.evaluate(row, data)["probe"]["channel"], "k_host_and_desktop")
        for key in ("controlled-result", "result-preserved"):
            changed = {**data, key: "0.6666666666666667"}
            self.assertEqual(j.evaluate(row, changed)["probe"]["mismatches"], [key])
            with self.assertRaises(ValueError):
                j.evaluate(row, {k: v for k, v in data.items() if k != key})

    def test_motion_does_not_claim_native_preferences(self):
        for name, sample, preference in (
                ("dialog-motion-lifetime", "160|200|9|1|1|1", "normal-motion"),
                ("dialog-reduced-motion-lifetime", "0|0|0|1|1|1", "platform-preference")):
            row = self.rows[name]
            with patch.object(j, "raster_probe", return_value=sample):
                observed = j.format_motion(row, Path.cwd())
            probe = j.evaluate(row, observed)["probe"]
            self.assertEqual(probe["channel"], "desktop_raster")
            self.assertEqual(probe["unmapped"], [preference])
            self.assertEqual(probe["mismatches"], [])
            self.assertEqual(j.evaluate(row, dict(observed, removed=False))["probe"]["mismatches"], ["removed"])
            with self.assertRaises(ValueError):
                j.evaluate(row, {**observed, preference: "reduce"})
            with patch.object(j, "raster_probe", return_value="160|199|9|1|1|1"):
                if preference == "normal-motion":
                    with self.assertRaises(ValueError):
                        j.format_motion(row, Path.cwd())
                else:
                    data = j.format_motion(row, Path.cwd())
                    self.assertEqual(j.evaluate(row, data)["probe"]["mismatches"], ["no-dialog-animation"])

    def test_all_original_ids_and_multiline_assertions(self):
        self.assertEqual(len(self.rows), 44)
        self.assertEqual(sum(len(r["steps"]) for r in self.rows.values()), 664)
        self.assertEqual(sum(len(r["assertions"]) for r in self.rows.values()), 213)
        host = self.rows["word-tracking-off-and-real-file-reopen"]
        self.assertNotEqual(self.revision, host["source_revision"])
        control = self.rows["base-control-layout"]
        step = next(s for s in control["steps"] if s["id"] == "pending-preserves-target")
        self.assertIn("tolerance_px = 0", step["acl"])
        self.assertIn('layout = "same_size"', step["acl"])
        self.assertEqual(j.evaluate(control, {})["probe"]["status"], "uncovered")

    def test_sheet_clear_needs_both_empty_formula_bar_observations(self):
        row = self.rows["spreadsheet-remains-editable-after-xlsx"]
        data = {key: j.expected(row, key) for key in j.PROBES[row["name"]][1].split()}
        self.assertEqual(j.evaluate(row, data)["probe"]["channel"], "desktop_raster")
        for key in ("cell-cleared", "reopened-cell-editable"):
            self.assertEqual(data[key], "")
            altered = j.evaluate(row, {**data, key: "old"})["probe"]
            self.assertEqual(altered["mismatches"], [key])

    def test_b_save_must_keep_a_dirty_unwritten_and_undoable(self):
        state = dict(activeTab=0, saveCount=1, tabs=[dict(dirty=False, undoDepth=0, redoDepth=0),
                                                    dict(dirty=True, undoDepth=1, redoDepth=0)])
        check = j.check_isolated_sheet_save
        check(state, b"old", b"updated", b"old")
        for hidden, visible in ((b"updated", b"updated"), (b"old", b"old")):
            with self.assertRaises(ValueError):
                check(state, hidden, visible, b"old")
        for key, value in (("activeTab", 1), ("saveCount", 0), ("saveCount", 2)):
            with self.assertRaises(ValueError):
                check({**state, key: value}, b"old", b"updated", b"old")
        for i in (0, 1):
            for key in ("dirty", "undoDepth", "redoDepth"):
                invalid = deepcopy(state)
                invalid["tabs"][i][key] = 1 - state["tabs"][i][key]
                with self.assertRaises(ValueError):
                    check(invalid, b"old", b"updated", b"old")

    def test_original_workbook_has_formula_and_no_cache(self):
        with tempfile.TemporaryDirectory() as tmp:
            file = Path(tmp) / "input.xlsx"
            j.workbook(file)
            summary = j.sheet_summary(file)
        row = self.rows["spreadsheet-tab-isolation-history-and-real-file-reopen"]
        self.assertEqual(summary, j.expected(row, "initial-file"))
        self.assertEqual(summary["formula"], "=SUM(C4:E4)/3")
        self.assertIsNone(summary["formulaValue"])
        self.assertEqual(j.expected(row, "b-unchanged")["formulaValue"], 2/3)

    def test_partial_projection_cannot_mark_full_scenario_passed(self):
        row = self.rows["word-hidden-tab-and-refused-save-recovery"]
        keys = j.PROBES[row["name"]][1].split()
        observed = {k: j.expected(row, k) for k in keys}
        result = j.evaluate(row, observed)
        self.assertFalse(result["scenario_passed"])
        self.assertEqual(result["probe"]["channel"], "sdk_c_abi")
        self.assertIn("failure-cleared", result["probe"]["unmapped"])
        observed["draft-saved"]["revisionAuthors"] = []
        observed["draft-remains-dirty"] = False
        self.assertEqual(j.evaluate(row, observed)["probe"]["mismatches"],
                         ["draft-remains-dirty", "draft-saved"])
        del observed["one-attempt"]
        with self.assertRaises(ValueError):
            j.evaluate(row, observed)

    def test_font_picker_observations_do_not_establish_css_family_or_nested_menu(self):
        row = self.rows["picker-search-and-nested-escape"]
        observed = {k: j.expected(row, k) for k in j.PROBES[row["name"]][1].split()}
        probe = j.evaluate(row, observed)["probe"]
        self.assertIn("chosen", probe["unmapped"])
        self.assertIn("nested-trigger-focus", probe["unmapped"])
        for key, wrong in (("one-suggestion", True), ("one-suggestion", 2),
                           ("trigger-focus", False), ("picker-closed", False)):
            self.assertEqual(j.evaluate(row, {**observed, key: wrong})["probe"]["mismatches"], [key])

    def test_proofing_patch_is_checked_independently_of_focus(self):
        row = self.rows["proofing-custom-draft-and-tab"]
        observed = {"input-collapsed": True, "menu-closed": True, "draft-preserved": "pt-BR", "next-control-focus": True,
                    "exact-editor-patch": {"languages": {"latin": "pt-BR"}}}
        probe = j.evaluate(row, observed)["probe"]
        self.assertEqual(probe["mismatches"], [])
        self.assertEqual(probe["unmapped"], [])
        wrong = {**observed, "next-control-focus": False}
        self.assertEqual(j.evaluate(row, wrong)["probe"]["mismatches"], ["next-control-focus"])
        observed["exact-editor-patch"]["languages"]["latin"] = "en-GB"
        self.assertEqual(j.evaluate(row, observed)["probe"]["mismatches"], ["exact-editor-patch"])

        observed["draft-preserved"] = "fr-FR"
        self.assertEqual(j.evaluate(row, observed)["probe"]["mismatches"], ["draft-preserved", "exact-editor-patch"])

    def test_title_cannot_substitute_for_close_button(self):
        row = self.rows["localized-dialog-close"]
        receipt = {"localized-title": "Set proofing language", "localized-close": "Close", "dialog-closed": True,
                   "invoker-focus": True, "localized-confirm": "OK", "localized-cancel": "Cancel",
                   "prompt-invoker-focus": True}
        self.assertFalse(j.evaluate(row, receipt)["scenario_passed"])
        self.assertEqual(j.evaluate(row, receipt)["probe"]["mismatches"], [])
        for key in receipt:
            other = {**receipt, key: False if receipt[key] is True else "关闭"}
            self.assertEqual(j.evaluate(row, other)["probe"]["mismatches"], [key])
        del receipt["localized-close"]
        with self.assertRaises(ValueError):
            j.evaluate(row, receipt)

    def test_narrow_proofing_requires_all_observations_and_reference_timing(self):
        row = deepcopy(self.rows["narrow-proofing-layout"])
        values = {key: True for key in row["assertions"]}
        for key in values:
            probe = j.evaluate(row, {**values, key: False})["probe"]
            self.assertEqual(probe["mismatches"], [key])
        step = next(step for step in row["steps"] if step["id"] == "menu-stays-closed")
        step["acl"] = step["acl"].replace("300", "30")
        with self.assertRaises(ValueError):
            j.evaluate(row, values)

    def test_prompt_checks_invoker_focus_without_claiming_host_result(self):
        row = self.rows["prompt-escape-stays-closed"]
        for receipt, mismatches in [("url|closed|13|returned", []), ("url|closed|12|returned", ["stays-closed"]),
                                    ("url|open|13|returned", ["stays-closed"]), ("label|closed|13|returned", ["field-focus"]),
                                    ("url|closed|13|lost", ["invoker-focus"])]:
            with patch.object(j, "raster_probe", return_value=receipt):
                probe = j.evaluate(row, j.prompt_escape(row, Path(".")))["probe"]
            self.assertEqual(probe["mismatches"], mismatches)
            self.assertEqual(probe["unmapped"], ["cancel-result"])

    def test_sheet_storage_attempt_is_bound_to_ticket_and_visible_session(self):
        from aster_sheet_host import count_attempts
        row = self.rows["spreadsheet-tab-isolation-history-and-real-file-reopen"]
        data = {k: j.expected(row, k) for k in j.PROBES[row["name"]][1].split()}
        self.assertEqual(data["only-one-attempt"], "1")
        self.assertEqual(j.evaluate(row, data)["probe"]["channel"], "sdk_and_desktop")
        data["only-one-attempt"] = "2"
        self.assertEqual(j.evaluate(row, data)["probe"]["mismatches"], ["only-one-attempt"])
        start = dict(type="SaveStarted", session=4, request=7, status=0, revision=0)
        saved = dict(start, type="Saved")
        self.assertEqual(count_attempts([start, saved], 4, 7), 1)
        for events in ([saved], [start, start, saved], [saved, start],
                       [dict(start, session=2), saved], [start, dict(saved, request=9)],
                       [start, dict(saved, status=-8)], [dict(start, revision=1), saved]):
            with self.subTest(events=events), self.assertRaises(RuntimeError):
                count_attempts(events, 4, 7)

    def test_workbench_tab_badges_are_counts_and_bound_to_each_file(self):
        for name in ("spreadsheet-tab-isolation-history-and-real-file-reopen",
                     "presentation-native-notes-save-and-reopen"):
            row = self.rows[name]
            data = {k: j.expected(row, k) for k in j.PROBES[name][1].split()}
            self.assertEqual((data["a-dirty"], data["b-clean"]), (1, 0))
            data.update({"a-dirty": 0, "b-clean": 1})
            self.assertEqual(set(j.evaluate(row, data)["probe"]["mismatches"]), {"a-dirty", "b-clean"})
            data.update({"a-dirty": True, "b-clean": 0})
            self.assertEqual(j.evaluate(row, data)["probe"]["mismatches"], ["a-dirty"])
            if name.startswith("spreadsheet"):
                self.assertEqual((data["a-initial-label"], data["b-initial-label"]), ("A.xlsx", "B.xlsx"))

    def test_readonly_pdf_requires_hidden_tools_separately_from_no_writes(self):
        row = self.rows["read-only-pdf"]
        data = {"no-save-action": True, "no-organizer": True, "no-annotation-tool": True, "navigation-allowed": "2", "no-host-write": "0"}
        probe = j.evaluate(row, data)["probe"]
        self.assertEqual(probe["unmapped"], [])
        self.assertEqual(probe["status"], "partial")
        self.assertEqual(probe["mismatches"], [])
        for key in data:
            changed = {**data, key: "1" if key in ("no-host-write", "navigation-allowed") else False}
            self.assertEqual(j.evaluate(row, changed)["probe"]["mismatches"], [key])

    def test_pdf_phone_rejects_clipping_and_does_not_claim_auto_save(self):
        row = self.rows["narrow-search-and-save-failure-feedback"]
        data = {"search-result-inside-toolbar": True, "search-result-in-viewport": True,
                "failure-visible": "Save failed", "failure-inside-toolbar": True, "failure-in-viewport": True}
        probe = j.evaluate(row, data)["probe"]
        self.assertEqual(probe["channel"], "desktop_raster")
        self.assertEqual(probe["unmapped"], ["toolbar-inside-dialog", "automatic-failure-visible"])
        self.assertEqual(probe["mismatches"], [])
        for key in data:
            wrong = {**data, key: "Saved" if key == "failure-visible" else False}
            self.assertEqual(j.evaluate(row, wrong)["probe"]["mismatches"], [key])
        with self.assertRaises(ValueError):
            j.evaluate(row, {**data, "automatic-failure-visible": "Save failed"})

    def test_missing_or_wrong_pdf_controls_cannot_pass_on_page_count(self):
        from PIL import Image
        from aster_pdf_journeys import rail_frame
        frame = Image.new("RGB", (1280, 900), "white")
        for i in range(3):
            y = 74+173*i
            frame.paste("gray", (98+i, y+148, 100+i, y+156))
            frame.paste("gray", (49, y, 156, y+1))
            frame.paste("gray", (49, y+142, 156, y+143))
        frame.paste("crimson", (46, 71, 159, 74))
        frame.paste("crimson", (46, 71, 49, 220))
        rail_frame(frame, 3, 1, j.require)
        for pages, selected in ((3, 3), (4, 1)):
            with self.assertRaises(ValueError):
                rail_frame(frame, pages, selected, j.require)
        for area in ((91, 567, 114, 583), (49, 420, 156, 421), (46, 71, 159, 74)):
            broken = frame.copy()
            broken.paste("white", area)
            with self.assertRaises(ValueError):
                rail_frame(broken, 3, 1, j.require)

    def test_pdf_reorder_needs_independent_page_identity_and_save(self):
        from aster_pdf_journeys import check_reordered_pages, reader_inputs
        loaded = [dict(width=w, height=595, rotation=r, text=f"Alpha page {n}")
                  for w, r, n in ((421, 90, 2), (420, 0, 1), (422, 180, 3))]
        saved = [dict(width=p["width"], height=p["height"], rotation=p["rotation"], annotations=[])
                 for p in loaded]
        self.assertEqual(check_reordered_pages(loaded, saved), "421,420,422")
        for target in (loaded, saved):
            for prop, value in (("width", 420), ("height", 594), ("rotation", 0), ("text", "Alpha page 1")):
                with patch.dict(target[0], {prop: value}), self.assertRaises(ValueError):
                    check_reordered_pages(loaded, saved)
        with self.assertRaises(ValueError):
            check_reordered_pages(loaded, saved[::-1])
        with patch("aster_pdf_journeys.sha256_file", return_value="0"*64), self.assertRaises(ValueError):
            reader_inputs()
        row = self.rows["page-reorder-file-fidelity"]
        data = {key: j.expected(row, key) for key in j.PROBES[row["name"]][1].split()}
        self.assertEqual(j.evaluate(row, data)["probe"]["channel"], "desktop_and_pdfium")
        key = "order-survives-pdfium-reopen"
        data[key] = "420,421,422"
        self.assertEqual(j.evaluate(row, data)["probe"]["mismatches"], [key])
        del data[key]
        with self.assertRaises(ValueError):
            j.evaluate(row, data)

    def test_save_feedback_needs_a_complete_matching_frame(self):
        from pdf_save_labels import SIZE, read_label
        for width, left in ((640, 10), (1280, 69)):
            frame = bytearray(width * 400 * 4)
            with patch("pdf_save_labels.references", return_value={bytes(SIZE): "Saved"}):
                self.assertEqual(read_label(frame, width), "Saved")
                frame[4*(width*29+left+62)] = 1
                self.assertIsNone(read_label(frame, width))
                with self.assertRaises(RuntimeError):
                    read_label(frame[:-1], width)

    def test_pdf_navigation_requires_independent_host_load_count(self):
        for name, missing in (("source-failure-retry", ["retry-available"]),
                              ("navigation-save-reopen", [])):
            row = self.rows[name]
            data = {key: j.expected(row, key) for key in j.PROBES[name][1].split()}
            self.assertEqual(j.evaluate(row, data)["probe"]["unmapped"], missing)
            self.assertEqual(j.evaluate(row, {**data, "all-pages": False})["probe"]["mismatches"], ["all-pages"])

        wrong = j.evaluate(row, {**data, "loaded-twice": "1"})["probe"]
        self.assertEqual(wrong["mismatches"], ["loaded-twice"])

    def test_search_focus_and_disabled_next_are_separate_from_clearing(self):
        row = self.rows["search-navigation-and-clear"]
        data = {key: j.expected(row, key) for key in j.PROBES[row["name"]][1].split()}
        for key in ("search-focus-returned", "results-disabled"):
            for invalid in (False, 1):
                failed = j.evaluate(row, {**data, key: invalid})["probe"]
                self.assertEqual(failed["mismatches"], [key])
        self.assertEqual(j.evaluate(row, data)["probe"]["status"], "partial")

    def test_pdf_retry_measures_status_but_not_host_reopen_control(self):
        row = self.rows["rotation-save-rejection-recovery"]
        data = {"failure-visible": "Save failed", "undo-available": True, "saved-status": "Saved", "correct-pages": "420,421,422", "source-loaded-twice": "2"}
        probe = j.evaluate(row, data)["probe"]
        self.assertEqual(probe["channel"], "sdk_c_abi")
        self.assertEqual(probe["unmapped"], ["last-saved-file-retained"])
        wrong = j.evaluate(row, {**data, "failure-visible": "Saved"})["probe"]
        self.assertEqual(wrong["mismatches"], ["failure-visible"])
        self.assertEqual(probe["mismatches"], [])
        failed = j.evaluate(row, {**data, "undo-available": False})["probe"]
        self.assertEqual(failed["mismatches"], ["undo-available"])
        data["saved-status"] = "SaveAborted"
        self.assertEqual(j.evaluate(row, data)["probe"]["mismatches"], ["saved-status"])

    def test_pdf_reopen_checks_the_saved_annotation_independently_of_live_input(self):
        row = self.rows["new-text-annotation-save-reopen"]
        observed = {key: j.expected(row, key) for key in j.PROBES[row["name"]][1].split()}
        self.assertEqual(j.evaluate(row, observed)["probe"]["unmapped"], [])
        observed["text-survives-reopen"][0]["annotations"].clear()
        self.assertEqual(j.evaluate(row, observed)["probe"]["mismatches"], ["text-survives-reopen"])

    def test_pdf_input_requires_direct_text_and_the_correct_target(self):
        for name, key in j.PDF_DRAFTS.items():
            row = self.rows[name]
            data = {k: j.expected(row, k) for k in j.PROBES[name][1].split()}
            self.assertEqual(j.evaluate(row, data)["probe"]["channel"], "desktop_raster")
            wrong = {**data, key: data[key] + "!"}
            self.assertEqual(j.evaluate(row, wrong)["probe"]["mismatches"], [key])
            with self.assertRaises(ValueError):
                j.evaluate(row, {k: v for k, v in data.items() if k != key})
            altered = deepcopy(row)
            step = next(s for s in altered["steps"] if s["id"] == key)
            step["acl"] = step["acl"].replace("Annotation input", "Saved PDF structure")
            with self.assertRaises(ValueError):
                j.evaluate(altered, data)

    def test_pdf_split_compares_both_physical_outputs_in_order(self):
        row = self.rows["page-splitting-file-fidelity"]
        observed = {key: j.expected(row, key) for key in j.PROBES[row["name"]][1].split()}
        observed["both-physical-output-files"].reverse()
        self.assertEqual(j.evaluate(row, observed)["probe"]["mismatches"], ["both-physical-output-files"])

    def test_mode_switch_must_keep_undo_available(self):
        for name in ("visual-to-source-history", "source-to-visual-history"):
            row = self.rows[name]
            observed = {k: j.expected(row, k) for k in j.PROBES[name][1].split()}
            observed["history-retained"] = False
            self.assertEqual(j.evaluate(row, observed)["probe"]["mismatches"], ["history-retained"])

    def test_table_undo_and_focus_are_distinct_observations(self):
        row = self.rows["table-history-keeps-cell-selection"]
        observed = {"cell-focus": True, "table-created": 3, "table-undone": "", "first-cell-edited": "X",
                    "cell-edit-undone": "", "cell-edit-redone": "X", "table-intact": 3}
        probe = j.evaluate(row, observed)["probe"]
        self.assertEqual(probe["unmapped"], [])
        self.assertEqual(probe["mismatches"], [])
        observed["cell-edit-undone"] = "Column 1"
        self.assertEqual(j.evaluate(row, observed)["probe"]["mismatches"], ["cell-edit-undone"])
        with self.assertRaises(ValueError):
            j.evaluate(row, {k: v for k, v in observed.items() if k != "cell-focus"})

    def test_native_focus_requires_the_same_target_and_next_keystroke(self):
        for name, (key, _, action, _) in j.FOCUS.items():
            row = self.rows[name]
            data = {k: j.expected(row, k) for k in j.PROBES[name][1].split()}
            probe = j.evaluate(row, {**data, key: False})["probe"]
            self.assertEqual(probe["mismatches"], [key])
            self.assertEqual(probe["channel"], "desktop_and_appkit")
            for ident in (key, action):
                changed = deepcopy(row)
                next(s for s in changed["steps"] if s["id"] == ident)["acl"] = "altered"
                with self.assertRaises(ValueError):
                    j.expected(changed, key)

    def test_report_rejects_changed_source_outputs_and_summary(self):
        # Use synthetic expected projections only to test the offline verifier.
        # No gate report is written or marked passing.
        rows = []
        for row in self.rows.values():
            keys = j.PROBES.get(row["name"], (None, ""))[1].split()
            rows.append(j.evaluate(row, {key: j.expected(row, key) for key in keys}))
        data = dict(gate=j.OUT.name, ok=False, diagnostic_only=True, revision=self.revision,
                    inputs={"test": "input"}, summary=j.summary(rows), rows=rows)
        with patch.object(j, "inputs", return_value={"test": "input"}), \
                patch.object(j, "reference", return_value=(list(self.rows.values()), self.revision)):
            self.assertEqual(j.check_report(data)["complete"], 0)
            for field in ("step", "inputs", "count", "observation", "native", "inventory"):
                changed = deepcopy(data)
                if field == "step":
                    changed["rows"][0]["steps"][0]["acl"] = "altered"
                elif field == "inputs":
                    changed["inputs"]["test"] = "stale"
                elif field == "count":
                    changed["summary"]["native"] += 1
                elif field == "observation":
                    doc = next(r for r in changed["rows"] if r["name"] == "document-edit-history-docx")
                    doc["probe"]["observed"]["edited"] = "stale"
                elif field == "native":
                    changed["rows"][0]["scenario_passed"] = True
                else:
                    changed["rows"].pop()
                with self.subTest(field=field), self.assertRaises(ValueError):
                    j.check_report(changed)


if __name__ == "__main__":
    unittest.main()
