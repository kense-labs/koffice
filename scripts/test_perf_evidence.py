"""Reject damaged print workbooks and incomplete performance receipts."""
import json
import tempfile
import unittest
from pathlib import Path
from zipfile import ZipFile

import gate_perf as gate
import test_sheet_print as sheet


class PerformanceEvidence(unittest.TestCase):
    def test_workbook_mutations(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "fixture.xlsx"
            unchanged = sheet.seed(path)
            sheet.verify(path, unchanged, {})
            with ZipFile(path) as archive:
                parts = {name: archive.read(name) for name in archive.namelist()}
            for part, before, after, reason in (
                (sheet.BOOK, b"$J$10000", b"$J$9999", "workbook change"),
                (sheet.BOOK, b"$A:$A", b"$A:$B", "workbook change"),
                (sheet.SHEET, b'id="9960"', b'id="9959"', "page setup"),
                (sheet.SHEET, b'Page &amp;P', b'Page 1', "page setup"),
                (sheet.SHEET, b'B42*2+1', b'B41*2+1', "Formula changed"),
                (sheet.SHEET, b'<v>20003</v>', b'<v>20002</v>', "cache at J10000"),
                (sheet.SHEET, b'<v>1</v>', b'<v>9</v>', "value or cache at A1"),
            ):
                with self.subTest(before=before):
                    self.assertIn(before, parts[part])
                    sheet.write_zip(path, {**parts, part: parts[part].replace(before, after, 1)})
                    with self.assertRaisesRegex(ValueError, reason):
                        sheet.verify(path, unchanged, {})

    def test_receipt_mutations(self):
        report = json.loads((gate.ROOT / "target/verification/perf/report.json").read_text())
        gate.check_report(report)
        for key, patch in (
            ("inputs", {"scripts/test_sheet_print.py": "0"*64}),
            ("sla_ms", {"desktop_1280x800_aa_frame_capture_ms": 999}),
            ("metrics", {"desktop_1280x800_aa_frame_capture_ms": 501}),
            ("metrics", {"spreadsheet_cells": 99999}),
            ("metrics", {"writer_pages": 499}),
            ("metrics", {"virtual_viewport_10k_queries_ms": False}),
            ("sheet_roundtrip", {"rowBreaks": [41, 41]}),
            ("sheet_roundtrip", {"columnBreaks": [5.0]}),
            ("sheet_roundtrip", {"reopenMs": -1}),
            ("sheet_roundtrip", {"printTitles": ""}),
            ("sheet_roundtrip", {"formulas": 10001}),
        ):
            with self.subTest(patch=patch), self.assertRaises(ValueError):
                gate.check_report({**report, key: {**report[key], **patch}})
        report.pop("sheet_roundtrip")
        with self.assertRaises(ValueError):
            gate.check_report(report)


if __name__ == "__main__":
    unittest.main()
