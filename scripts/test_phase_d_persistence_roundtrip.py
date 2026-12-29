"""Phase D persistence round-trip E2E: verifies GUI clicks persist to OOXML on Save,
survive reopen + validate, and cleanly support Undo/Redo."""
import argparse
import json
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

import generate_fixtures as fixtures


def run_app(app: Path, file_path: Path, actions):
    root = file_path.parent
    script = root / "phase_d_steps.json"
    script.write_text(json.dumps(actions, ensure_ascii=False), encoding="utf-8")
    cmd = [
        str(app), "--open", str(file_path),
        "--width", "1280", "--height", "800",
        "--script", str(script), "--json",
    ]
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

    with TemporaryDirectory(prefix="koffice-phase-d-") as tmp:
        root = Path(tmp)
        xlsx = root / "persisted.xlsx"
        docx = root / "persisted.docx"
        pptx = root / "persisted.pptx"

        fixtures.make_xlsx(xlsx, [["Item", "Q1", "Q2"], ["Alpha", 10, 20], ["Beta", 30, 40]])
        fixtures.make_docx(docx, ["Project Charter", "Execution details."])
        fixtures.make_pptx(pptx, ["Cover Slide", "Summary"])

        # 1. XLSX: Bold + Fill Color (via 10x5 Color Picker) + Merge (A1:B1) -> Save -> Reopen -> check XML styles + mergeCells
        st_x = run_app(args.app, xlsx, [
            {"action": "select_cell", "row": 0, "col": 0},
            {"action": "input", "type": "click", "x": 525, "y": 64},  # Bold
            {"action": "input", "type": "click", "x": 685, "y": 64},  # Open 10x5 Fill Color Picker
            {"action": "input", "type": "click", "x": 785, "y": 148}, # Select Light Yellow #FFF2CC (row 1, col 7)
            {"action": "input", "type": "click", "x": 180, "y": 175, "mods": 4},  # Shift-click B1
            {"action": "input", "type": "click", "x": 1062, "y": 64},  # Merge
            {"action": "save"},
        ])
        assert not st_x["dirty"] and st_x["undoDepth"] == 3 and st_x["saveCount"] == 1, st_x
        validate_file(args.app, xlsx)
        with ZipFile(xlsx) as zf:
            styles_xml = zf.read("xl/styles.xml").decode("utf-8")
            sheet_xml = zf.read("xl/worksheets/sheet1.xml").decode("utf-8")
            assert "FFF2CC" in styles_xml, "Expected fill FFF2CC persisted in xl/styles.xml"
            assert "<b" in styles_xml, "Expected bold <b/> persisted in xl/styles.xml"
            assert "mergeCell" in sheet_xml, "Expected <mergeCell> persisted in sheet1.xml"

        # Verify Undo crosses Save cleanly on XLSX
        st_xu = run_app(args.app, xlsx, [
            {"action": "select_cell", "row": 1, "col": 0},
            {"action": "input", "type": "click", "x": 525, "y": 64},  # Bold
            {"action": "shortcut", "key": "z", "mods": 1},            # Undo
        ])
        assert not st_xu["dirty"] and st_xu["redoDepth"] == 1, st_xu

        # 2. DOCX: Insert Table (3x3) + Toggle Landscape Orientation -> Save -> Reopen -> check XML
        st_d = run_app(args.app, docx, [
            {"action": "input", "type": "click", "x": 145, "y": 18},   # Insert tab
            {"action": "input", "type": "click", "x": 310, "y": 70},   # Insert Table
            {"action": "input", "type": "click", "x": 200, "y": 18},   # Layout tab
            {"action": "input", "type": "click", "x": 450, "y": 70},   # Orientation
            {"action": "save"},
        ])
        assert not st_d["dirty"] and st_d["undoDepth"] == 2 and st_d["saveCount"] == 1, st_d
        validate_file(args.app, docx)
        with ZipFile(docx) as zf:
            doc_xml = zf.read("word/document.xml").decode("utf-8")
            assert "<w:tbl>" in doc_xml, "Expected <w:tbl> persisted in word/document.xml"
            assert 'orient="landscape"' in doc_xml, "Expected landscape pgSz persisted in word/document.xml"
        # Reopen DOCX and confirm table block is loaded!
        st_d_re = run_app(args.app, docx, [])
        assert st_d_re["docBlocks"] >= 3, f"expected persisted table on reopen, got {st_d_re}"

        # 3. PPTX: Insert TextBox -> Save -> Reopen -> check XML & validate
        st_p = run_app(args.app, pptx, [
            {"action": "input", "type": "click", "x": 650, "y": 64},   # Insert TextBox
            {"action": "save"},
        ])
        assert not st_p["dirty"] and st_p["undoDepth"] == 1 and st_p["saveCount"] == 1, st_p
        validate_file(args.app, pptx)
        with ZipFile(pptx) as zf:
            s1_xml = zf.read("ppt/slides/slide1.xml").decode("utf-8")
            assert "新建文本框" in s1_xml, "Expected inserted text box persisted in slide1.xml"

    print(json.dumps({"ok": True, "checks": 5}))


if __name__ == "__main__":
    main()
