"""Export real Aster-authored packages with KOffice. Aster has no export-pdf command."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import re
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from test_aster_cell_styles import invoke
from test_aster_mutations import op, value
from toolchain import ROOT, aster_office_baseline, sha256_file


def pages(raw):
    """Check the emitted classic xref, content stream lengths and Unicode mappings."""
    if not raw.startswith(b"%PDF-1.4\n") or not raw.endswith(b"%%EOF\n"):
        raise AssertionError("Invalid PDF envelope")
    xref = int(raw.rsplit(b"startxref\n", 1)[1].splitlines()[0])
    lines = raw[xref:].splitlines()
    count = int(lines[1].split()[1])
    if lines[0] != b"xref" or lines[2] != b"0000000000 65535 f ":
        raise AssertionError("Missing xref")
    offsets = [int(line[:10]) for line in lines[3:count + 2]] + [xref]
    objects = {}
    for i, (a, b) in enumerate(zip(offsets, offsets[1:]), 1):
        obj = raw[a:b]
        if not obj.startswith(f"{i} 0 obj\n".encode()) or not obj.endswith(b"endobj\n"):
            raise AssertionError(("Invalid object offset", i))
        if b"\nstream\n" in obj:
            head, body = obj.split(b"\nstream\n", 1)
            size = int(re.search(rb"/Length (\d+)", head)[1])
            if body[size:] != b"endstream\nendobj\n":
                raise AssertionError(("Invalid stream length", i))
            obj = body[:size]
        objects[i] = obj

    cmap = {}
    for font, ref in re.findall(rb"/F(\d+) (\d+) 0 R", objects[2]):
        if font == b"1":
            continue
        face = objects[int(ref)]
        cm = int(re.search(rb"/ToUnicode (\d+) 0 R", face)[1])
        cmap[font] = {int(k, 16): bytes.fromhex(v.decode()).decode("utf-16-be")
                      for k, v in re.findall(rb"<(\w\w)> <(\w{4,})>", objects[cm])}
    result = []
    for obj in objects.values():
        if b"/Type /Page " not in obj:
            continue
        stream = objects[int(re.search(rb"/Contents (\d+) 0 R", obj)[1])]
        text = []
        y = None
        for line in stream.split(b"1 0 0 1 ")[1:]:
            pos, runs = line.split(b" Tm ", 1)
            top = int(pos.split()[1])
            if top < 72 or (y is not None and y <= top):
                raise AssertionError(("Invalid text position", pos))
            y = top
            value = ""
            for font, literal, encoded in re.findall(rb"/F(\d+) \d+ Tf (?:\(((?:\\.|[^\\)])*)\)|<([0-9A-F]+)>) Tj", runs):
                if font == b"1":
                    value += re.sub(rb"\\(.)", rb"\1", literal).decode("ascii")
                else:
                    value += "".join(cmap[font][c] for c in bytes.fromhex(encoded.decode()))
            actual = re.search(rb"/ActualText <FEFF([0-9A-F]+)>", runs)
            if actual and bytes.fromhex(actual[1].decode()).decode("utf-16-be") != value:
                raise AssertionError("ActualText and ToUnicode disagree")
            text.append(value)
        result.append(text)
    if len(result) != int(re.search(rb"/Count (\d+)", objects[2])[1]):
        raise AssertionError("Incorrect page count")
    return result


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def call(binary, *args, reject=False):
        totals["koffice" if binary == k else "aster"] += 1
        return invoke(binary, *args, reject=reject)

    def check(label, actual, expected):
        if actual != expected:
            raise AssertionError((label, str(actual)[:500], str(expected)[:500]))
        totals["checks"] += 1

    with TemporaryDirectory(prefix="PDF 导出 ") as directory:
        root = Path(directory)

        def create(label, ext, ops):
            blank = root / ("blank." + ext)
            if not blank.exists():
                call(aster, "create", blank)
            doc = root / (label + "." + ext)
            plan = doc.with_suffix(".json")
            plan.write_text(json.dumps(dict(schemaVersion=1, mutations=ops)), encoding="utf-8")
            call(aster, "batch", blank, "--input", plan, "--output", doc)
            return doc

        def export(doc, missing=0):
            before = doc.read_bytes()
            dest = doc.with_suffix(".pdf")
            receipt = call(k, "export-pdf", doc, "-o", dest)
            raw = dest.read_bytes()
            content = pages(raw)
            check("operation", receipt["operation"], "export-pdf")
            check("destination", Path(receipt["outputPath"]), dest)
            check("bytes", receipt["bytes"], len(raw))
            check("sha256", receipt["contentSha256"], sha256_file(dest))
            check("pages", receipt["pageCount"], len(content))
            check("missing", receipt["missingGlyphCount"], missing)
            check("unchanged", doc.read_bytes(), before)
            totals["pages"] += len(content)
            return content

        title = "季度 (Q4) \\ Café 😀"
        word = create("word", "docx", [
            op("add-paragraph", parent="/body", text=title),
            op("add-table", parent="/body", rows=1, columns=2),
            op("set-text", path="/body/tbl[1]/tr[1]/tc[1]", text="合计"),
            op("set-text", path="/body/tbl[1]/tr[1]/tc[2]", text="500"),
            op("add-paragraph", parent="/body", text="After table")])
        check("Aster command boundary", call(aster, "export-pdf", word, "--output", root / "aster.pdf",
                                             reject=True), "use.cli.invalid_usage")
        check("Aster paragraph", call(aster, "get", word, "/body/p[1]")["node"]["text"], title)
        check("Word reading order", export(word, 1), [[title, "合计 | 500", "After table"]])
        before = word.read_bytes()
        check("same source", call(k, "export-pdf", word, "-o", word, reject=True), "use.office.same_file")
        check("same source intact", word.read_bytes(), before)

        split = root / "split.docx"
        with ZipFile(word) as src, ZipFile(split, "w") as dest:
            for name in src.namelist():
                data = src.read(name)
                if name == "word/document.xml":
                    check("single page break site", data.count(b"After table"), 1)
                    data = data.replace(b"After table", b'Before</w:t><w:br w:type="page"/><w:t>After')
                dest.writestr(name, data)
        check("manual break", export(split, 1), [[title, "合计 | 500", "Before"], ["After"]])
        tokens = [f"Token{i}" for i in range(600)]
        long = create("long", "docx", [op("add-paragraph", parent="/body", text=" ".join(tokens))])
        wrapped = export(long)
        check("wrapped page count", len(wrapped) > 1, True)
        check("tokens", [t for page in wrapped for s in page for t in s.split()], tokens)

        book = create("sheet", "xlsx", [
            value("A1", "text", "产量"), value("C1", "number", "25"), value("A2", "formula", "C1*2"),
            op("add-worksheet", name="数据"),
            op("set-cell-value", path="/数据/XFD1048576", value=dict(type="text", value="End"))])
        check("worksheet identity", export(book), [["Sheet1", "A1: 产量 | C1: 25", "A2: =C1*2"],
                                                    ["数据", "XFD1048576: End"]])
        calc = create("calc", "xlsx", [value("A1", "formula", "SEQUENCE(2,2)"),
                                         op("recalculate-spreadsheet-formulas")])
        check("Aster cell", call(aster, "get", calc, "/Sheet1/B2")["node"]["text"], "4")
        check("cached values", export(calc), [["Sheet1", "A1: 1 | B1: 2", "A2: 3 | B2: 4"]])

        deck = create("slide", "pptx", [
            op("add-slide", parent="/", title="计划"), op("add-shape", parent="/slide[1]", text="First"),
            op("add-table", parent="/slide[1]", rows=1, columns=2),
            op("set-text", path="/slide[1]/table[1]/tr[1]/tc[1]", text="From"),
            op("set-text", path="/slide[1]/table[1]/tr[1]/tc[2]", text="To"),
            op("add-slide", parent="/", title="Next")])
        check("Aster slide", call(aster, "get", deck, "/slide[2]/shape[1]")["node"]["text"], "Next")
        check("slide separation", export(deck), [["Slide 1", "计划", "First", "From | To"], ["Slide 2", "Next"]])
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
