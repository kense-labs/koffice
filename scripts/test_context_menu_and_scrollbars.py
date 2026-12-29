"""E2E verification for Phase B: right-click context menus, draggable scrollbars,
spreadsheet right-edge dead-gutter fix, File Backstage menu, and PPTX rail/notes."""
import argparse
import json
import struct
import subprocess
import zlib
from pathlib import Path
from tempfile import TemporaryDirectory

import generate_fixtures as fixtures
from test_pdf_desktop import fixture as make_pdf_bytes


def decode_png_rgba(path: Path):
    data = path.read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", "Not a PNG"
    pos = 8
    w = h = 0
    idat = bytearray()
    while pos < len(data):
        length = struct.unpack_from(">I", data, pos)[0]
        ctype = data[pos + 4 : pos + 8]
        chunk = data[pos + 8 : pos + 8 + length]
        pos += 12 + length
        if ctype == b"IHDR":
            w, h = struct.unpack_from(">II", chunk, 0)
        elif ctype == b"IDAT":
            idat.extend(chunk)
        elif ctype == b"IEND":
            break
    raw = zlib.decompress(bytes(idat))
    stride = w * 4
    out = bytearray(h * stride)
    for y in range(h):
        f = raw[y * (stride + 1)]
        row = raw[y * (stride + 1) + 1 : (y + 1) * (stride + 1)]
        dst = y * stride
        if f == 0:
            out[dst : dst + stride] = row
        else:
            for x in range(stride):
                a = out[dst + x - 4] if x >= 4 else 0
                b = out[dst - stride + x] if y > 0 else 0
                c = out[dst - stride + x - 4] if (y > 0 and x >= 4) else 0
                if f == 1:
                    val = (row[x] + a) & 0xFF
                elif f == 2:
                    val = (row[x] + b) & 0xFF
                elif f == 3:
                    val = (row[x] + ((a + b) >> 1)) & 0xFF
                else:
                    p = a + b - c
                    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                    pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                    val = (row[x] + pr) & 0xFF
                out[dst + x] = val
    return w, h, out


