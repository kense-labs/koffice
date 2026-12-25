"""Generate bounded synthetic fixtures (>=12 per format across docx, xlsx, pptx, md, pdf)."""
import json
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "verification" / "fixtures"

XML_DECL = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
CT_NS = "http://schemas.openxmlformats.org/package/2006/content-types"
REL_NS = "http://schemas.openxmlformats.org/package/2006/relationships"
DOC_REL = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
W_NS = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
XL_NS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
P_NS = "http://schemas.openxmlformats.org/presentationml/2006/main"
A_NS = "http://schemas.openxmlformats.org/drawingml/2006/main"


def write_zip(path: Path, parts: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for name, content in parts.items():
            zf.writestr(name, content.encode("utf-8") if isinstance(content, str) else content)


def make_docx(path: Path, paragraphs: list) -> None:
    p_xml = "".join(f'<w:p><w:r><w:t xml:space="preserve">{p}</w:t></w:r></w:p>' for p in paragraphs)
    doc_xml = (
        f'{XML_DECL}<w:document xmlns:w="{W_NS}"><w:body>{p_xml}'
        '<w:sectPr><w:pgSz w:w="11906" w:h="16838"/>'
        '<w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440"/></w:sectPr>'
        '</w:body></w:document>'
    )
    ct = (
        f'{XML_DECL}<Types xmlns="{CT_NS}">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '</Types>'
    )
    rels = (
        f'{XML_DECL}<Relationships xmlns="{REL_NS}">'
        f'<Relationship Id="rId1" Type="{DOC_REL}/officeDocument" Target="word/document.xml"/>'
        '</Relationships>'
    )
    write_zip(path, {"[Content_Types].xml": ct, "_rels/.rels": rels, "word/document.xml": doc_xml})


def make_xlsx(path: Path, rows: list, sheet_name: str = "Sheet1") -> None:
    row_xml = []
    for r_idx, row in enumerate(rows, start=1):
        cells = []
        for c_idx, val in enumerate(row):
            col = chr(ord("A") + c_idx)
            ref = f"{col}{r_idx}"
            if isinstance(val, (int, float)):
                cells.append(f'<c r="{ref}" t="n"><v>{val}</v></c>')
            else:
                cells.append(f'<c r="{ref}" t="inlineStr"><is><t>{val}</t></is></c>')
        row_xml.append(f'<row r="{r_idx}">{"".join(cells)}</row>')
    sheet_xml = f'{XML_DECL}<worksheet xmlns="{XL_NS}"><sheetData>{"".join(row_xml)}</sheetData></worksheet>'
    wb_xml = (
        f'{XML_DECL}<workbook xmlns="{XL_NS}" xmlns:r="{DOC_REL}">'
        f'<sheets><sheet name="{sheet_name}" sheetId="1" r:id="rId1"/></sheets>'
        '<calcPr calcId="191029" fullCalcOnLoad="1"/></workbook>'
    )
    wb_rels = (
        f'{XML_DECL}<Relationships xmlns="{REL_NS}">'
        f'<Relationship Id="rId1" Type="{DOC_REL}/worksheet" Target="worksheets/sheet1.xml"/>'
        '</Relationships>'
    )
    ct = (
        f'{XML_DECL}<Types xmlns="{CT_NS}">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
        '</Types>'
    )
    rels = (
        f'{XML_DECL}<Relationships xmlns="{REL_NS}">'
        f'<Relationship Id="rId1" Type="{DOC_REL}/officeDocument" Target="xl/workbook.xml"/>'
        '</Relationships>'
    )
    write_zip(path, {
        "[Content_Types].xml": ct,
        "_rels/.rels": rels,
        "xl/workbook.xml": wb_xml,
        "xl/_rels/workbook.xml.rels": wb_rels,
        "xl/worksheets/sheet1.xml": sheet_xml,
    })


def make_pptx(path: Path, titles: list) -> None:
    ns = f'xmlns:p="{P_NS}" xmlns:r="{DOC_REL}" xmlns:a="{A_NS}"'
    parts = {}
    sld_ids = []
    pres_rels = [f'<Relationship Id="rId1" Type="{DOC_REL}/slideMaster" Target="slideMasters/slideMaster1.xml"/>']
    ct_overrides = [
        '<Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>',
        '<Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/>',
        '<Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/>',
    ]
    for idx, title in enumerate(titles, start=1):
        rid = f"rId{idx + 1}"
        sld_ids.append(f'<p:sldId id="{255 + idx}" r:id="{rid}"/>')
        pres_rels.append(f'<Relationship Id="{rid}" Type="{DOC_REL}/slide" Target="slides/slide{idx}.xml"/>')
        ct_overrides.append(
            f'<Override PartName="/ppt/slides/slide{idx}.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>'
        )
        parts[f"ppt/slides/slide{idx}.xml"] = (
            f'{XML_DECL}<p:sld {ns}><p:cSld><p:spTree>'
            '<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>'
            f'<p:sp><p:nvSpPr><p:cNvPr id="2" name="Title"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr/>'
            f'<p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>{title}</a:t></a:r></a:p></p:txBody></p:sp>'
            '</p:spTree></p:cSld></p:sld>'
        )
        parts[f"ppt/slides/_rels/slide{idx}.xml.rels"] = (
            f'{XML_DECL}<Relationships xmlns="{REL_NS}">'
            f'<Relationship Id="rId1" Type="{DOC_REL}/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>'
            '</Relationships>'
        )
    parts["ppt/presentation.xml"] = (
        f'{XML_DECL}<p:presentation {ns}><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>'
        f'<p:sldIdLst>{"".join(sld_ids)}</p:sldIdLst><p:sldSz cx="12192000" cy="6858000" type="screen16x9"/></p:presentation>'
    )
    parts["ppt/_rels/presentation.xml.rels"] = f'{XML_DECL}<Relationships xmlns="{REL_NS}">{"".join(pres_rels)}</Relationships>'
    tree = '<p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld>'
    parts["ppt/slideMasters/slideMaster1.xml"] = (
        f'{XML_DECL}<p:sldMaster {ns}>{tree}<p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst></p:sldMaster>'
    )
    parts["ppt/slideMasters/_rels/slideMaster1.xml.rels"] = (
        f'{XML_DECL}<Relationships xmlns="{REL_NS}">'
        f'<Relationship Id="rId1" Type="{DOC_REL}/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>'
        '</Relationships>'
    )
    parts["ppt/slideLayouts/slideLayout1.xml"] = f'{XML_DECL}<p:sldLayout {ns} type="blank">{tree}</p:sldLayout>'
    parts["ppt/slideLayouts/_rels/slideLayout1.xml.rels"] = (
        f'{XML_DECL}<Relationships xmlns="{REL_NS}">'
        f'<Relationship Id="rId1" Type="{DOC_REL}/slideMaster" Target="../slideMasters/slideMaster1.xml"/>'
        '</Relationships>'
    )
    parts["[Content_Types].xml"] = (
        f'{XML_DECL}<Types xmlns="{CT_NS}">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        f'{"".join(ct_overrides)}</Types>'
    )
    parts["_rels/.rels"] = (
        f'{XML_DECL}<Relationships xmlns="{REL_NS}">'
        f'<Relationship Id="rId1" Type="{DOC_REL}/officeDocument" Target="ppt/presentation.xml"/>'
        '</Relationships>'
    )
    write_zip(path, parts)


def make_minimal_pdf(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    safe = text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")
    stream = f"BT /F1 12 Tf 72 720 Td ({safe}) Tj ET\n".encode("latin-1", errors="replace")
    objs = [
        b"1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n",
        b"2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n",
        b"3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>\nendobj\n",
        f"4 0 obj\n<< /Length {len(stream)} >>\nstream\n".encode() + stream + b"endstream\nendobj\n",
        b"5 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n",
    ]
    out = bytearray(b"%PDF-1.4\n")
    offsets = [0]
    for obj in objs:
        offsets.append(len(out))
        out.extend(obj)
    xref_pos = len(out)
    out.extend(f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode())
    for off in offsets[1:]:
        out.extend(f"{off:010d} 00000 n \n".encode())
    out.extend(
        f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref_pos}\n%%EOF\n".encode()
    )
    path.write_bytes(bytes(out))


def main() -> None:
    manifest = {"docx": [], "xlsx": [], "pptx": [], "md": [], "pdf": []}

    # 12 DOCX fixtures (10 valid + 2 corrupt/security)
    for i in range(1, 11):
        p = FIXTURES / "docx" / f"doc_{i:02d}.docx"
        make_docx(p, [f"KOffice Document Sample {i}", f"中文段落与排版测试 #{i}", "Second paragraph for parity."])
        manifest["docx"].append({"path": str(p.relative_to(ROOT)), "valid": True})
    bad_docx = FIXTURES / "docx" / "doc_11_corrupt.docx"
    bad_docx.write_bytes(b"corrupt-not-zip")
    manifest["docx"].append({"path": str(bad_docx.relative_to(ROOT)), "valid": False})
    xxe_docx = FIXTURES / "docx" / "doc_12_xxe.docx"
    write_zip(xxe_docx, {
        "[Content_Types].xml": f'{XML_DECL}<Types xmlns="{CT_NS}"/>',
        "_rels/.rels": f'{XML_DECL}<Relationships xmlns="{REL_NS}"/>',
        "word/document.xml": f'{XML_DECL}<!DOCTYPE a [<!ENTITY x SYSTEM "file:///etc/passwd">]><w:document/>',
    })
    manifest["docx"].append({"path": str(xxe_docx.relative_to(ROOT)), "valid": False})

    # 12 XLSX fixtures (10 valid + 2 corrupt)
    for i in range(1, 11):
        p = FIXTURES / "xlsx" / f"sheet_{i:02d}.xlsx"
        make_xlsx(p, [["Item", "Qty", "Price"], [f"Widget-{i}", i * 2, 10.5 * i]], f"Plan{i}")
        manifest["xlsx"].append({"path": str(p.relative_to(ROOT)), "valid": True})
    for idx, payload in [(11, b"not-an-xlsx"), (12, b"PK\x03\x04truncated")]:
        p = FIXTURES / "xlsx" / f"sheet_{idx:02d}_corrupt.xlsx"
        p.write_bytes(payload)
        manifest["xlsx"].append({"path": str(p.relative_to(ROOT)), "valid": False})

    # 12 PPTX fixtures (10 valid + 2 corrupt)
    for i in range(1, 11):
        p = FIXTURES / "pptx" / f"deck_{i:02d}.pptx"
        make_pptx(p, [f"KOffice Deck {i}", f"演示文稿第 {i} 页"])
        manifest["pptx"].append({"path": str(p.relative_to(ROOT)), "valid": True})
    for idx, payload in [(11, b"not-a-pptx"), (12, b"")]:
        p = FIXTURES / "pptx" / f"deck_{idx:02d}_corrupt.pptx"
        p.write_bytes(payload)
        manifest["pptx"].append({"path": str(p.relative_to(ROOT)), "valid": False})

    # 12 Markdown fixtures
    (FIXTURES / "md").mkdir(parents=True, exist_ok=True)
    for i in range(1, 13):
        p = FIXTURES / "md" / f"note_{i:02d}.md"
        p.write_text(f"# KOffice Markdown {i}\n\n- [x] Task done\n- [ ] 待办事项 {i}\n\n| Col | Val |\n| --- | --- |\n| A | {i} |\n", encoding="utf-8")
        manifest["md"].append({"path": str(p.relative_to(ROOT)), "valid": True})

    # 12 PDF fixtures (10 valid + 2 corrupt)
    for i in range(1, 11):
        p = FIXTURES / "pdf" / f"page_{i:02d}.pdf"
        make_minimal_pdf(p, f"KOffice PDF Fixture {i}")
        manifest["pdf"].append({"path": str(p.relative_to(ROOT)), "valid": True})
    for idx, payload in [(11, b"not-a-pdf"), (12, b"%PDF-1.4\nbroken")]:
        p = FIXTURES / "pdf" / f"page_{idx:02d}_corrupt.pdf"
        p.write_bytes(payload)
        manifest["pdf"].append({"path": str(p.relative_to(ROOT)), "valid": False})

    (FIXTURES / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    counts = {k: len(v) for k, v in manifest.items()}
    print("Generated synthetic fixtures:", counts)


if __name__ == "__main__":
    main()
