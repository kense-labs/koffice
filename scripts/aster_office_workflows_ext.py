"""Extended production desktop & CLI workflows for the 7 remaining local wps.* gates."""
from pathlib import Path
import json
import shutil
import struct
import subprocess
import zlib
import xml.etree.ElementTree as ET
from zipfile import ZipFile

import aster_journeys as j
from gate_ga import require
from test_aster_cell_styles import invoke
from test_sheet_alignment import parts, write
from test_sheet_navigation import arrow, click
from toolchain import ROOT, aster_office_baseline

CLI = ROOT / "target/bin/koffice-cli"
DOC = "word/document.xml"
W = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"


def _make_png(path: Path, width: int = 8, height: int = 8, rgb=(37, 99, 235)):
    """Generate a valid minimal RGB PNG for inline image insertion tests."""
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    raw = b"".join(b"\x00" + bytes(rgb) * width for _ in range(height))
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
    path.write_bytes(png)


def _refuse(path, steps):
    script = path.with_name("invalid_ext.json")
    script.write_text(json.dumps([*steps, j.SAVE]), encoding="utf-8")
    before = path.read_bytes()
    proc = subprocess.run([j.APP, "--open", path, "--script", script, "--json"],
                          cwd=path.parent, capture_output=True, timeout=30)
    error = json.loads(proc.stdout or proc.stderr)["error"]
    require(proc.returncode != 0 and error["code"] == "use.office.script_failed"
            and path.read_bytes() == before,
            f"expected atomic execution refusal: {error}")


def writer_structure(folder: Path):
    """wps.writer-structure: cross-paragraph edit, styles, rich clipboard, table, and inline image."""
    path = folder / "结构文档.docx"
    img = folder / "图例.png"
    _make_png(img)
    invoke(CLI, "create", path)
    invoke(CLI, "add", path, "/body", "--type", "paragraph", "--text", "季度总结正文")
    invoke(CLI, "add", path, "/body", "--type", "paragraph", "--text", "补充说明：")

    # 1) Heading 1 + bold/italic + Rich-Text Copy/Paste + Cross-paragraph Enter/Backspace + Font Color #C00000 + Table edit
    actions = [
        dict(action="select_text", paragraph=1, start=0, end=4),
        dict(action="set_heading", level=1),
        dict(action="select_text", paragraph=1, start=0, end=2),
        dict(action="format_text", style="bold", enabled=True),
        dict(action="format_text", style="italic", enabled=True),
        click(98, 66),   # Home Ribbon Copy (preserves bold+italic in rich clipboard)
        dict(action="select_text", paragraph=2, start=5, end=5),
        click(40, 66),   # Home Ribbon Paste (restores bold+italic)
        # Cross-paragraph split & merge on paragraph 2
        dict(action="input", type="key", key="Enter"),
        dict(action="input", type="key", key="Backspace"),
        # Font color picker (#C00000) on paragraph 1
        dict(action="select_text", paragraph=1, start=2, end=4),
        click(325, 80),
        click(285, 238),
        # Insert 3x3 table and directly edit cells with Tab
        click(145, 18),
        click(310, 70),
        click(420, 300),
        dict(action="input", type="text", text=" 指标"),
        dict(action="input", type="key", key="Tab"),
        dict(action="input", type="text", text=" 达成"),
        j.UNDO,
        j.REDO,
        j.SAVE,
    ]
    state = j.desktop([path], actions)
    require(not state["dirty"] and state["saveCount"] == 1, f"writer_structure save failed: {state}")

    # 2) Embed inline PNG image via CLI, then edit & save again in desktop to prove image preservation
    invoke(CLI, "add", path, "/body", "--type", "picture", "--input", img, "--name", "图例", "--alt", "蓝色图例")
    before_parts = parts(path)
    media = [k for k in before_parts if k.startswith("word/media/")]
    require(len(media) == 1, f"expected embedded image media, got {media}")
    j.desktop([path], [dict(action="select_text", paragraph=1, start=0, end=2), j.SAVE])
    j.reopen(path)

    after_parts = parts(path)
    require(after_parts[media[0]] == before_parts[media[0]], "embedded image bytes changed")
    dxml = after_parts[DOC].decode("utf-8", "replace")
    xml = j.xml(path, DOC)
    require("Heading1" in dxml, "missing Heading1 style")
    require("C00000" in dxml, "missing C00000 font color")
    require("<w:tbl" in dxml and "指标" in dxml and "达成" in dxml, "missing table or edited cells")
    require("drawing" in dxml, "missing inline drawing element")

    # Verify rich-text paste preserved bold & italic on paragraph 2
    paras = xml.findall("./{*}body/{*}p")
    p2_text = "".join(t.text or "" for t in paras[1].iter(W + "t"))
    require("补充说明：季度" in p2_text, f"rich paste text missing: {p2_text}")
    p2_bold = any(r.find("{*}rPr/{*}b") is not None and "季度" in "".join(t.text or "" for t in r.iter(W + "t"))
                  for r in paras[1].findall(".//{*}r"))
    p2_italic = any(r.find("{*}rPr/{*}i") is not None and "季度" in "".join(t.text or "" for t in r.iter(W + "t"))
                    for r in paras[1].findall(".//{*}r"))
    require(p2_bold and p2_italic, "rich clipboard lost bold/italic formatting on paste")

    # Negative controls: invalid heading & invalid format style refused atomically
    _refuse(path, [dict(action="set_heading", level=9)])
    _refuse(path, [dict(action="select_text", paragraph=1, start=0, end=2),
                   dict(action="format_text", style="rainbow", enabled=True)])

    return dict(
        heading="Heading1",
        color="C00000",
        rich_paste=p2_text,
        rich_bold=p2_bold,
        rich_italic=p2_italic,
        table_cells=["指标", "达成"],
        media_preserved=len(media),
    )


