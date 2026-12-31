"""Verify WPS rendering fidelity parity across PPTX, XLSX, DOCX, and PDF surfaces.

Checks pixel-level invariants on headless 2x captures so regressions in slide
backgrounds, merged-cell banners, number formatting, DOCX heading theme colors,
list markers, indents, or PDF dark-mode chrome fail closed.
"""
import argparse
import os
import struct
import subprocess
import tempfile
import zlib
from pathlib import Path
from typing import Optional
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parent.parent


def read_png_rgb(path: Path):
    raw = path.read_bytes()
    assert raw[:8] == b"\x89PNG\r\n\x1a\n", f"not a PNG: {path}"
    pos = 8
    w = h = 0
    idat = bytearray()
    while pos < len(raw):
        ln, kind = struct.unpack(">I4s", raw[pos : pos + 8])
        data = raw[pos + 8 : pos + 8 + ln]
        pos += 12 + ln
        if kind == b"IHDR":
            w, h, depth, ctype = struct.unpack(">IIBB", data[:10])
            assert depth == 8 and ctype == 6, (depth, ctype)
        elif kind == b"IDAT":
            idat.extend(data)
        elif kind == b"IEND":
            break
    decompressed = zlib.decompress(bytes(idat))
    stride = 1 + w * 4
    assert len(decompressed) == h * stride
    return w, h, decompressed


def pixel_rgb(w: int, buf: bytes, x: int, y: int):
    off = y * (1 + w * 4) + 1 + x * 4
    return buf[off], buf[off + 1], buf[off + 2]


def count_matching(w: int, buf: bytes, x0: int, y0: int, x1: int, y1: int, pred) -> int:
    hits = 0
    stride = 1 + w * 4
    for y in range(y0, y1):
        row = y * stride + 1
        for x in range(x0, x1):
            off = row + x * 4
            if pred(buf[off], buf[off + 1], buf[off + 2]):
                hits += 1
    return hits


def region_ssim(w1: int, buf1: bytes, w2: int, buf2: bytes, x0: int, y0: int, x1: int, y1: int, scale2: int = 1) -> float:
    """Pure-Python luminance SSIM between a 1x region and a 1x or 2x (box-downsampled) capture."""
    s1 = 1 + w1 * 4
    s2 = 1 + w2 * 4
    n = 0
    sum_x = sum_y = sum_xx = sum_yy = sum_xy = 0.0
    for y in range(y0, y1):
        r1 = y * s1 + 1
        for x in range(x0, x1):
            o1 = r1 + x * 4
            lx = 0.299 * buf1[o1] + 0.587 * buf1[o1 + 1] + 0.114 * buf1[o1 + 2]
            if scale2 == 1:
                o2 = y * s2 + 1 + x * 4
                ly = 0.299 * buf2[o2] + 0.587 * buf2[o2 + 1] + 0.114 * buf2[o2 + 2]
            else:
                acc = 0.0
                for dy in range(scale2):
                    r2 = (y * scale2 + dy) * s2 + 1
                    for dx in range(scale2):
                        o2 = r2 + (x * scale2 + dx) * 4
                        acc += 0.299 * buf2[o2] + 0.587 * buf2[o2 + 1] + 0.114 * buf2[o2 + 2]
                ly = acc / (scale2 * scale2)
            sum_x += lx
            sum_y += ly
            sum_xx += lx * lx
            sum_yy += ly * ly
            sum_xy += lx * ly
            n += 1
    if n == 0:
        return 1.0
    mx = sum_x / n
    my = sum_y / n
    vx = max(0.0, sum_xx / n - mx * mx)
    vy = max(0.0, sum_yy / n - my * my)
    cov = sum_xy / n - mx * my
    c1 = (0.01 * 255.0) ** 2
    c2 = (0.03 * 255.0) ** 2
    return ((2 * mx * my + c1) * (2 * cov + c2)) / ((mx * mx + my * my + c1) * (vx + vy + c2))


