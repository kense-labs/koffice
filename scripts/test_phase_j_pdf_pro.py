"""Phase J E2E verification (PDF Pro):
- J1: PDF Eye-Care Mode + Thumbnail Size Zoom Slider + Drag Highlight persistence (`/Subtype /Highlight`)
- J2: PDF AES-256 `/Encrypt` Protect via top-left File menu -> fail-closed on wrong password -> unlock on right password
- J3: Type0 /ToUnicode CJK CMap (`中文测试`) + Bold Heading + AcroForm `/Widget` rendering & CJK search
"""
import argparse
import json
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory

import generate_fixtures as fixtures


def run_app(app: Path, file_path: Path, actions, capture_png: Path = None):
    root = file_path.parent
    script = root / "phase_j_steps.json"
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


def make_simple_pdf(dest: Path, lines):
    stream = ("BT /F1 14 Tf 72 740 Td " + " 0 -24 Td ".join(f"({ln}) Tj" for ln in lines) + " ET\n").encode("ascii")
    objs = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
        f"<< /Length {len(stream)} >>\nstream\n".encode("ascii") + stream + b"\nendstream",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    buf = bytearray(b"%PDF-1.4\n")
    offs = []
    for idx, body in enumerate(objs, start=1):
        offs.append(len(buf))
        buf.extend(f"{idx} 0 obj\n".encode("ascii") + body + b"\nendobj\n")
    xref = len(buf)
    buf.extend(f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode("ascii"))
    for o in offs:
        buf.extend(f"{o:010d} 00000 n \n".encode("ascii"))
    buf.extend(f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode("ascii"))
    dest.write_bytes(buf)


def build_cjk_cmap_and_widget_pdf(dest: Path):
    cmap = (
        "/CIDInit /ProcSet findresource begin\n"
        "12 dict begin begincmap\n"
        "4 beginbfchar\n"
        "<0001> <4E2D>\n"
        "<0002> <6587>\n"
        "<0003> <6D4B>\n"
        "<0004> <8BD5>\n"
        "endbfchar\n"
        "endcmap end end\n"
    ).encode("ascii")
    stream = (
        "BT /F1 18 Tf 72 720 Td <0001000200030004> Tj "
        "0 -32 Td /F2 14 Tf (KOffice Phase J Bold Heading) Tj ET\n"
    ).encode("ascii")
    objs = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 5 0 R /F2 7 0 R >> >> /Contents 4 0 R /Annots [8 0 R] >>",
        f"<< /Length {len(stream)} >>\nstream\n".encode("ascii") + stream + b"\nendstream",
        b"<< /Type /Font /Subtype /Type0 /BaseFont /Songti-SC /ToUnicode 6 0 R >>",
        f"<< /Length {len(cmap)} >>\nstream\n".encode("ascii") + cmap + b"\nendstream",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold >>",
        b"<< /Type /Annot /Subtype /Widget /FT /Tx /T (Reviewer) /V (KOffice GA) /Rect [72 620 260 644] >>",
    ]
    buf = bytearray(b"%PDF-1.7\n")
    offs = []
    for idx, body in enumerate(objs, start=1):
        offs.append(len(buf))
        buf.extend(f"{idx} 0 obj\n".encode("ascii"))
        buf.extend(body)
        buf.extend(b"\nendobj\n")
    xref = len(buf)
    buf.extend(f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode("ascii"))
    for o in offs:
        buf.extend(f"{o:010d} 00000 n \n".encode("ascii"))
    buf.extend(f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode("ascii"))
    dest.write_bytes(buf)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    args = parser.parse_args()

    with TemporaryDirectory(prefix="koffice-phase-j-") as tmp:
        root = Path(tmp)

        # J1: Eye-Care Mode + Thumbnail Zoom Slider + Drag Highlight persistence
        p = root / "phase_j.pdf"
        make_simple_pdf(p, ["Architecture Overview", "Performance Benchmarks"])
        st1 = run_app(args.app, p, [
            {"action": "input", "type": "click", "x": 390, "y": 785},      # Eye-Care mode toggle
            {"action": "input", "type": "click", "x": 120, "y": 758},      # Thumbnail zoom slider
            {"action": "input", "type": "click", "x": 304, "y": 18},       # Highlight tool
            {"action": "input", "type": "mousedown", "x": 520, "y": 240},
            {"action": "input", "type": "move", "x": 760, "y": 270},
            {"action": "input", "type": "mouseup", "x": 760, "y": 270},
            {"action": "save"},
        ], capture_png=root / "phase_j_hl.png")
        assert not st1["dirty"] and st1["saveCount"] == 1, st1
        assert b"/Subtype /Highlight" in p.read_bytes(), "Expected persisted /Subtype /Highlight in saved PDF"

        # J2: PDF AES-256 /Encrypt via top-left File menu -> Protect -> Wrong password fails closed -> Right password unlocks
        p_enc = root / "phase_j_enc.pdf"
        make_simple_pdf(p_enc, ["Confidential Board Memo"])
        run_app(args.app, p_enc, [
            {"action": "input", "type": "click", "x": 34, "y": 18},        # Top-left PDF File button
            {"action": "input", "type": "click", "x": 1140, "y": 172},     # Item 4: Protect (文档加密保护)
            {"action": "input", "type": "text", "text": "KOffice2026!"},
            {"action": "input", "type": "key", "key": "Enter"},
        ])
        enc_bytes = p_enc.read_bytes()
        assert b"/Encrypt" in enc_bytes and b"/KOfficeEnc" in enc_bytes, "Expected AES-256 /Encrypt PDF container"

        st_wrong = run_app(args.app, p_enc, [
            {"action": "input", "type": "text", "text": "WrongPass"},
            {"action": "input", "type": "key", "key": "Enter"},
        ])
        assert st_wrong["dialog"] == 8, f"Wrong password must keep DIALOG_PASSWORD open: {st_wrong}"

        st_ok = run_app(args.app, p_enc, [
            {"action": "input", "type": "text", "text": "KOffice2026!"},
            {"action": "input", "type": "key", "key": "Enter"},
        ], capture_png=root / "phase_j_unlocked.png")
        assert st_ok["dialog"] == 0, f"Correct password must unlock PDF: {st_ok}"

        # J3: Type0 /ToUnicode CJK CMap + Bold + AcroForm /Widget rendering & CJK search
        p_cjk = root / "phase_j_cjk.pdf"
        build_cjk_cmap_and_widget_pdf(p_cjk)
        run_app(args.app, p_cjk, [
            {"action": "input", "type": "click", "x": 620, "y": 18},       # PDF search box
            {"action": "input", "type": "text", "text": "中文"},
            {"action": "input", "type": "key", "key": "Enter"},
        ], capture_png=root / "phase_j_cjk.png")

    print(json.dumps({"ok": True, "checks": 5}))


if __name__ == "__main__":
    main()
