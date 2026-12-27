"""Exercise file samples against the frozen Aster inventory, without writing to Aster."""
import csv
import hashlib
import io
import json
import shutil
import struct
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path
from zipfile import BadZipFile, ZipFile

from gate_e2e import check_pdf_revision, run_desktop_journey
from toolchain import ROOT


SAMPLES = {
    "docx": "docx/doc_01.docx",
    "xlsx": "xlsx/sheet_01.xlsx",
    "pptx": "pptx/deck_01.pptx",
    "md": "md/note_01.md",
    "markdown": "md/note_01.md",
    "pdf": "pdf/page_01.pdf",
    "txt": "text/note.txt",
    "html": "text/article.html",
    "htm": "text/article.html",
    "csv": "text/table.csv",
    "tsv": "text/table.tsv",
    "ods": "text/list.ods",
    "xls": "text/list.xls",
}


def _require(ok: bool, message: str) -> None:
    if not ok:
        raise RuntimeError(message)


def _check_xlsx_readback(app: Path, path: Path, marker: str) -> dict:
    # The desktop state exposes the cursor but not the value. Ask a new process
    # to resolve a reference on a disposable copy, without supplying the marker.
    probe = path.with_name("formula-readback.xlsx")
    shutil.copyfile(path, probe)
    actions = [dict(action="set_cell", row=4, col=2, formula="B5"), dict(action="save")]
    state, _ = run_desktop_journey(app, [probe], actions, path.parent, "readback")
    _require(state["saveCount"] == 1 and not state["dirty"], "formula probe did not save")
    with ZipFile(probe) as book:
        sheet = ET.fromstring(book.read("xl/worksheets/sheet1.xml"))
    cell = sheet.find(".//{*}c[@r='C5']")
    _require(cell is not None and cell.findtext("{*}f") == "B5"
             and cell.findtext("{*}v") == marker, "C5 did not resolve persisted B5")
    return {"formula": "C5=B5", "value": marker}


def _slides(package: ZipFile) -> list:
    ids = ET.fromstring(package.read("ppt/presentation.xml")).findall("{*}sldIdLst/{*}sldId")
    rels = ET.fromstring(package.read("ppt/_rels/presentation.xml.rels"))
    targets = {r.attrib["Id"]: "ppt/" + r.attrib["Target"] for r in rels
               if r.attrib["Type"].endswith("/slide")}
    rid = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}id"
    return [targets[node.attrib[rid]] for node in ids]


def _check_package(source: Path, saved: Path, marker: str) -> tuple:
    with ZipFile(source) as before, ZipFile(saved) as after:
        names = after.namelist()
        _require(len(names) == len(set(names)) and after.testzip() is None,
                 "duplicate or corrupt ZIP member")
        if saved.suffix == ".docx":
            changed = {"word/document.xml"}

            def paragraphs(package):
                root = ET.fromstring(package.read("word/document.xml"))
                return ["".join(p.itertext()) for p in root.findall("{*}body/{*}p")]

            old, new = paragraphs(before), paragraphs(after)
            _require(old and new == old + [marker], "DOCX paragraph mismatch")
            expected = {"docBlocks": len(new)}
            evidence = {"appended_paragraph": new[-1], "original_paragraphs": len(old)}
        elif saved.suffix == ".xlsx":
            changed = {"xl/worksheets/sheet1.xml"}

            def cells(package):
                root = ET.fromstring(package.read("xl/worksheets/sheet1.xml"))
                return [(c.attrib["r"], "".join(c.itertext())) for c in root.findall(".//{*}c")]

            old, new = cells(before), cells(after)
            _require(old and new == old + [("B5", marker)], "XLSX cell mismatch")
            expected = {"sheetCount": 1}
            evidence = {"B5": marker, "original_cells": len(old)}
        else:
            changed = {"ppt/presentation.xml", "ppt/_rels/presentation.xml.rels", "[Content_Types].xml"}
            old, new = _slides(before), _slides(after)
            _require(old and new[:-1] == old and new[-1] not in old, "PPTX slide references differ")
            types = ET.fromstring(after.read("[Content_Types].xml"))
            _require(any(t.get("PartName") == "/" + new[-1]
                         and t.get("ContentType", "").endswith(".slide+xml") for t in types),
                     "missing new slide content type")
            slide = ET.fromstring(after.read(new[-1]))
            _require([t.text for t in slide.findall(".//{*}t")] == [marker], "slide title mismatch")
            expected = {"deckSlides": len(new)}
            evidence = {"slide": new[-1], "title": marker, "original_slides": len(old)}
        for part in set(before.namelist()) - changed:
            _require(after.read(part) == before.read(part), f"unrelated part changed: {part}")
        return expected, evidence