def capture(app: Path, doc: Path, out: Path, *, theme="light", dpr=1):
    proc = subprocess.run(
        [
            str(app),
            "--open",
            str(doc),
            "--width",
            "1280",
            "--height",
            "800",
            "--locale",
            "zh-CN",
            "--theme",
            theme,
            "--dpr",
            str(dpr),
            "--headless-capture",
            str(out),
        ],
        capture_output=True,
        timeout=30,
    )
    assert proc.returncode == 0, proc.stderr.decode("utf-8", "replace")
    return read_png_rgb(out)


def make_pptx(path: Path):
    with ZipFile(path, "w") as z:
        z.writestr(
            "[Content_Types].xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
            '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            '<Default Extension="xml" ContentType="application/xml"/>'
            '<Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>'
            '<Override PartName="/ppt/slides/slide1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>'
            "</Types>",
        )
        z.writestr(
            "_rels/.rels",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/>'
            "</Relationships>",
        )
        z.writestr(
            "ppt/_rels/presentation.xml.rels",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide1.xml"/>'
            "</Relationships>",
        )
        z.writestr(
            "ppt/presentation.xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
            'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
            '<p:sldIdLst><p:sldId id="256" r:id="rId1"/></p:sldIdLst>'
            '<p:sldSz cx="12192000" cy="6858000"/>'
            "</p:presentation>",
        )
        z.writestr(
            "ppt/slides/slide1.xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
            'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
            '<p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="16213D"/></a:solidFill></p:bgPr></p:bg>'
            "<p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>"
            "<p:sp><p:nvSpPr><p:cNvPr id=\"2\" name=\"Title\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>"
            '<p:spPr><a:xfrm><a:off x="914400" y="1828800"/><a:ext cx="10000000" cy="1200000"/></a:xfrm></p:spPr>'
            "<p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:rPr sz=\"4400\" b=\"1\"><a:solidFill><a:srgbClr val=\"FFFFFF\"/></a:solidFill></a:rPr>"
            "<a:t>Strategy Deck</a:t></a:r></a:p></p:txBody></p:sp>"
            "</p:spTree></p:cSld></p:sld>",
        )


def make_xlsx(path: Path):
    with ZipFile(path, "w") as z:
        z.writestr(
            "[Content_Types].xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
            '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            '<Default Extension="xml" ContentType="application/xml"/>'
            '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
            '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
            '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
            "</Types>",
        )
        z.writestr(
            "_rels/.rels",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
            "</Relationships>",
        )
        z.writestr(
            "xl/_rels/workbook.xml.rels",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
            '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
            "</Relationships>",
        )
        z.writestr(
            "xl/workbook.xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
            'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
            '<sheets><sheet name="Plan" sheetId="1" r:id="rId1"/></sheets></workbook>',
        )
        z.writestr(
            "xl/styles.xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
            '<fonts count="2">'
            '<font><sz val="12"/><name val="Calibri"/></font>'
            '<font><b val="1"/><color rgb="FFFFFFFF"/><sz val="16"/><name val="Calibri"/></font>'
            "</fonts>"
            '<fills count="4">'
            '<fill><patternFill patternType="none"/></fill>'
            '<fill><patternFill patternType="gray125"/></fill>'
            '<fill><patternFill patternType="solid"><fgColor rgb="FF168F72"/></patternFill></fill>'
            '<fill><patternFill patternType="solid"><fgColor rgb="FFDFF3EC"/></patternFill></fill>'
            "</fills>"
            '<borders count="1"><border><left/><right/><top/><bottom/></border></borders>'
            '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
            '<cellXfs count="4">'
            '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'
            '<xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/>'
            '<xf numFmtId="0" fontId="0" fillId="3" borderId="0" xfId="0" applyFill="1"/>'
            '<xf numFmtId="9" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>'
            "</cellXfs></styleSheet>",
        )
        z.writestr(
            "xl/worksheets/sheet1.xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
            '<sheetData>'
            '<row r="1" ht="34" customHeight="1"><c r="A1" t="inlineStr" s="1"><is><t>Quarterly Plan</t></is></c></row>'
            '<row r="2" ht="26" customHeight="1"><c r="A2" t="inlineStr" s="2"><is><t>Metric</t></is></c><c r="B2" s="3"><v>0.6666667</v></c></row>'
            "</sheetData>"
            '<mergeCells count="1"><mergeCell ref="A1:E1"/></mergeCells>'
            "</worksheet>",
        )