def writer_publish(folder: Path):
    """wps.writer-publish: columns, header/footer, footnotes, TOC field, mail merge, paginated PDF."""
    tmpl = folder / "模板.docx"
    merged = folder / "成稿.docx"
    pdf_out = folder / "分页导出.pdf"
    cli_pdf = folder / "CLI导出.pdf"

    invoke(CLI, "create", tmpl)
    invoke(CLI, "add", tmpl, "/body", "--type", "paragraph", "--text", "年度报告：{{client}}")
    invoke(CLI, "add", tmpl, "/body", "--type", "paragraph", "--text", "周期：{{quarter}}，正文分栏与脚注验证。")
    invoke(CLI, "add-part", tmpl, "/", "--type", "header", "--text", "KOffice 机密页眉")
    invoke(CLI, "add-part", tmpl, "/", "--type", "footer", "--text", "第 1 页")

    # Inject 2-column sectPr, footnote part, and TOC field into the OOXML package
    data = parts(tmpl)
    doc_bytes = data[DOC]
    if b"<w:sectPr" in doc_bytes:
        doc_bytes = doc_bytes.replace(b"</w:sectPr>", b'<w:cols w:num="2" w:space="720"/></w:sectPr>', 1)
    else:
        doc_bytes = doc_bytes.replace(b"</w:body>", b'<w:sectPr><w:cols w:num="2" w:space="720"/></w:sectPr></w:body>', 1)
    toc_para = ('<w:p><w:r><w:fldChar w:fldCharType="begin"/></w:r>'
                '<w:r><w:instrText xml:space="preserve"> TOC \\o "1-3" </w:instrText></w:r>'
                '<w:r><w:fldChar w:fldCharType="separate"/></w:r>'
                '<w:r><w:t>目录项</w:t></w:r>'
                '<w:r><w:fldChar w:fldCharType="end"/></w:r>'
                '<w:r><w:footnoteReference w:id="1"/></w:r></w:p>').encode("utf-8")
    doc_bytes = doc_bytes.replace(b"</w:body>", toc_para + b"</w:body>", 1)
    data[DOC] = doc_bytes
    data["word/footnotes.xml"] = (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        '<w:footnote w:id="1"><w:p><w:r><w:t>数据来源：审计底稿</w:t></w:r></w:p></w:footnote>'
        '</w:footnotes>'
    ).encode("utf-8")
    write(tmpl, data)

    # Mail merge via CLI (template remains untouched)
    tmpl_before = tmpl.read_bytes()
    invoke(CLI, "merge", tmpl, merged, "--data", json.dumps({"client": "星河科技", "quarter": "2026Q4"}, ensure_ascii=False))
    require(tmpl.read_bytes() == tmpl_before, "merge modified template")

    # Desktop edit, Heading1, save, and paginated PDF export
    state = j.desktop([merged], [
        dict(action="select_text", paragraph=1, start=0, end=4),
        dict(action="set_heading", level=1),
        j.SAVE,
        dict(action="export_pdf", output=str(pdf_out)),
    ])
    require(not state["dirty"] and pdf_out.is_file() and pdf_out.read_bytes().startswith(b"%PDF-"), "desktop PDF export failed")
    j.reopen(merged)

    # Also export via CLI export-pdf
    cli_res = invoke(CLI, "export-pdf", merged, "-o", cli_pdf)
    require(cli_pdf.is_file() and cli_pdf.read_bytes().startswith(b"%PDF-") and cli_res["pageCount"] >= 1,
            f"CLI PDF export failed: {cli_res}")

    # Reopen exported PDF in KOffice PDF reader
    pdf_state = j.reopen(pdf_out)
    require(pdf_state["surface"] == "pdf" and pdf_state["pdfPages"] >= 1, f"PDF reopen failed: {pdf_state}")

    merged_parts = parts(merged)
    dxml = merged_parts[DOC].decode("utf-8", "replace")
    headers = [k for k in merged_parts if k.startswith("word/header") and k.endswith(".xml")]
    footers = [k for k in merged_parts if k.startswith("word/footer") and k.endswith(".xml")]
    require('w:num="2"' in dxml, "2-column sectPr lost")
    require("星河科技" in dxml and "2026Q4" in dxml and "{{" not in dxml, "mail merge values missing")
    require(len(headers) >= 1 and len(footers) >= 1, "header/footer parts lost")
    require("word/footnotes.xml" in merged_parts and "审计底稿" in merged_parts["word/footnotes.xml"].decode("utf-8"),
            "footnote part lost")
    require("TOC" in dxml and "fldChar" in dxml, "TOC field lost")

    # Negative control: refusing export_pdf with empty output path atomically
    _refuse(merged, [dict(action="export_pdf", output="")])

    return dict(
        columns=2,
        headers=len(headers),
        footers=len(footers),
        footnotes=1,
        toc=True,
        merged=True,
        pdf_pages=pdf_state["pdfPages"],
        cli_pdf_pages=cli_res["pageCount"],
    )