def _sample(app: Path, ext: str, surface: str, work: Path) -> dict:
    source = ROOT / "verification/fixtures" / SAMPLES[ext]
    original = source.read_bytes()
    mtime = source.stat().st_mtime_ns
    path = work / f"副本.{ext}"
    path.write_bytes(original)
    marker = f"重开-{ext}"
    actions = [dict(action="ime_commit", text=marker)]
    if ext in ("html", "htm"):
        marker += "<&>"
        actions = [dict(action="select_text", paragraph=2, start=2, end=3),
                   dict(action="ime_commit", text=marker)]
    elif ext == "txt":
        actions.insert(0, dict(action="select_text", paragraph=2, start=0, end=3))
    elif ext in ("csv", "tsv"):
        marker += '"甲,乙\t丙\n丁'
        actions = [dict(action="set_cell", row=1, col=1, text=marker)]
    elif ext in ("xls", "ods"):
        marker = "苏州" if ext == "xls" else marker + "<&>"
        actions = [dict(action="set_cell", row=1, col=1, text=marker),
                   dict(action="set_cell", row=2, col=2, number="42.5")]
    elif ext == "xlsx":
        actions = [dict(action="set_cell", row=4, col=1, text=marker)]
    elif ext == "pptx":
        actions = [dict(action="add_slide", text=marker)]
    elif ext == "pdf":
        actions.append(dict(action="rotate_pdf", delta=90))
    actions.append(dict(action="save"))
    edited, _ = run_desktop_journey(app, [path], actions, work, ext)
    saved = path.read_bytes()
    _require(saved != original and edited["saveCount"] == 1 and edited["undoDepth"] > 0
             and edited["contentGen"] == edited["savedGen"] > 0, "no committed edit")

    if ext in ("html", "htm"):
        root = ET.fromstring(saved)
        _require(root.findtext("body/p") == f"甲 {marker} 乙"
                 and saved == original.replace(b"&lt;", f"重开-{ext}&lt;&amp;&gt;".encode()),
                 "HTML text or surrounding markup mismatch")
        expected = {"docBlocks": 2}
        evidence = {"paragraph": root.findtext("body/p")}
    elif ext == "txt":
        _require(saved == f"第一行\n{marker}\n".encode(), "TXT selection mismatch")
        expected = {"docBlocks": 2}
        evidence = {"second_line": marker}
    elif ext in ("csv", "tsv"):
        delimiter = "," if ext == "csv" else "\t"
        rows = list(csv.reader(io.StringIO(saved.decode(), newline=""), delimiter=delimiter, strict=True))
        _require(rows == [["编号", "备注", "值"], ["001", marker, "=A1"]], "table mismatch")
        expected = {"sheetCount": 1}
        evidence = {"rows": rows}
    elif ext == "xls":
        # Identify the two BIFF8 records by coordinates and type, without
        # relying on the writer's file offsets or CFB sector layout.
        label = struct.pack("<6HB", 0x0204, 13, 1, 1, 16, 2, 1)
        number = struct.pack("<5H", 0x0203, 14, 2, 2, 16)
        old_label = label + "上海".encode("utf-16-le")
        old_number = number + struct.pack("<d", 6)
        _require(original.count(old_label) == original.count(old_number) == 1, "ambiguous BIFF8 sample")
        wanted = original.replace(old_label, label + marker.encode("utf-16-le"))
        wanted = wanted.replace(old_number, number + struct.pack("<d", 42.5))
        _require(saved == wanted, "unexpected BIFF8 record or container change")
        expected = {"sheetCount": 1}
        evidence = {"B2": marker, "C3": 42.5}
    elif ext == "ods":
        with ZipFile(source) as old, ZipFile(path) as new:
            first = new.infolist()[0]
            _require(first.filename == "mimetype" and first.compress_type == 0 and first.header_offset == 0
                     and not first.extra and new.testzip() is None, "ODS mimetype placement or CRC")
            _require(sorted(old.namelist()) == sorted(new.namelist())
                     and all(old.read(k) == new.read(k) for k in old.namelist() if k != "content.xml"),
                     "ODS package membership or unrelated part changed")
            xml = new.read("content.xml")
            root = ET.fromstring(xml)
            rows = root.findall(".//{*}table/{*}table-row")
            values = [[cell.findtext("{*}p") for cell in row.findall("{*}table-cell")] for row in rows]
            _require(values == [["名称", "城市", "数量"], ["样本", marker, "25"], ["另一个", "南京", "42.5"]]
                     and rows[2][2].get("{urn:oasis:names:tc:opendocument:xmlns:office:1.0}value") == "42.5",
                     "ODS cell content")
            _require(xml == old.read("content.xml").replace("上海".encode(), "重开-ods&lt;&amp;&gt;".encode())
                     .replace(b'office:value="6"', b'office:value="42.5"').replace(b'>6<', b'>42.5<'),
                     "unrelated ODS XML changed")
        expected = {"sheetCount": 1}
        evidence = {"rows": values}
    elif ext in ("md", "markdown"):
        text = saved.decode("utf-8")
        _require(text == original.decode("utf-8") + marker + "\n", "Markdown append mismatch")
        expected = {"mdBytes": len(saved)}
        evidence = {"last_line": text.splitlines()[-1]}
    elif ext == "pdf":
        check_pdf_revision(original, saved, marker)
        expected = {"pdfPages": 1, "pdfRotation0": 90, "pdfAnnotations": 1}
        evidence = {"active_xref_free_text": marker, "original_bytes_preserved": True}
    else:
        expected, evidence = _check_package(source, path, marker)

    reopened, _ = run_desktop_journey(app, [path], [], work, ext + "-reopen")
    for state in (edited, reopened):
        _require(state["path"] == str(path) and state["surface"] == surface
                 and state["tabCount"] == 1 and not state["dirty"], "wrong file, surface or dirty state")
        _require(all(state[k] == v for k, v in expected.items()), f"expected {expected}")
    _require(not any(reopened[k] for k in ("saveCount", "eventsProcessed", "undoDepth", "redoDepth")),
             "unexpected edit or history on fresh open")
    if ext == "xlsx":
        evidence["readback"] = _check_xlsx_readback(app, path, marker)
    readback = path.read_bytes()
    _require(readback == saved, "reopening changed the saved copy")
    _require(source.read_bytes() == original and source.stat().st_mtime_ns == mtime, "source changed")
    keys = ("surface", "tabCount", "saveCount", "dirty", "eventsProcessed", "undoDepth", "redoDepth", *expected)
    return {
        "passed": True,
        "fixture": str(source.relative_to(ROOT)),
        "opened_as": path.suffix,
        "source_preserved": True,
        "source_sha256": hashlib.sha256(original).hexdigest(),
        "saved_sha256": hashlib.sha256(saved).hexdigest(),
        "reopen_sha256": hashlib.sha256(readback).hexdigest(),
        "saved_state": {k: edited[k] for k in keys},
        "reopened_state": {k: reopened[k] for k in keys},
        "independent_parse": evidence,
    }