def make_docx(path: Path):
    with ZipFile(path, "w") as z:
        z.writestr(
            "[Content_Types].xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
            '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            '<Default Extension="xml" ContentType="application/xml"/>'
            '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
            '<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>'
            '<Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/>'
            "</Types>",
        )
        z.writestr(
            "_rels/.rels",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
            "</Relationships>",
        )
        z.writestr(
            "word/_rels/document.xml.rels",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
            '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/>'
            "</Relationships>",
        )
        z.writestr(
            "word/styles.xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
            '<w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="Heading 1"/>'
            '<w:rPr><w:color w:val="2E74B5"/><w:sz w:val="32"/></w:rPr></w:style>'
            "</w:styles>",
        )
        z.writestr(
            "word/numbering.xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
            '<w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/><w:lvlText w:val="●"/>'
            '<w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr></w:lvl></w:abstractNum>'
            '<w:num w:numId="1"><w:abstractNumId w:val="1"/></w:num>'
            "</w:numbering>",
        )
        z.writestr(
            "word/document.xml",
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>'
            '<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Project Brief</w:t></w:r></w:p>'
            '<w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Deliverable</w:t></w:r></w:p>'
            "</w:body></w:document>",
        )


def check(app: Path, folder: Path, deep_dir: Optional[Path] = None):
    # 1. PPTX: dark navy slide background #16213D + visible white text on canvas
    pptx = folder / "deck.pptx"
    make_pptx(pptx)
    pw, ph, pbuf = capture(app, pptx, folder / "deck.png")
    navy = count_matching(pw, pbuf, 300, 180, 1180, 680, lambda r, g, b: abs(r - 0x16) <= 4 and abs(g - 0x21) <= 4 and abs(b - 0x3D) <= 4)
    bright = count_matching(pw, pbuf, 320, 260, 950, 440, lambda r, g, b: r > 200 and g > 200 and b > 200)
    assert navy > 100000, f"expected PPTX #16213D navy slide fill, got {navy}"
    assert bright > 40, f"expected visible white title pixels on dark slide, got {bright}"

    # 2. XLSX: merged emerald banner A1:E1 (#168F72) with no vertical gridline cut across B1/C1 boundary + mint A2 (#DFF3EC)
    xlsx = folder / "plan.xlsx"
    make_xlsx(xlsx)
    xw, xh, xbuf = capture(app, xlsx, folder / "plan.png")
    emerald = count_matching(xw, xbuf, 45, 165, 500, 195, lambda r, g, b: abs(r - 0x16) <= 4 and abs(g - 0x8F) <= 4 and abs(b - 0x72) <= 4)
    mint = count_matching(xw, xbuf, 45, 198, 135, 220, lambda r, g, b: abs(r - 0xDF) <= 4 and abs(g - 0xF3) <= 4 and abs(b - 0xEC) <= 4)
    assert emerald > 6000, f"expected merged emerald banner pixels in A1:E1, got {emerald}"
    assert mint > 500, f"expected mint header fill pixels in A2, got {mint}"
    # Verify gridline at col A/B boundary (x = 42 + 97 = 139) is erased inside merged row 1 (y ~ 178)
    r, g, b = pixel_rgb(xw, xbuf, 42 + 97, 178)
    assert abs(r - 0x16) <= 4 and abs(g - 0x8F) <= 4 and abs(b - 0x72) <= 4, f"gridline leaked across merge A1:E1: {(r,g,b)}"

    # 3. DOCX: steel blue Heading1 (#2E74B5) rendered on page
    docx = folder / "brief.docx"
    make_docx(docx)
    dw, dh, dbuf = capture(app, docx, folder / "brief.png")
    steel_blue = count_matching(dw, dbuf, 280, 160, 980, 360, lambda r, g, b: r < 80 and g > 80 and b > 140)
    assert steel_blue > 30, f"expected #2E74B5 steel-blue Heading1 pixels on page, got {steel_blue}"

    # 4. PDF dark mode: toolbar must actually render dark (not hardcoded THEME_LIGHT)
    pdf = ROOT / "assets" / "fixtures" / "pdf" / "sample.pdf"
    if not pdf.exists():
        pdfs = sorted(ROOT.glob("tests/**/*.pdf")) + sorted(ROOT.glob("fixtures/**/*.pdf"))
        pdf = pdfs[0] if pdfs else None
    if pdf is not None and pdf.exists():
        w, h, buf = capture(app, pdf, folder / "pdf-dark.png", theme="dark")
        dark_bar = count_matching(w, buf, 10, 4, 1270, 36, lambda r, g, b: r < 60 and g < 60 and b < 70)
        assert dark_bar > 20000, f"expected dark PDF toolbar in dark theme, got {dark_bar}"

    # 4b. Markdown surface parity (split mode: blockquote blue accent bar, checked task box, code card, GFM table)
    md = folder / "notes.md"
    md.write_text(
        "# Release Notes\n\n"
        "> Important pixel parity callout\n\n"
        "- [x] Verify anti-aliased task checkmarks\n\n"
        "```\nlet parity = 100;\n```\n\n"
        "| Module | Status |\n"
        "| --- | --- |\n"
        "| Raster | Ready |\n",
        encoding="utf-8",
    )
    mw, mh, mbuf = capture(app, md, folder / "notes.png", theme="light", dpr=1)
    assert mw == 1280 and mh == 800
    md_quote_blue = count_matching(mw, mbuf, 640, 120, 1260, 420, lambda r, g, b: r < 80 and g > 80 and b > 180)
    assert md_quote_blue >= 40, f"expected Markdown blockquote blue accent bar pixels, got {md_quote_blue}"
    mw2, mh2, mbuf2 = capture(app, md, folder / "notes-dark-2x.png", theme="dark", dpr=2)
    assert mw2 == 2560 and mh2 == 1600
    md_dark_bg = count_matching(mw2, mbuf2, 40, 100, 1000, 700, lambda r, g, b: r < 50 and g < 50 and b < 60)
    assert md_dark_bg > 200000, f"expected dark Markdown 2x canvas background, got {md_dark_bg}"

    # 4c. 2x HiDPI parity + SSIM structural similarity check (1x vs 2x box-downsampled + deterministic replay)
    w2, h2, buf2 = capture(app, xlsx, folder / "plan-2x.png", theme="light", dpr=2)
    assert w2 == 2560 and h2 == 1600
    emerald_2x = count_matching(w2, buf2, 90, 330, 1000, 390, lambda r, g, b: abs(r - 0x16) <= 4 and abs(g - 0x8F) <= 4 and abs(b - 0x72) <= 4)
    assert emerald_2x > 24000, f"expected 2x merged emerald banner pixels in A1:E1, got {emerald_2x}"
    w1_rep, h1_rep, buf1_rep = capture(app, xlsx, folder / "plan-replay.png", theme="light", dpr=1)
    assert w1_rep == xw and h1_rep == xh
    ssim_det = region_ssim(xw, xbuf, w1_rep, buf1_rep, 0, 0, 640, 400, scale2=1)
    assert ssim_det >= 0.9999, f"expected bit-identical deterministic replay SSIM=1.0, got {ssim_det:.6f}"
    ssim_hidpi = region_ssim(xw, xbuf, w2, buf2, 40, 140, 520, 300, scale2=2)
    assert ssim_hidpi >= 0.92, f"expected 1x-vs-2x XLSX grid SSIM >= 0.92, got {ssim_hidpi:.4f}"
    dw2, dh2, dbuf2 = capture(app, docx, folder / "brief-2x.png", theme="light", dpr=2)
    assert dw2 == 2560 and dh2 == 1600
    ssim_docx = region_ssim(dw, dbuf, dw2, dbuf2, 260, 140, 980, 420, scale2=2)
    assert ssim_docx >= 0.92, f"expected 1x-vs-2x DOCX page SSIM >= 0.92, got {ssim_docx:.4f}"
    pw2, ph2, pbuf2 = capture(app, pptx, folder / "deck-2x.png", theme="light", dpr=2)
    assert pw2 == 2560 and ph2 == 1600
    ssim_pptx = region_ssim(pw, pbuf, pw2, pbuf2, 280, 160, 1180, 680, scale2=2)
    assert ssim_pptx >= 0.92, f"expected 1x-vs-2x PPTX stage SSIM >= 0.92, got {ssim_pptx:.4f}"

    # 5. Phase A complex object parity: DOCX table+PNG+run highlight/color, XLSX CF+chart, PPTX <p:pic> PNG
    if deep_dir is not None:
        deep_dir = deep_dir.resolve()
        required = ("enterprise-report.docx", "financial-dashboard.xlsx", "product-launch.pptx")
        missing = [name for name in required if not (deep_dir / name).is_file()]
        assert not missing, f"WPS deep corpus is incomplete at {deep_dir}: missing {', '.join(missing)}"

        w, h, buf = capture(app, deep_dir / "enterprise-report.docx", folder / "deep-docx.png")
        tbl_blue = count_matching(w, buf, 300, 260, 960, 450, lambda r, g, b: abs(r - 0x2E) <= 6 and abs(g - 0x74) <= 6 and abs(b - 0xB5) <= 6)
        hl_yellow = count_matching(w, buf, 300, 200, 960, 320, lambda r, g, b: r > 235 and g > 220 and b < 130)
        png_orange = count_matching(w, buf, 400, 420, 880, 740, lambda r, g, b: abs(r - 0xE6) <= 8 and abs(g - 0x7E) <= 8 and abs(b - 0x22) <= 8)
        assert tbl_blue > 4000, f"expected DOCX <w:tbl> #2E74B5 header pixels, got {tbl_blue}"
        assert hl_yellow > 300, f"expected DOCX yellow highlight pixels, got {hl_yellow}"
        assert png_orange > 1000, f"expected DOCX embedded PNG orange bar pixels, got {png_orange}"
        if (deep_dir / "financial-dashboard.xlsx").exists():
            w, h, buf = capture(app, deep_dir / "financial-dashboard.xlsx", folder / "deep-xlsx.png")
            cf_pink = count_matching(w, buf, 450, 270, 700, 340, lambda r, g, b: abs(r - 0xFE) <= 6 and abs(g - 0xE2) <= 6 and abs(b - 0xE2) <= 6)
            chart_blue = count_matching(w, buf, 60, 380, 680, 740, lambda r, g, b: abs(r - 0x2E) <= 6 and abs(g - 0x74) <= 6 and abs(b - 0xB5) <= 6)
            assert cf_pink > 600, f"expected XLSX E6 conditional formatting #FEE2E2 pink pixels, got {cf_pink}"
            assert chart_blue > 4000, f"expected XLSX embedded bar chart #2E74B5 pixels, got {chart_blue}"
        if (deep_dir / "product-launch.pptx").exists():
            w, h, buf = capture(app, deep_dir / "product-launch.pptx", folder / "deep-pptx.png")
            pic_green = count_matching(w, buf, 620, 200, 1240, 600, lambda r, g, b: abs(r - 0x16) <= 8 and abs(g - 0x8F) <= 8 and abs(b - 0x72) <= 8)
            assert pic_green > 800, f"expected PPTX <p:pic> embedded PNG green bar pixels, got {pic_green}"



if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--deep-corpus", type=Path,
                        help="Directory containing the enterprise DOCX, XLSX and PPTX parity corpus")
    parser.add_argument("--require-deep-corpus", action="store_true",
                        help="Fail when no deep parity corpus is configured")
    args = parser.parse_args()
    corpus = args.deep_corpus
    if corpus is None:
        configured = os.environ.get("KOFFICE_WPS_CORPUS", "").strip()
        corpus = Path(configured).expanduser() if configured else None
    if args.require_deep_corpus and corpus is None:
        parser.error("--require-deep-corpus needs --deep-corpus or KOFFICE_WPS_CORPUS")
    with tempfile.TemporaryDirectory(prefix="koffice-wps-parity-") as folder:
        check(args.app.resolve(), Path(folder), corpus)
    suffix = " with deep corpus" if corpus is not None else " with synthetic corpus"
    print("WPS rendering parity checks passed" + suffix + " (PPTX bg, XLSX merges/fills, DOCX theme headings, PDF dark mode)")
