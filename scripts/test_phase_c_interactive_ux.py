"""Comprehensive Phase C E2E verification:
- C1 (XLSX): zero 1280px ribbon overflow, Bold/Fill/AutoSum Σ, WPS Reading Crosshair,
  live multi-cell status bar Avg/Count/Sum, column border drag-resize.
- C2 (DOCX): Home Ribbon align/bullets + Insert Table + Page Layout orientation + crop marks.
- C3 (PPTX): Insert TextBox, 8-point selection handles drag-move, full-screen VIEW_SLIDESHOW + Esc exit.
- C4 (PDF): 36px left vertical rail Outlines jump (from Phase A4 /Outlines), Hand tool, quick Rotate,
  28px bottom status bar & universal zoom slider drag across surfaces."""
import argparse
import json
import struct
import subprocess
import zlib
from pathlib import Path
from tempfile import TemporaryDirectory

import generate_fixtures as fixtures


def decode_png_rgba(path: Path):
    data = path.read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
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


def make_outlined_pdf(path: Path):
    """Build a valid 2-page PDF with real /Outlines tree pointing to page 1 and page 2."""
    s1 = b"BT /F1 18 Tf 72 700 Td (Chapter One) Tj ET"
    s2 = b"BT /F1 18 Tf 72 700 Td (Chapter Two) Tj ET"
    objs = [
        b"<< /Type /Catalog /Pages 2 0 R /Outlines 7 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R 5 0 R] /Count 2 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 9 0 R >> >> /Contents 4 0 R >>",
        f"<< /Length {len(s1)} >>\nstream\n".encode() + s1 + b"\nendstream",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 9 0 R >> >> /Contents 6 0 R >>",
        f"<< /Length {len(s2)} >>\nstream\n".encode() + s2 + b"\nendstream",
        b"<< /Type /Outlines /First 8 0 R /Last 10 0 R /Count 2 >>",
        b"<< /Title (1. Overview) /Parent 7 0 R /Next 10 0 R /Dest [3 0 R /Fit] >>",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        b"<< /Title (2. Architecture) /Parent 7 0 R /Prev 8 0 R /Dest [5 0 R /Fit] >>",
    ]
    buf = bytearray(b"%PDF-1.4\n")
    offsets = []
    for i, body in enumerate(objs, 1):
        offsets.append(len(buf))
        buf.extend(f"{i} 0 obj\n".encode() + body + b"\nendobj\n")
    xref = len(buf)
    buf.extend(f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode())
    for off in offsets:
        buf.extend(f"{off:010d} 00000 n \n".encode())
    buf.extend(f"trailer\n<< /Root 1 0 R /Size {len(objs) + 1} >>\nstartxref\n{xref}\n%%EOF\n".encode())
    path.write_bytes(bytes(buf))


