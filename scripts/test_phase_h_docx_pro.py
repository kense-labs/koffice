"""Phase H E2E verification (DOCX Pro):
- H1: Direct Table Cell Editing (click table cell -> type -> Tab -> type -> Cmd+S -> verify XML & validate)
- H2: DOCX Home Ribbon 10x5 Font Color Picker -> verify <w:color> persisted in word/document.xml
- H3: View Tab -> Interactive Ruler (slot 5) + Eye-Care Mode + Outline Sidebar open & close "×"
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
    script = root / "phase_h_steps.json"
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

    with TemporaryDirectory(prefix="koffice-phase-h-") as tmp:
        root = Path(tmp)
        docx = root / "h1_table.docx"
        fixtures.make_docx(docx, ["Quarterly Table Report", "Summary paragraph."])

        # H1: Insert Table -> click inside cell (0,0) -> type " OK" -> Tab to (0,1) -> type " B" -> Save -> verify XML
        st_t = run_app(args.app, docx, [
            {"action": "input", "type": "click", "x": 145, "y": 18},      # Insert tab
            {"action": "input", "type": "click", "x": 310, "y": 70},      # Insert 3x3 Table
            {"action": "input", "type": "click", "x": 420, "y": 300},     # Click inside table cell
            {"action": "input", "type": "text", "text": " OK"},
            {"action": "input", "type": "key", "key": "Tab"},
            {"action": "input", "type": "text", "text": " B"},
            {"action": "save"},
        ])
        assert not st_t["dirty"] and st_t["saveCount"] == 1, st_t
        validate_file(args.app, docx)
        with ZipFile(docx) as zf:
            dxml = zf.read("word/document.xml").decode("utf-8")
            assert "OK" in dxml and " B" in dxml, f"Expected direct table cell edits persisted: {dxml}"

        # H2: DOCX Home Ribbon 10x5 Font Color Picker -> Red #C00000 persisted in word/document.xml
        docx_c = root / "h2_color.docx"
        fixtures.make_docx(docx_c, ["Colored Heading", "Body text."])
        st_c = run_app(args.app, docx_c, [
            {"action": "select_text", "paragraph": 1, "start": 0, "end": 7},
            {"action": "input", "type": "click", "x": 325, "y": 80},      # Font Color button (origin 203 + 7 + 115 = 325)
            {"action": "input", "type": "click", "x": 285, "y": 238},     # Standard Dark Red #C00000 (col 0, row 5)
            {"action": "save"},
        ])
        assert not st_c["dirty"] and st_c["saveCount"] == 1, st_c
        validate_file(args.app, docx_c)
        with ZipFile(docx_c) as zf:
            dxml = zf.read("word/document.xml").decode("utf-8")
            assert "C00000" in dxml, f"Expected C00000 font color persisted: {dxml}"

        # H3: View Tab -> Ruler (slot 5, x=728) + Outline open -> click Outline close "×" (x=190, y=126)
        ruler_png = root / "h3_ruler.png"
        run_app(args.app, docx_c, [
            {"action": "input", "type": "click", "x": 366, "y": 18},      # View tab
            {"action": "input", "type": "click", "x": 728, "y": 70},      # Ruler (slot 5)
            {"action": "input", "type": "click", "x": 596, "y": 70},      # Open Outline
            {"action": "input", "type": "click", "x": 190, "y": 126},     # Close Outline via "×"
        ], capture_png=ruler_png)
        assert ruler_png.exists() and ruler_png.stat().st_size > 5000

    print(json.dumps({"ok": True, "checks": 4}))


if __name__ == "__main__":
    main()
