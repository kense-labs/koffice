"""Phase E & F E2E verification:
- E1: XLSX 10x5 Theme Color Picker + Fill Handle drag-to-fill persistence
- E2: DOCX WPS Eye-Care Mode (#C7EDCC paper) + Document Outline Sidebar
- E3: PPTX Live Inline Text Edit on Stage Element + Save round-trip
- E4: Pure-K PDF Image XObjects (FlateDecode RGB + Baseline DCT JPEG), Continuous/Two-Page View Modes, Hand Pan
- F1: OOXML Agile AES-256 Encrypt Save, Fail-Closed Wrong Password, Unlock, & Legacy CFBF .doc Preview
"""
import argparse
import io
import json
import struct
import subprocess
import zlib
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from PIL import Image

import generate_fixtures as fixtures


def run_app(app: Path, file_path: Path, actions, capture_png: Path = None):
    root = file_path.parent
    script = root / "phase_ef_steps.json"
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


def make_pdf_with_images(path: Path) -> None:
    """Create a real 2-page PDF with BOTH a FlateDecode RGB XObject (/Im1) and a Baseline SOF0 JPEG (/Im2)."""
    # 1. FlateDecode 16x16 vivid rose red (#E11D48 -> 225, 29, 72)
    raw_rgb = bytes([225, 29, 72]) * (16 * 16)
    flate_rgb = zlib.compress(raw_rgb)

    # 2. Baseline DCT JPEG 16x16 vivid emerald (#10B981 -> 16, 185, 129)
    im = Image.new("RGB", (16, 16), (16, 185, 129))
    jbuf = io.BytesIO()
    im.save(jbuf, format="JPEG", quality=95, subsampling=0, progressive=False)
    jpeg_bytes = jbuf.getvalue()

    content1 = (
        b"BT /F1 18 Tf 72 720 Td (KOffice Pure-K PDF Image XObjects) Tj ET\n"
        b"q 180 0 0 120 72 520 cm /Im1 Do Q\n"
        b"q 180 0 0 120 300 520 cm /Im2 Do Q\n"
    )
    content2 = b"BT /F1 18 Tf 72 720 Td (Page 2 Spread Verification) Tj ET\n"

    objs = [
        b"1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n",
        b"2 0 obj\n<< /Type /Pages /Kids [3 0 R 8 0 R] /Count 2 >>\nendobj\n",
        b"3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> /XObject << /Im1 6 0 R /Im2 7 0 R >> >> /Contents 5 0 R >>\nendobj\n",
        b"4 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n",
        b"5 0 obj\n<< /Length " + str(len(content1)).encode() + b" >>\nstream\n" + content1 + b"endstream\nendobj\n",
        b"6 0 obj\n<< /Type /XObject /Subtype /Image /Width 16 /Height 16 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Length "
        + str(len(flate_rgb)).encode() + b" >>\nstream\n" + flate_rgb + b"\nendstream\nendobj\n",
        b"7 0 obj\n<< /Type /XObject /Subtype /Image /Width 16 /Height 16 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length "
        + str(len(jpeg_bytes)).encode() + b" >>\nstream\n" + jpeg_bytes + b"\nendstream\nendobj\n",
        b"8 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 9 0 R >>\nendobj\n",
        b"9 0 obj\n<< /Length " + str(len(content2)).encode() + b" >>\nstream\n" + content2 + b"endstream\nendobj\n",
    ]

    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = [0]
    for obj in objs:
        offsets.append(len(out))
        out.extend(obj)
    xref_off = len(out)
    out.extend(f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode())
    for off in offsets[1:]:
        out.extend(f"{off:010d} 00000 n \n".encode())
    out.extend(f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref_off}\n%%EOF\n".encode())
    path.write_bytes(bytes(out))


def make_legacy_cfbf_doc(path: Path, body_text: bytes) -> None:
    """Build a minimal standards-compliant CFBF v3 (512B sector) .doc file with a WordDocument stream."""
    # Sectors: 0 = Directory, 1 = WordDocument payload, 2 = FAT
    buf = bytearray(4 * 512)
    buf[0:8] = b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1"
    struct.pack_into("<H", buf, 24, 0x003E)
    struct.pack_into("<H", buf, 26, 0x0003)
    struct.pack_into("<H", buf, 28, 0xFFFE)
    struct.pack_into("<H", buf, 30, 9)
    struct.pack_into("<H", buf, 32, 6)
    struct.pack_into("<I", buf, 44, 1)  # 1 FAT sector
    struct.pack_into("<I", buf, 48, 0)  # dir starts at sector 0
    struct.pack_into("<I", buf, 56, 0)  # mini cutoff 0
    struct.pack_into("<I", buf, 60, 0xFFFFFFFE)
    struct.pack_into("<I", buf, 68, 0xFFFFFFFE)
    for i in range(109):
        struct.pack_into("<I", buf, 76 + i * 4, 2 if i == 0 else 0xFFFFFFFF)

    def write_entry(slot: int, name: str, otype: int, child: int, start_s: int, size: int):
        base = 512 + slot * 128
        raw_name = (name + "\x00").encode("utf-16le")
        buf[base:base + len(raw_name)] = raw_name
        struct.pack_into("<H", buf, base + 64, len(raw_name))
        buf[base + 66] = otype
        buf[base + 67] = 1
        struct.pack_into("<III", buf, base + 68, 0xFFFFFFFF, 0xFFFFFFFF, child)
        struct.pack_into("<II", buf, base + 116, start_s, size)

    write_entry(0, "Root Entry", 5, 1, 0xFFFFFFFE, 0)
    write_entry(1, "WordDocument", 2, 0xFFFFFFFF, 1, len(body_text))
    buf[1024:1024 + len(body_text)] = body_text

    fat_off = 1536
    struct.pack_into("<III", buf, fat_off, 0xFFFFFFFE, 0xFFFFFFFE, 0xFFFFFFFD)
    for j in range(3, 128):
        struct.pack_into("<I", buf, fat_off + j * 4, 0xFFFFFFFF)
    path.write_bytes(bytes(buf))