def run_app(app: Path, file_path: Path, actions, *, capture: Path = None, width=1280, height=800):
    root = file_path.parent
    script = root / "phase_b_steps.json"
    script.write_text(json.dumps(actions, ensure_ascii=False), encoding="utf-8")
    cmd = [
        str(app), "--open", str(file_path),
        "--width", str(width), "--height", str(height),
        "--script", str(script), "--json",
    ]
    if capture is not None:
        cmd.extend(["--headless-capture", str(capture)])
    proc = subprocess.run(cmd, capture_output=True, encoding="utf-8", timeout=30)
    assert proc.returncode == 0, f"failed: {proc.stdout}\n{proc.stderr}"
    res = json.loads(proc.stdout)
    assert res["ok"], res
    return res["data"]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    args = parser.parse_args()

    with TemporaryDirectory(prefix="koffice-phase-b-") as tmp:
        root = Path(tmp)
        docx = root / "long.docx"
        xlsx = root / "grid.xlsx"
        pptx = root / "deck.pptx"
        pdf = root / "pages.pdf"

        fixtures.make_docx(docx, [f"Paragraph line {i} — enterprise report body text." for i in range(45)])
        fixtures.make_xlsx(xlsx, [["Item", "Q1", "Q2", "Q3", "Q4"], ["Alpha", "10", "20", "30", "40"]])
        fixtures.make_pptx(pptx, ["Launch Deck", "Roadmap"])
        pdf.write_bytes(make_pdf_bytes())

        # 1. Right-click context menu on Spreadsheet -> opens & executes Format Cells (item 6: y + 6 + 6*30 + 10)
        cm_png = root / "sheet_cm.png"
        run_app(args.app, xlsx, [
            {"action": "input", "type": "right_click", "x": 300, "y": 260},
        ], capture=cm_png)
        # Item index 6 is chrome.dialog.formatCellsTitle (Cut=0,Copy=1,Paste=2,Row=3,Col=4,Merge=5,Format=6)
        st_fmt = run_app(args.app, xlsx, [
            {"action": "input", "type": "right_click", "x": 300, "y": 260},
            {"action": "input", "type": "move", "x": 360, "y": 260 + 6 + 6 * 30 + 12},
            {"action": "input", "type": "click", "x": 360, "y": 260 + 6 + 6 * 30 + 12},
        ])
        assert st_fmt["dialog"] == 5, f"expected DIALOG_FORMAT_CELLS(5), got {st_fmt}"

        # 2. Right-click context menu on Presentation -> Duplicate Slide (item 3: y + 6 + 3*30 + 12)
        st_dup = run_app(args.app, pptx, [
            {"action": "input", "type": "right_click", "x": 500, "y": 300},
            {"action": "input", "type": "click", "x": 550, "y": 300 + 6 + 3 * 30 + 12},
        ])
        assert st_dup["deckSlides"] == 3, f"expected 3 slides after right-click duplicate, got {st_dup}"

        # 3. Right-click context menu on PDF -> Rotate Right (item 6: y + 6 + 6*30 + 12)
        st_rot = run_app(args.app, pdf, [
            {"action": "input", "type": "right_click", "x": 500, "y": 260},
            {"action": "input", "type": "click", "x": 550, "y": 260 + 6 + 6 * 30 + 12},
        ])
        assert st_rot["dirty"], f"expected dirty=True after right-click PDF rotate, got {st_rot}"

        # 4. File Backstage dropdown -> Toggle Theme (item 2: 34 + 6 + 2*30 + 12 = 112)
        st_theme = run_app(args.app, docx, [
            {"action": "input", "type": "click", "x": 1190, "y": 18},
            {"action": "input", "type": "click", "x": 1160, "y": 112},
        ])
        assert st_theme["theme"] == "dark", f"expected dark theme after File menu toggle, got {st_theme}"

        # 5. Document vertical scrollbar drag scrolls viewport
        doc_top = root / "doc_top.png"
        doc_scrolled = root / "doc_scrolled.png"
        run_app(args.app, docx, [], capture=doc_top)
        run_app(args.app, docx, [
            {"action": "input", "type": "mousedown", "x": 1273, "y": 180},
            {"action": "input", "type": "move", "x": 1273, "y": 540},
            {"action": "input", "type": "mouseup", "x": 1273, "y": 540},
        ], capture=doc_scrolled)
        _, _, p0 = decode_png_rgba(doc_top)
        _, _, p1 = decode_png_rgba(doc_scrolled)
        diff_px = sum(1 for i in range(0, len(p0), 16) if p0[i : i + 3] != p1[i : i + 3])
        assert diff_px > 500, f"expected scrollbar drag to shift document pixels, diff={diff_px}"

        # 6. Spreadsheet right-edge dead gutter eliminated (grid lines extend past x=1228 to x=1265)
        sheet_png = root / "sheet_full.png"
        run_app(args.app, xlsx, [], capture=sheet_png)
        w, h, spx = decode_png_rgba(sheet_png)
        # Scan y=140..220 at x=1245 for horizontal gridline pixels (#DFDFDF) that prove col M+ spans the right edge
        non_white = sum(
            1 for y in range(140, 220)
            if tuple(spx[(y * w + 1245) * 4 : (y * w + 1245) * 4 + 3]) != (255, 255, 255)
        )
        assert non_white >= 3, f"dead white gutter still present at x=1245: non_white={non_white}"

        # 7. PPTX left rail [Slides | Outline] toggle & compact notes expand on click
        ppt_thumbs = root / "ppt_thumbs.png"
        ppt_outline = root / "ppt_outline.png"
        run_app(args.app, pptx, [], capture=ppt_thumbs)
        st_outline = run_app(args.app, pptx, [
            {"action": "input", "type": "click", "x": 135, "y": 756},
        ], capture=ppt_outline)
        _, _, t0 = decode_png_rgba(ppt_thumbs)
        _, _, t1 = decode_png_rgba(ppt_outline)
        rail_diff = sum(
            1
            for y in range(130, 720, 4)
            for x in range(10, 175, 4)
            if t0[(y * 1280 + x) * 4 : (y * 1280 + x) * 4 + 3]
            != t1[(y * 1280 + x) * 4 : (y * 1280 + x) * 4 + 3]
        )
        assert rail_diff > 100, f"expected Outline rail toggle to change left rail pixels, diff={rail_diff}"

        st_notes = run_app(args.app, pptx, [
            {"action": "input", "type": "click", "x": 500, "y": 748},
        ])
        assert st_notes["notesFocused"], f"expected compact notes click to focus notes, got {st_notes}"

    print(json.dumps({"ok": True, "checks": 7}))


if __name__ == "__main__":
    main()