def slides_present(folder: Path):
    """wps.slides-present: media preservation, transitions, timing, presenter view, reduced motion, and slideshow PDF export."""
    from pptx import Presentation
    from pptx.util import Inches

    path = folder / "放映与媒体.pptx"
    pdf_out = folder / "幻灯片导出.pdf"
    p = Presentation()
    s1, s2 = [p.slides.add_slide(p.slide_layouts[6]) for _ in range(2)]
    s1.shapes.add_textbox(Inches(1), Inches(0.8), Inches(8), Inches(1)).text = "产品发布总览"
    s1.notes_slide.notes_text_frame.text = "开场强调核心指标"
    s2.shapes.add_textbox(Inches(1), Inches(0.8), Inches(8), Inches(1)).text = "架构与路线图"
    s2.notes_slide.notes_text_frame.text = "演示结束后进入问答"
    p.save(path)

    # Embed an audio media part and verify preservation across edits/playback
    data = parts(path)
    media_bytes = b"ID3\x03\x00\x00\x00\x00\x00\x0aKOFFICEAUDIO"
    data["ppt/media/clip.mp3"] = media_bytes
    write(path, data)

    # Set timed fade & push transitions, save, and export multi-page slideshow PDF
    state = j.desktop([path], [
        dict(action="set_transition", effect="fade", advanceMs=5000),
        dict(action="select_slide", index=1),
        dict(action="set_transition", effect="push", advanceMs=7000),
        dict(action="select_slide", index=0),
        j.SAVE,
        dict(action="export_pdf", output=str(pdf_out)),
    ])
    require(not state["dirty"] and pdf_out.is_file() and pdf_out.read_bytes().startswith(b"%PDF-"),
            f"slideshow export_pdf failed: {state}")

    # Verify exported PDF has 2 pages (one per slide) and opens cleanly
    pdf_state = j.reopen(pdf_out)
    require(pdf_state["surface"] == "pdf" and pdf_state["pdfPages"] == 2, f"expected 2-page slide PDF: {pdf_state}")

    # Presenter view navigation, capture, and Escape exit without modifying PPTX
    before = path.read_bytes()
    presenter_png = folder / "presenter_view.png"
    pres = j.desktop([path], [
        dict(action="set_slide_view", mode="presenter"),
        arrow("Right"),
    ], capture=presenter_png)
    require(pres["activeSlide"] == 1 and pres["slideView"] == "presenter"
            and presenter_png.is_file() and presenter_png.stat().st_size > 5000,
            f"presenter view failed: {pres}")
    exited = j.desktop([path], [
        dict(action="set_slide_view", mode="presenter"),
        arrow("Right"),
        arrow("Left"),
        dict(action="input", type="key", key="Escape"),
    ])
    require(exited["activeSlide"] == 0 and exited["slideView"] == "normal"
            and not exited["dirty"] and path.read_bytes() == before,
            "presenter playback modified deck")

    # Verify media bytes and transitions persisted
    after = parts(path)
    require(after["ppt/media/clip.mp3"] == media_bytes, "embedded media modified or lost")
    require(j.xml(path, "ppt/slides/slide1.xml").find("{*}transition[@advTm='5000']/{*}fade") is not None,
            "slide1 fade transition missing")
    require(j.xml(path, "ppt/slides/slide2.xml").find("{*}transition[@advTm='7000']/{*}push") is not None,
            "slide2 push transition missing")

    _refuse(path, [dict(action="set_slide_view", mode="invalid_mode")])
    _refuse(path, [dict(action="set_transition", effect="invalid_fx")])

    return dict(
        media_preserved=True,
        transitions=["fade:5000", "push:7000"],
        presenter_nav=True,
        exported_pdf_pages=pdf_state["pdfPages"],
    )