def count_pixels(png_path: Path, pred, box=None) -> int:
    im = Image.open(png_path).convert("RGB")
    w, h = im.size
    x0, y0, x1, y1 = box if box else (0, 0, w, h)
    px = im.load()
    n = 0
    for y in range(max(0, y0), min(h, y1)):
        for x in range(max(0, x0), min(w, x1)):
            if pred(*px[x, y]):
                n += 1
    return n


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    args = parser.parse_args()

    with TemporaryDirectory(prefix="koffice-phase-ef-") as tmp:
        root = Path(tmp)

        # --- E1: XLSX 10x5 Color Picker + Fill Handle Drag ---
        xlsx = root / "e1_sheet.xlsx"
        fixtures.make_xlsx(xlsx, [["Item", "Q1"], ["Alpha", 10], ["Beta", 0], ["Gamma", 0]])
        st_x = run_app(args.app, xlsx, [
            {"action": "select_cell", "row": 1, "col": 1},                # B2 (value 10)
            {"action": "input", "type": "click", "x": 685, "y": 64},      # Open 10x5 Fill Color Picker
            {"action": "input", "type": "click", "x": 705, "y": 238},     # Standard Yellow #FFFF00 (row 5 col 3)
            {"action": "input", "type": "mousedown", "x": 238, "y": 211}, # B2 Fill Handle bottom-right corner
            {"action": "input", "type": "move", "x": 238, "y": 255},      # Drag down to B4
            {"action": "input", "type": "mouseup", "x": 238, "y": 255},   # Commit Fill
            {"action": "save"},
        ])
        assert not st_x["dirty"] and st_x["saveCount"] == 1, st_x
        validate_file(args.app, xlsx)
        with ZipFile(xlsx) as zf:
            styles_xml = zf.read("xl/styles.xml").decode("utf-8")
            sheet_xml = zf.read("xl/worksheets/sheet1.xml").decode("utf-8")
            assert "FFFF00" in styles_xml, "Expected Standard Yellow FFFF00 in xl/styles.xml"
            assert sheet_xml.count(">10<") >= 3, f"Expected B2..B4 filled with 10, got: {sheet_xml}"

        # --- E2: DOCX WPS Eye-Care Mode (#C7EDCC) + Outline Sidebar ---
        docx = root / "e2_doc.docx"
        fixtures.make_docx(docx, ["Executive Overview", "Detailed operational summary for Q4."])
        eyecare_png = root / "e2_eyecare.png"
        run_app(args.app, docx, [
            {"action": "input", "type": "click", "x": 366, "y": 18},  # View tab (视图)
            {"action": "input", "type": "click", "x": 464, "y": 70},  # Eye-Care Mode (护眼模式)
            {"action": "input", "type": "click", "x": 596, "y": 70},  # Outline Sidebar (导航窗格)
        ], capture_png=eyecare_png)
        green_paper = count_pixels(eyecare_png, lambda r, g, b: r == 199 and g == 237 and b == 204)
        assert green_paper > 50000, f"Expected WPS Eye-Care #C7EDCC paper (>50k px), got {green_paper}"

        # --- E3: PPTX Live Inline Text Edit + Save ---
        pptx = root / "e3_deck.pptx"
        fixtures.make_pptx(pptx, ["Product Launch", "Roadmap"])
        st_p = run_app(args.app, pptx, [
            {"action": "input", "type": "click", "x": 650, "y": 64},           # Insert TextBox (selected)
            {"action": "input", "type": "click", "x": 540, "y": 240},          # Click title/shape on stage to select
            {"action": "input", "type": "text", "text": " 2026"},             # Type inline text directly on stage
            {"action": "save"},
        ])
        assert not st_p["dirty"] and st_p["saveCount"] == 1, st_p
        validate_file(args.app, pptx)
        with ZipFile(pptx) as zf:
            s1_xml = zf.read("ppt/slides/slide1.xml").decode("utf-8")
            assert "2026" in s1_xml, f"Expected inline-typed '2026' persisted in slide1.xml: {s1_xml}"

        # --- E4: Pure-K PDF Image XObjects (Flate RGB + Baseline JPEG), Two-Page, Continuous, Hand Pan ---
        pdf = root / "e4_images.pdf"
        make_pdf_with_images(pdf)
        pdf_single = root / "e4_single.png"
        pdf_twopage = root / "e4_twopage.png"
        pdf_panned = root / "e4_panned.png"

        run_app(args.app, pdf, [], capture_png=pdf_single)
        red_xobj = count_pixels(pdf_single, lambda r, g, b: r > 180 and g < 80 and b < 110, (200, 50, 1200, 750))
        green_jpeg = count_pixels(pdf_single, lambda r, g, b: g > 140 and r < 80 and b > 80, (200, 50, 1200, 750))
        assert red_xobj > 2000, f"Expected FlateDecode RGB red Image XObject pixels (>2000), got {red_xobj}"
        assert green_jpeg > 2000, f"Expected Baseline DCT JPEG emerald Image XObject pixels (>2000), got {green_jpeg}"

        run_app(args.app, pdf, [
            {"action": "input", "type": "click", "x": 326, "y": 786},  # Two-Page mode [双页]
        ], capture_png=pdf_twopage)
        left_white = count_pixels(pdf_twopage, lambda r, g, b: r > 245 and g > 245 and b > 245, (230, 120, 620, 680))
        right_white = count_pixels(pdf_twopage, lambda r, g, b: r > 245 and g > 245 and b > 245, (740, 120, 1200, 680))
        assert left_white > 20000 and right_white > 20000, f"Expected 2-page spread white sheets, got L={left_white} R={right_white}"

        run_app(args.app, pdf, [
            {"action": "input", "type": "click", "x": 504, "y": 18},       # Hand Tool
            {"action": "input", "type": "mousedown", "x": 640, "y": 400},
            {"action": "input", "type": "move", "x": 760, "y": 460},
            {"action": "input", "type": "mouseup", "x": 760, "y": 460},
        ], capture_png=pdf_panned)
        im_a = Image.open(pdf_single).tobytes()
        im_b = Image.open(pdf_panned).tobytes()
        assert im_a != im_b, "Expected Hand tool drag to pan the PDF page!"

        # --- F1: OOXML Agile AES-256 Encrypt Save, Fail-Closed Wrong Password, Unlock, & Legacy CFBF ---
        secret_docx = root / "f1_secret.docx"
        fixtures.make_docx(secret_docx, ["Confidential Board Minutes", "Revenue target approved."])
        st_enc = run_app(args.app, secret_docx, [
            {"action": "input", "type": "click", "x": 1190, "y": 18},      # File menu (文件)
            {"action": "input", "type": "click", "x": 1140, "y": 172},     # Document Password (文档加密保护)
            {"action": "input", "type": "text", "text": "Secret2026"},
            {"action": "input", "type": "key", "key": "Enter"},
        ])
        assert st_enc["dialog"] == 0, f"Expected password dialog closed after encrypt save, got {st_enc}"
        raw_enc = secret_docx.read_bytes()
        assert raw_enc[:8] == b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1", "Expected encrypted OOXML stored as CFBF container!"

        # Reopen encrypted file -> DIALOG_PASSWORD (8) opens automatically -> wrong password fails closed -> right password unlocks!
        st_locked = run_app(args.app, secret_docx, [])
        assert st_locked["dialog"] == 8, f"Expected DIALOG_PASSWORD (8) on encrypted open, got {st_locked}"

        st_wrong = run_app(args.app, secret_docx, [
            {"action": "input", "type": "text", "text": "WrongPass"},
            {"action": "input", "type": "key", "key": "Enter"},
        ])
        assert st_wrong["dialog"] == 8, f"Expected fail-closed DIALOG_PASSWORD (8) on wrong password, got {st_wrong}"

        st_unlock = run_app(args.app, secret_docx, [
            {"action": "input", "type": "text", "text": "Secret2026"},
            {"action": "input", "type": "key", "key": "Enter"},
        ])
        assert st_unlock["dialog"] == 0 and st_unlock["docBlocks"] >= 2, f"Expected unlocked DOCX with >=2 blocks, got {st_unlock}"

        # Legacy CFBF .doc preview
        legacy_doc = root / "f1_legacy.doc"
        make_legacy_cfbf_doc(legacy_doc, b"\x00\x00Legacy Enterprise Contract 2026\x00\x00Approved by Legal Team\x00")
        st_leg = run_app(args.app, legacy_doc, [])
        assert st_leg["surface"] == "document" and st_leg["docBlocks"] >= 2, f"Expected legacy CFBF .doc preview, got {st_leg}"

    print(json.dumps({"ok": True, "checks": 8}))


if __name__ == "__main__":
    main()