BLANK = {"blank-document": "docx", "blank-markdown": "md",
         "blank-spreadsheet": "xlsx", "blank-presentation": "pptx"}


DOCUMENTS = {
    "project-brief": ("新项目方案", 14, {"numPr": 5}),
    "document-comparison": ("发布审阅基线", 8, {}),
    "table-of-contents": ("项目概述", 7, {"instrText": 1}),
    "document-index": ("原生索引", 7, {"fldSimple": 4}),
    "text-effects": ("原生文字效果", 9, {"outline": 2, "shadow": 2, "emboss": 1, "imprint": 1}),
    "run-borders": ("原生字符边框", 8, {"bdr": 4}),
    "run-shading": ("原生字符底纹", 9, {"shd": 5}),
    "proofing-languages": ("原生校对语言", 9, {"lang": 5}),
}
BOOKS = {
    "quarterly-plan": (["执行看板"], "f", 4),
    "data-validation": (["Inputs", "Lists"], "dataValidation", 5),
    "conditional-format": (["Status", "Limits"], "conditionalFormatting", 2),
    "structured-references": (["Sales", "Summary"], "tableParts", 1),
}
DECKS = {"strategy-deck": ["封面", "核心判断", "下一步"], "animated-deck": ["进入与退出"]}
TEMPLATES = {**BLANK, **dict.fromkeys(DOCUMENTS, "docx"), **dict.fromkeys(BOOKS, "xlsx"),
             **dict.fromkeys(DECKS, "pptx")}