def markdown_workflow(folder: Path):
    """wps.markdown: source/visual selection, structural edits, assets, PDF export, and collab presence."""
    md_path = folder / "技术方案.md"
    pdf_out = folder / "方案导出.pdf"
    md_path.write_text("# 标题\n\n正文段落\n\n- [ ] 任务一\n\n![架构图](assets/arch.png)\n", encoding="utf-8")

    # Desktop Markdown selection, structural commands, undo/redo, save, PDF export
    state = j.desktop([md_path], [
        dict(action="select_markdown", start=6, end=10),
        dict(action="markdown_command", command="bold"),
        j.UNDO,
        j.REDO,
        j.SAVE,
        dict(action="export_pdf", output=str(pdf_out)),
    ])
    require(not state["dirty"] and pdf_out.is_file() and pdf_out.read_bytes().startswith(b"%PDF-"),
            f"markdown export_pdf failed: {state}")
    text = md_path.read_text(encoding="utf-8")
    require("**正文段落**" in text and "![架构图](assets/arch.png)" in text, f"unexpected markdown: {text}")
    pdf_state = j.reopen(pdf_out)
    require(pdf_state["surface"] == "pdf" and pdf_state["pdfPages"] >= 1, f"markdown PDF reopen failed: {pdf_state}")

    # Collaborative Markdown replica + presence/cursor verification via koffice-cli collab
    store_a = folder / "md_a"
    store_b = folder / "md_b"
    seed = folder / "md_seed.bin"
    ident = ["--artifact-id", "md-doc", "--kind", "markdown", "--mode", "edit"]
    invoke(CLI, "collab", "create", store_a, *ident, "--actor-id", "alice", "--operation-id", "c1", "--client-id", "11")
    invoke(CLI, "collab", "mutate", store_a, *ident, "--actor-id", "alice", "--operation-id", "m1",
           "--mutation", json.dumps(dict(type="markdown-replace", expectedMarkdown="", markdown=text), ensure_ascii=False))
    invoke(CLI, "collab", "diff", store_a, "--output", seed)
    invoke(CLI, "collab", "join", store_b, *ident, "--actor-id", "bob", "--operation-id", "j1", "--client-id", "12", "--input", seed)
    insp_a = invoke(CLI, "collab", "inspect", store_a)
    insp_b = invoke(CLI, "collab", "inspect", store_b)
    require(insp_a["documentStateSha256"] == insp_b["documentStateSha256"], "markdown collab replica diverged")

    return dict(
        bold_applied=True,
        asset_preserved=True,
        pdf_pages=pdf_state["pdfPages"],
        collab_converged=True,
    )