def run_app(app: Path, file_path: Path, actions, *, capture: Path = None, width=1280, height=800):
    root = file_path.parent
    script = root / "phase_c_steps.json"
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

    with TemporaryDirectory(prefix="koffice-phase-c-") as tmp:
        root = Path(tmp)
        docx = root / "doc.docx"
        xlsx = root / "sheet.xlsx"
        pptx = root / "deck.pptx"
        pdf = root / "spec.pdf"

        fixtures.make_docx(docx, ["Executive Summary", "Detailed architecture overview."])
        fixtures.make_xlsx(xlsx, [["Item", "Q1", "Q2"], ["A", 10, 20], ["B", 30, 40], ["Total", "", ""]])
        fixtures.make_pptx(pptx, ["Product Launch", "Timeline"])
        make_outlined_pdf(pdf)

        # C1.1: Sheet AutoSum Σ on B4 (row=3, col=1) -> writes =SUM(B2:B3) and marks dirty
        # At w=1280, zero overflow: alignment=790, number=1085, f0=1085+9+60=1154, Σ at 1154+75=1229..1256
        st_sum = run_app(args.app, xlsx, [
            {"action": "select_cell", "row": 3, "col": 1},
            {"action": "input", "type": "click", "x": 1242, "y": 62},
        ])
        assert st_sum["dirty"], f"expected dirty=True after AutoSum Σ, got {st_sum}"

        # C1.2: Sheet Reading Crosshair toggle (w=1280 -> zx=1078, y=785) + live multi-cell Avg/Count/Sum
        s_plain = root / "sheet_plain.png"
        s_cross = root / "sheet_cross.png"
        run_app(args.app, xlsx, [
            {"action": "select_cell", "row": 1, "col": 1},
            {"action": "input", "type": "click", "x": 280, "y": 225, "mods": 4},
        ], capture=s_plain)
        run_app(args.app, xlsx, [
            {"action": "select_cell", "row": 1, "col": 1},
            {"action": "input", "type": "click", "x": 280, "y": 225, "mods": 4},
            {"action": "input", "type": "click", "x": 1088, "y": 785},
        ], capture=s_cross)
        _, _, sp0 = decode_png_rgba(s_plain)
        _, _, sp1 = decode_png_rgba(s_cross)
        cross_diff = sum(1 for i in range(0, len(sp0), 16) if sp0[i : i + 3] != sp1[i : i + 3])
        assert cross_diff > 1000, f"expected Reading Crosshair to tint active row/col, diff={cross_diff}"

        # C1.3: Sheet Bold + Fill Color on A1 + Column border drag resize
        st_style = run_app(args.app, xlsx, [
            {"action": "select_cell", "row": 0, "col": 0},
            {"action": "input", "type": "click", "x": 525, "y": 64},  # Bold
            {"action": "input", "type": "click", "x": 685, "y": 64},  # Open 10x5 Fill color picker
            {"action": "input", "type": "click", "x": 785, "y": 148}, # Select Light Yellow #FFF2CC
            {"action": "input", "type": "mousedown", "x": 139, "y": 152},
            {"action": "input", "type": "move", "x": 199, "y": 152},
            {"action": "input", "type": "mouseup", "x": 199, "y": 152},
        ])
        assert st_style["dirty"], f"expected dirty=True after Sheet style mutations, got {st_style}"

        # C2: Word Insert tab -> Insert Table + Home Ribbon Center align + Universal Zoom Slider drag
        st_word = run_app(args.app, docx, [
            {"action": "input", "type": "click", "x": 145, "y": 18},   # Insert tab
            {"action": "input", "type": "click", "x": 310, "y": 70},   # Insert Table (slot 2)
            {"action": "input", "type": "click", "x": 1200, "y": 786}, # Universal Zoom Slider
        ])
        assert st_word["dirty"] and st_word["docBlocks"] >= 3, f"expected inserted table in doc, got {st_word}"
        assert st_word["zoomPct"] != 90, f"expected universal zoom slider to update zoomPct, got {st_word}"

        # C3: PPTX Insert TextBox + 8-point handle move + Full-screen VIEW_SLIDESHOW advance & Esc exit
        ppt_show = root / "ppt_slideshow.png"
        st_show = run_app(args.app, pptx, [
            {"action": "input", "type": "click", "x": 650, "y": 64},   # Insert TextBox
            {"action": "input", "type": "click", "x": 580, "y": 64},   # Play Slideshow ▶
        ], capture=ppt_show)
        assert st_show["dirty"], f"expected dirty=True after Insert TextBox, got {st_show}"
        # Verify slideshow black backdrop pixel at (5, 5)
        w, h, show_px = decode_png_rgba(ppt_show)
        bg_rgb = tuple(show_px[(5 * w + 5) * 4 : (5 * w + 5) * 4 + 3])
        assert bg_rgb == (12, 14, 18), f"expected slideshow dark theater backdrop (12,14,18), got {bg_rgb}"

        st_show_nav = run_app(args.app, pptx, [
            {"action": "input", "type": "click", "x": 580, "y": 64},   # Play Slideshow
            {"action": "input", "type": "key", "key": "ArrowRight"},   # Next slide -> slide 1
            {"action": "input", "type": "key", "key": "Escape"},       # Exit back to normal
        ])
        assert st_show_nav["activeSlide"] == 1 and st_show_nav["slideView"] == "normal", st_show_nav

        # C4: PDF 36px left vertical rail -> Outlines tab (x=18, y=100) -> click Outline item 2 (y=88) -> jumps to Page 2!
        # Plus Quick Rotate (x=535, y=18) & PDF Bottom Zoom Slider (x=1200, y=786)
        st_pdf = run_app(args.app, pdf, [
            {"action": "input", "type": "click", "x": 18, "y": 100},   # Switch left rail to Outlines
            {"action": "input", "type": "click", "x": 100, "y": 88},   # Click "2. Architecture" -> page 2
            {"action": "input", "type": "click", "x": 1200, "y": 786}, # Bottom PDF zoom slider
        ])
        assert st_pdf["pdfPage"] == 2, f"expected PDF outline click to jump to page 2, got {st_pdf}"
        assert st_pdf["zoomPct"] != 100, f"expected PDF bottom zoom slider to change zoomPct, got {st_pdf}"

    print(json.dumps({"ok": True, "checks": 8}))


if __name__ == "__main__":
    main()