def _content(name: str, path: Path) -> dict:
    source = ROOT / "assets/templates" / (name + path.suffix)
    _require(source.read_bytes() == path.read_bytes(), "template resource mismatch")
    with ZipFile(path) as package:
        _require(package.testzip() is None and len(set(package.namelist())) == len(package.namelist()),
                 "invalid template archive")
        if name in DOCUMENTS:
            title, count, features = DOCUMENTS[name]
            root = ET.fromstring(package.read("word/document.xml"))
            paragraphs = root.findall("{*}body/{*}p")
            _require(len(paragraphs) == count and "".join(paragraphs[0].itertext()) == title, "document content")
            for feature, total in features.items():
                _require(len(root.findall(".//{*}" + feature)) == total, feature)
            if name in ("table-of-contents", "document-index"):
                command = "TOC" if name == "table-of-contents" else "INDEX"
                _require(root.findtext(".//{*}instrText").strip().split()[0] == command, "native document field")
            return {"docBlocks": count}
        if name in BOOKS:
            names, feature, count = BOOKS[name]
            book = ET.fromstring(package.read("xl/workbook.xml"))
            sheet = ET.fromstring(package.read("xl/worksheets/sheet1.xml"))
            _require([s.get("name") for s in book.findall("{*}sheets/{*}sheet")] == names
                     and len(sheet.findall(".//{*}" + feature)) == count, "spreadsheet content")
            return {"sheetCount": len(names)}
        slides = [ET.fromstring(package.read(part)) for part in _slides(package)]
        _require([s.find("{*}cSld").get("name") for s in slides] == DECKS[name]
                 and all(s.findall(".//{*}t") for s in slides), "slide content")
        if name == "animated-deck":
            _require(slides[0].find("{*}timing//{*}cTn") is not None, "missing animation")
        return {"deckSlides": len(slides)}