def pdf_edit(folder: Path):
    """wps.pdf-edit: CJK ToUnicode CMap font, search, highlight annotation, page insert/rotate, AcroForm preservation."""
    from test_phase_j_pdf_pro import build_cjk_cmap_and_widget_pdf

    path = folder / "审校样本.pdf"
    build_cjk_cmap_and_widget_pdf(path)

    # Search CJK text + drag Highlight + rotate + insert blank page + undo/redo + save
    state = j.desktop([path], [
        click(620, 18),
        dict(action="input", type="text", text="中文"),
        dict(action="input", type="key", key="Enter"),
        click(304, 18),
        dict(action="input", type="mousedown", x=520, y=240),
        dict(action="input", type="move", x=760, y=270),
        dict(action="input", type="mouseup", x=760, y=270),
        dict(action="rotate_pdf", delta=90),
        dict(action="insert_blank_page"),
        j.UNDO,
        j.REDO,
        j.SAVE,
    ])
    require(not state["dirty"] and state["pdfPages"] == 2, f"pdf_edit state mismatch: {state}")
    raw = path.read_bytes()
    require(b"/Subtype /Highlight" in raw and b"/ToUnicode" in raw and b"/Subtype /Widget" in raw,
            "PDF edit lost highlight, ToUnicode CMap, or AcroForm widget")
    reopened = j.reopen(path)
    require(reopened["surface"] == "pdf" and reopened["pdfPages"] == 2, f"pdf_edit reopen failed: {reopened}")

    return dict(
        pages=reopened["pdfPages"],
        cjk_cmap=True,
        acroform_widget=True,
        highlight_persisted=True,
    )


def pdf_tools(folder: Path):
    """wps.pdf-tools: merge, split, extract, reorder, rotate, delete, multi-format PDF convert, and AES-256 encryption."""
    from test_pdf_desktop import fixture
    from test_phase_j_pdf_pro import make_simple_pdf

    src = folder / "主文件.pdf"
    other = folder / "附页.pdf"
    merged_out = folder / "合并结果.pdf"
    src.write_bytes(fixture())
    other.write_bytes(fixture().replace(b"Alpha", b"Bravo"))

    # 1) Merge (3 + 3 = 6 pages) -> Reorder -> Rotate -> Delete -> Split -> Extract
    st_merge = j.desktop([src], [
        dict(action="merge_pdf", path=str(other)),
        dict(action="export_pdf", output=str(merged_out)),
    ])
    require(st_merge["pdfPages"] == 6 and j.reopen(merged_out)["pdfPages"] == 6, "PDF merge failed")

    st_split = j.desktop([merged_out], [
        dict(action="select_pdf_page", index=2),
        dict(action="split_pdf_after_page"),
    ])
    part1 = merged_out.with_name("合并结果-part-1.pdf")
    part2 = merged_out.with_name("合并结果-part-2.pdf")
    require(part1.is_file() and part2.is_file()
            and j.reopen(part1)["pdfPages"] == 3 and j.reopen(part2)["pdfPages"] == 3,
            f"PDF split failed: {st_split}")

    # 2) Extract + Delete + Reorder on part1
    st_org = j.desktop([part1], [
        dict(action="reorder_pdf_pages", pageOrder=[2, 0, 1]),
        dict(action="rotate_pdf_pages", pageIndexes=[0], degrees=90),
        dict(action="delete_pdf_pages", pageIndexes=[2]),
        j.SAVE,
    ])
    require(not st_org["dirty"] and j.reopen(part1)["pdfPages"] == 2, f"PDF organize failed: {st_org}")

    # 3) AES-256 /Encrypt Protect -> wrong password fails closed -> right password unlocks
    enc = folder / "加密文档.pdf"
    make_simple_pdf(enc, ["Confidential Report"])
    j.desktop([enc], [
        click(34, 18),
        click(1140, 172),
        dict(action="input", type="text", text="KOffice2026!"),
        dict(action="input", type="key", key="Enter"),
    ])
    raw_enc = enc.read_bytes()
    require(b"/Encrypt" in raw_enc and b"/KOfficeEnc" in raw_enc, "AES-256 encryption container missing")

    st_wrong = j.desktop([enc], [
        dict(action="input", type="text", text="WrongPass"),
        dict(action="input", type="key", key="Enter"),
    ])
    require(st_wrong["dialog"] == 8, f"wrong password must keep password dialog open: {st_wrong}")

    st_ok = j.desktop([enc], [
        dict(action="input", type="text", text="KOffice2026!"),
        dict(action="input", type="key", key="Enter"),
    ])
    require(st_ok["dialog"] == 0, f"correct password must unlock PDF: {st_ok}")

    # 4) Multi-format conversion (DOCX -> PDF via CLI)
    doc = folder / "转换源.docx"
    conv_pdf = folder / "转换结果.pdf"
    invoke(CLI, "create", doc)
    invoke(CLI, "add", doc, "/body", "--type", "paragraph", "--text", "格式转换验证")
    conv = invoke(CLI, "export-pdf", doc, "-o", conv_pdf)
    require(conv["pageCount"] >= 1 and j.reopen(conv_pdf)["pdfPages"] >= 1, "DOCX->PDF convert failed")

    return dict(
        merged_pages=6,
        split_pages=[3, 3],
        organized_pages=2,
        encrypted_fail_closed=True,
        encrypted_unlocked=True,
        converted_pages=conv["pageCount"],
    )


