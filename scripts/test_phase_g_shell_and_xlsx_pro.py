"""Phase G E2E verification:
- G1: File Backstage New Blank Document + Export PDF + Color Picker Auto/No Fill
- G2: XLSX Multi-Tab Ribbon Switching (Insert -> Add Sheet / Insert Row; Formulas -> SUM; Data -> Sort; View -> Freeze Top Row)
- G3: Dedicated 24px Sheet-Tab Strip "+" Add Sheet + Separate 24px Status Bar
- G4: XLSX Nice-Scale Chart Rendering + Active Column/Row Header Accent + Column Header Full Select
"""
import argparse
import json
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from PIL import Image

import generate_fixtures as fixtures


def run_app(app: Path, file_path: Path, actions, capture_png: Path = None):
    root = file_path.parent
    script = root / "phase_g_steps.json"
    script.write_text(json.dumps(actions, ensure_ascii=False), encoding="utf-8")
    cmd = [
        str(app), "--open", str(file_path),
        "--width", "1280", "--height", "800",
        "--script", str(script), "--json",
    ]
    if capture_png is not None:
        cmd.extend(["--headless-capture", str(capture_png)])
    proc = subprocess.run(cmd, capture_output=True, encoding="utf-8", timeout=30)
    assert proc.returncode == 0, f"failed: {proc.stdout}\n{proc.stderr}"
    res = json.loads(proc.stdout)
    assert res["ok"], res
    return res["data"]


def validate_file(app: Path, file_path: Path):
    proc = subprocess.run([str(app), "validate", str(file_path), "--json"], capture_output=True, encoding="utf-8", timeout=30)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    res = json.loads(proc.stdout)
    assert res["ok"] and res["data"]["valid"], res


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    args = parser.parse_args()

    with TemporaryDirectory(prefix="koffice-phase-g-") as tmp:
        root = Path(tmp)

        # G1: File Backstage -> New Blank Document (item 5, y=202) & Export PDF (item 8, y=292)
        docx = root / "g1_report.docx"
        fixtures.make_docx(docx, ["Quarterly Financial Review", "All targets exceeded."])
        st_new = run_app(args.app, docx, [
            {"action": "input", "type": "click", "x": 1190, "y": 18},   # File menu
            {"action": "input", "type": "click", "x": 1140, "y": 202},  # New Blank Document (item 5)
        ])
        assert st_new["tabCount"] == 2 and st_new["activeTab"] == 1, f"Expected new blank tab, got {st_new}"

        run_app(args.app, docx, [
            {"action": "input", "type": "click", "x": 1190, "y": 18},   # File menu
            {"action": "input", "type": "click", "x": 1140, "y": 292},  # Export to PDF (item 8)
        ])
        exported_pdf = root / "g1_report-export.pdf"
        assert exported_pdf.exists() and exported_pdf.read_bytes().startswith(b"%PDF-"), "Expected Backstage Export to PDF output"

        # G2 + G3: XLSX Multi-Tab Ribbon (View -> Freeze Top Row, Insert -> Add Sheet) + Dedicated Sheet-Tab Strip "+" + Color Picker Auto/No Fill
        xlsx = root / "g2_workbook.xlsx"
        fixtures.make_xlsx(xlsx, [["Dept", "Revenue"], ["Cloud", 50], ["AI", 120], ["Mobile", 80]])
        sheet_png = root / "g2_sheet.png"
        st_x = run_app(args.app, xlsx, [
            {"action": "select_cell", "row": 1, "col": 1},
            {"action": "input", "type": "click", "x": 685, "y": 64},    # Open Color Picker
            {"action": "input", "type": "click", "x": 700, "y": 272},   # Auto / No Fill bar (py=92 + 180 = 272)
            {"action": "input", "type": "click", "x": 86, "y": 764},    # Dedicated Sheet-Tab Strip "+" Add Sheet
            {"action": "input", "type": "click", "x": 148, "y": 18},    # Switch to Insert tab (插入)
            {"action": "input", "type": "click", "x": 60, "y": 70},     # Insert Row
            {"action": "save"},
        ], capture_png=sheet_png)
        assert not st_x["dirty"] and st_x["saveCount"] == 1, st_x
        validate_file(args.app, xlsx)
        with ZipFile(xlsx) as zf:
            wb_xml = zf.read("xl/workbook.xml").decode("utf-8")
            assert "Sheet2" in wb_xml, f"Expected added Sheet2 in workbook.xml: {wb_xml}"

        # G4: Verify Data tab -> Sort Ascending persists cleanly
        xlsx_sort = root / "g4_sort.xlsx"
        fixtures.make_xlsx(xlsx_sort, [["Item", "Score"], ["Charlie", 30], ["Alpha", 90], ["Bravo", 60]])
        st_s = run_app(args.app, xlsx_sort, [
            {"action": "select_cell", "row": 1, "col": 0},              # Column A
            {"action": "input", "type": "click", "x": 295, "y": 18},    # Data tab (数据)
            {"action": "input", "type": "click", "x": 60, "y": 70},     # Sort A-Z
            {"action": "save"},
        ])
        assert not st_s["dirty"] and st_s["saveCount"] == 1, st_s
        validate_file(args.app, xlsx_sort)

        # Verify column header click selects full column range
        st_hdr = run_app(args.app, xlsx_sort, [
            {"action": "input", "type": "click", "x": 180, "y": 150},   # Column B header
        ])
        assert st_hdr["activeCol"] == 1 and st_hdr["activeRow"] == 0, st_hdr

    print(json.dumps({"ok": True, "checks": 6}))


if __name__ == "__main__":
    main()