def _preserved(initial: bytes, package: ZipFile, part: str, surface: str, marker: str):
    with ZipFile(io.BytesIO(initial)) as original:
        _require(sorted(original.namelist()) == sorted(package.namelist()) and package.testzip() is None
                 and all(original.read(k) == package.read(k) for k in original.namelist() if k != part),
                 "unrelated template part changed")
        before = ET.fromstring(original.read(part))
    after = ET.fromstring(package.read(part))
    if surface == "spreadsheet":
        old = before.find(".//{*}c[@r='A4']")
        row = after.find(".//{*}row[@r='4']")
        cell = row.find("{*}c[@r='A4']")
        _require(cell.get("s") == old.get("s") and "".join(cell.itertext()) == marker, "edited cell or style")
        row[list(row).index(cell)] = old
    else:
        parent, tag = ("{*}body", "{*}p") if surface == "document" else (".//{*}spTree", "{*}sp")
        container = after.find(parent)
        added = container.findall(tag)[-1]
        _require("".join(added.itertext()) == marker, "appended content")
        container.remove(added)
    _require(ET.tostring(before) == ET.tostring(after), "template content outside edit changed")


def _initial(path: Path) -> dict:
    if path.suffix == ".md":
        _require(path.read_bytes() == b"", "nonempty Markdown")
        return {"mdBytes": 0}
    with ZipFile(path) as package:
        _require(package.testzip() is None, "bad template ZIP")
        if path.suffix == ".docx":
            body = ET.fromstring(package.read("word/document.xml")).find("{*}body")
            size = body.find("{*}sectPr/{*}pgSz")
            _require(len(body.findall("{*}p")) == 1 and not "".join(body.itertext()) and
                     {k.split("}")[-1]: v for k, v in size.attrib.items()} == {"w": "11906", "h": "16838"},
                     "expected one empty A4 paragraph")
            return {"docBlocks": 1}
        if path.suffix == ".xlsx":
            book = ET.fromstring(package.read("xl/workbook.xml"))
            sheet = ET.fromstring(package.read("xl/worksheets/sheet1.xml"))
            _require([s.get("name") for s in book.findall("{*}sheets/{*}sheet")] == ["工作表1"]
                     and sheet.find("{*}dimension").get("ref") == "A1:Z60" and not sheet.findall(".//{*}c"),
                     "expected one blank 60 by 26 sheet")
            return {"sheetCount": 1}
        slides = _slides(package)
        _require(len(slides) == 1, "expected a single title slide")
        page = ET.fromstring(package.read(slides[0])).find("{*}cSld")
        _require(page.get("name") == "标题幻灯片" and not page.findall(".//{*}t")
                 and page.find("{*}bg/{*}bgPr/{*}solidFill/{*}srgbClr").get("val") == "FFFFFF", "title page")
        shapes = page.findall("{*}spTree/{*}sp")
        _require(len(shapes) == 2, "placeholder count")
        for shape, (kind, prompt, xy, extent, size, bold, color) in zip(shapes, [
            ("title", "单击添加标题", (12, 25), (76, 18), "3400", "1", "172033"),
            ("subTitle", "添加副标题", (18, 49), (64, 10), "1700", "0", "727B8F"),
        ]):
            pos = shape.find(".//{*}off")
            dim = shape.find(".//{*}ext")
            paragraph = shape.find(".//{*}pPr")
            style = paragraph.find("{*}defRPr")
            _require(shape.find(".//{*}ph").get("type") == kind and shape.find(".//{*}cNvPr").get("name") == prompt
                     and (int(pos.get("x")) / 121920, int(pos.get("y")) / 68580) == xy
                     and (int(dim.get("cx")) / 121920, int(dim.get("cy")) / 68580) == extent
                     and paragraph.get("algn") == "ctr" and style.get("sz") == size and style.get("b") == bold
                     and style.find(".//{*}srgbClr").get("val") == color, kind)
        return {"deckSlides": 1}