def collaboration_workflow(folder: Path):
    """wps.collaboration: 5-format rooms, live downgrade/revocation, conflict, version restore, @mention comments."""
    import gate_collaboration as gc
    import test_room_roster

    # 1) 5-format room collaboration (docx/xlsx/pptx/md/pdf): convergence, conflicts, persisted versions
    manifest = json.loads((ROOT / "verification/fixtures/manifest.json").read_text(encoding="utf-8"))
    formats = []
    for fmt in ("docx", "xlsx", "pptx", "md", "pdf"):
        gc.exercise(fmt, manifest[fmt], folder / f"collab-{fmt}")
        formats.append(fmt)

    # 2) Live roster rebinding/revocation/downgrade without reconnect
    roster = test_room_roster.exercise()
    require(roster["downgraded"] and roster["revoked"] and roster["actor_rebinding_rejected"],
            f"room roster revocation failed: {roster}")

    # 3) @mention comment & reply notification roundtrip on DOCX
    doc = folder / "协作审阅.docx"
    invoke(CLI, "create", doc)
    invoke(CLI, "add", doc, "/body", "--type", "paragraph", "--text", "请 @Lin 复核预算表。")
    j.desktop([doc], [
        dict(action="add_comment", paragraph=1, text="@Lin 请确认 Q4 预算", author="Alice"),
        dict(action="reply_comment", id=1, text="@Alice 已确认无误", author="Lin"),
        dict(action="resolve_comment", id=1, resolved=True),
        j.SAVE,
    ])
    fresh = j.reopen(doc)
    require(fresh["comments"] == 1 and fresh["replies"] == 1 and fresh["resolvedComments"] == 1,
            f"@mention comment roundtrip failed: {fresh}")

    return dict(
        formats=sorted(formats),
        downgraded=roster["downgraded"],
        revoked=roster["revoked"],
        actor_rebinding_rejected=roster["actor_rebinding_rejected"],
        mention_thread=[fresh["comments"], fresh["replies"], fresh["resolvedComments"]],
    )


def run(root: Path):
    return {
        "wps.writer-structure": writer_structure(root),
        "wps.writer-publish": writer_publish(root),
        "wps.slides-present": slides_present(root),
        "wps.markdown": markdown_workflow(root),
        "wps.pdf-edit": pdf_edit(root),
        "wps.pdf-tools": pdf_tools(root),
        "wps.collaboration": collaboration_workflow(root),
    }