def _template(app: Path, name: str, surface: str, work: Path) -> dict:
    path = work / ("新 文件." + TEMPLATES[name])
    cmd = [app, "--create-template", name, path]
    subprocess.run(cmd, check=True, timeout=30)
    expected = _initial(path) if name in BLANK else _content(name, path)
    initial = path.read_bytes()
    state, _ = run_desktop_journey(app, [path], [], work, "initial")
    _require(state["surface"] == surface and not state["dirty"]
             and all(state[k] == v for k, v in expected.items()), "wrong initial projection")
    marker = "确认模板可编辑"
    action = dict(action="ime_commit", text=marker)
    if surface == "spreadsheet":
        action = dict(action="set_cell", row=3 if name in BOOKS else 0, col=0, text=marker)
    edited, _ = run_desktop_journey(app, [path], [action, dict(action="save")], work, "edit")
    saved = path.read_bytes()
    _require(saved != initial and edited["saveCount"] == 1 and not edited["dirty"], "template save")
    if surface == "markdown":
        _require(saved == (marker + "\n").encode(), "Markdown edit")
    else:
        part = {"document": "word/document.xml", "spreadsheet": "xl/worksheets/sheet1.xml",
                "presentation": "ppt/slides/slide1.xml"}[surface]
        with ZipFile(path) as package:
            _require(marker in "".join(ET.fromstring(package.read(part)).itertext()), "missing template edit")
            if name not in BLANK:
                _preserved(initial, package, part, surface, marker)
    reopened, _ = run_desktop_journey(app, [path], [], work, "reopen")
    _require(reopened["surface"] == surface and not reopened["dirty"] and not reopened["undoDepth"]
             and path.read_bytes() == saved and all(reopened[k] == edited[k] for k in expected),
             "template reopen")
    for rejected in (cmd, [app, "--create-template", name, work / "invalid.bin"],
                     [app, "--create-template", "unknown", work / path.name.replace("新", "旧")]):
        _require(subprocess.run(rejected, capture_output=True, timeout=30).returncode == 1
                 and path.read_bytes() == saved and (rejected == cmd or not rejected[-1].exists()),
                 "template refusal")
    return dict(passed=True, initial=expected, initial_sha256=hashlib.sha256(initial).hexdigest(),
                saved_sha256=hashlib.sha256(saved).hexdigest(), reopened=True)


def exercise(app: Path) -> dict:
    """Return a row per frozen extension and template ID, including known gaps."""
    inventory = json.loads((ROOT / "verification/baseline/office.json").read_text("utf-8"))
    rows = {}
    for ext, surface in inventory["extensions"].items():
        row = rows[ext] = dict(kind="extension", surface=surface, passed=False)
        if ext not in SAMPLES:
            row["reason"] = "No verified desktop open, edit, save and reopen workflow for this extension"
            continue
        row["scope"] = "single fixture, headless desktop --open, fresh process reopen"
        try:
            with tempfile.TemporaryDirectory(prefix="koffice-aster-") as tmp:
                row.update(_sample(app.resolve(), ext, surface, Path(tmp)))
        except (RuntimeError, OSError, subprocess.SubprocessError, ET.ParseError,
                BadZipFile, KeyError, IndexError, ValueError) as exc:
            row["reason"] = f"{type(exc).__name__}: {exc}"
    for name, surface in inventory["templates"].items():
        row = rows[name] = dict(kind="template", surface=surface, passed=False)
        if name not in TEMPLATES:
            row["reason"] = "No verified creation by Aster template ID with matching initial content"
            continue
        try:
            with tempfile.TemporaryDirectory(prefix="koffice-template-") as tmp:
                row.update(_template(app.resolve(), name, surface, Path(tmp)))
        except (RuntimeError, OSError, subprocess.SubprocessError, ET.ParseError,
                BadZipFile, KeyError, IndexError, ValueError, AttributeError) as exc:
            row["reason"] = f"{type(exc).__name__}: {exc}"
    return rows


if __name__ == "__main__":
    result = exercise(ROOT / "target/bin/koffice")
    print(json.dumps(result, ensure_ascii=False, indent=2))
    raise SystemExit(0 if all(row["passed"] for row in result.values()) else 1)
