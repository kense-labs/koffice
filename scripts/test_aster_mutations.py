"""Compare versioned batches with Aster and cross-read the written packages."""
import argparse
from base64 import b64encode
from collections import Counter
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from test_aster_annotations import small_png
from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file


def op(operation, **fields):
    return dict(operation=operation, **fields)


def value(address, kind, data):
    field = "expression" if kind == "formula" else "value"
    return op("set-cell-value", path="/Sheet1/" + address, value={"type": kind, field: data})


def examples():
    first, second = "/body/p[1]", "/body/p[2]"
    para = op("add-paragraph", parent="/body", text="Hello {{name}} and {{name}}")
    yield "word", "docx", [
        para,
        op("replace-placeholder", key="name", replace="世界", expectedMatches=1),
        op("replace-text", path="/body", replacement=dict(find="Hello", replace="你好", mode="literal")),
        op("copy", path=first),
        op("set-text", path=second, text="End"),
        op("move", path=second, position=dict(kind="index", index=0)),
        op("swap", path=first, **{"with": second}),
        op("remove", path=second),
        op("set-text-format", path=first, format=dict(alignment="center")),
        op("set-text-format", path=first + "/r[1]", format=dict(bold=True, underline="double")),
    ], [(first, "你好 世界 and 世界", {"alignment": "center"}),
        (first + "/r[1]", "你好 世界 and 世界", {"bold": "true", "underline": "double"})]

    table = "/body/tbl[1]"
    yield "word-grid", "docx", [
        op("add-table", parent="/body", rows=1, columns=2),
        op("add-table-row", parent=table),
        op("add-table-cell", parent=table + "/tr[2]", text="尾"),
        op("set-text", path=table + "/tr[1]/tc[1]", text="标题"),
        op("add-part", parent="/", type="footer"),
    ], [(table + "/tr[1]/tc[1]", "标题", {}), (table + "/tr[2]/tc[3]", "尾", {})]

    link = dict(target=dict(kind="external", uri="https://example.org/office"), display="Example", tooltip="visit")
    yield "review", "docx", [
        para,
        op("add-comment", parent=first, comment=dict(author="林", text="Check")),
        op("set-comment", path="/comments/comment[1]", update=dict(text="Reviewed")),
        op("set-hyperlink", path=first, hyperlink=link),
    ], [("/comments/comment[1]", "Reviewed", {}), (first + "/hyperlink[1]", "Example", {})]

    raw = ('<d:document xmlns:d="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
           '<d:body><d:p><d:r><d:t>XML</d:t></d:r></d:p></d:body></d:document>')
    yield "xml", "docx", [op("replace-xml-part", part="/word/document.xml", xml=raw)], [(first, "XML", {})]

    sheet = "/Sheet1"
    rgb = dict(red=11, green=85, blue=241)
    yield "cells", "xlsx", [
        value("A1", "text", "金额"), value("B1", "number", "5.1"), value("C1", "boolean", True),
        value("D1", "formula", "B1*2"), op("recalculate-spreadsheet-formulas"),
        op("set-cell-format", path=sheet + "/B1", format=dict(numberFormat="0.00", wrapText=True,
           border=dict(left=dict(kind="line", style="thin", color=rgb)), fill=dict(kind="solid", color=rgb))),
        op("set-text-format", path=sheet + "/A1", format=dict(bold=True, fontFamily="Arial",
           fontSizeCentipoints=1125, textColor=rgb, alignment="center")),
        op("merge-cells", path=sheet + "/A3:B4"), op("unmerge-cells", path=sheet + "/A3:B4"),
    ], [(sheet + "/A1", "金额", {"bold": "true", "font": "Arial", "size": "11.25pt", "color": "0B55F1"}),
        (sheet + "/B1", "5.1", {"wrapText": "true", "fill": "0B55F1"}),
        (sheet + "/D1", "10.2", {"formulaCached": "true"})]

    yield "grid", "xlsx", [
        op("add-worksheet", name="数据"),
        op("copy-worksheet", path="/数据", name="副本", position=1),
        op("move-worksheet", path="/数据", position=2),
        op("rename-worksheet", path="/副本", name="结果"),
        op("set-text", path="/结果/B2", text="Z"),
        op("insert-rows", sheet="/结果", start=1, count=2),
        op("delete-rows", sheet="/结果", start=1, count=1),
        op("insert-columns", sheet="/结果", start="B", count=3),
        op("delete-columns", sheet="/结果", start="A", count=2),
    ], [("/结果/C3", "Z", {})]

    yield "import", "xlsx", [
        op("import-spreadsheet-delimited", sheet=sheet,
           **{"import": dict(format="csv", content="Name,Score\nZhang,3\nLi,9\n", startCell="B2", header=True)}),
        op("sort-spreadsheet-range", path=sheet + "/B2:C4",
           sort=dict(header=True, keys=[dict(column="C", direction="descending")])),
        op("set-spreadsheet-frozen-pane", sheet=sheet,
           pane=dict(frozenRows=2, frozenColumns=1, topLeftCell="B3")),
    ], [(sheet + "/B3", "Li", {}), (sheet + "/C4", "3", {}),
        (sheet + "/freeze", None, {"frozenRows": "2", "frozenColumns": "1", "activePane": "bottomRight"})]

    table = dict(name="Orders", range="A1:B5", columns=[dict(name="Name"), dict(name="Price")])
    yield "table", "xlsx", [
        op("add-spreadsheet-table", sheet=sheet, table=table),
        op("set-spreadsheet-table", path=sheet + "/table[1]", table=dict(table, name="Sales")),
    ], [(sheet + "/table[1]", None, {"name": "Sales"})]

    yield "filters", "xlsx", [
        op("add-spreadsheet-auto-filter", sheet=sheet, filter=dict(range="B2:C9")),
        op("set-spreadsheet-auto-filter", path=sheet + "/autofilter", filter=dict(range="B2:D9")),
        op("add-named-range", namedRange=dict(name="Prices", ref="Sheet1!$B$2:$B$9")),
        op("set-named-range", path="/namedrange[Prices]", namedRange=dict(name="PricesQ", ref="Sheet1!$D$2:$D$9")),
    ], [(sheet + "/autofilter", None, {"ref": "B2:D9"}), ("/namedrange[PricesQ]", None, {"name": "PricesQ"})]

    rule = dict(type="list", formula1='"red,blue"', ranges=["A2:A5"])
    yield "rules", "xlsx", [
        op("add-data-validation", sheet=sheet, validation=rule),
        op("set-data-validation", path=sheet + "/dataValidation[1]", validation=dict(rule, formula1='"red,green"')),
        op("add-conditional-format", sheet=sheet,
           conditionalFormat=dict(ranges=["C2:C8"], rule=dict(type="duplicateValues", format=dict(bold=True)))),
        op("set-conditional-format", path=sheet + "/cf[1]",
           conditionalFormat=dict(ranges=["C2:C9"], rule=dict(type="formula", formula="C2>10", format=dict(fill=rgb)))),
    ], [(sheet + "/dataValidation[1]", None, {"formula1": '"red,green"'}), (sheet + "/cf[1]", None, {"ref": "C2:C9", "formula": "C2>10", "fill": "0B55F1"})]

    slide = "/slide[1]"
    grid = slide + "/table[1]"
    add = op("add-slide", parent="/", title="Quarter")
    yield "slides", "pptx", [
        add, op("add-shape", parent=slide, text="Change"),
        op("add-table", parent=slide, rows=2, columns=2),
        op("set-text", path=grid + "/tr[1]/tc[1]", text="Name"),
        op("add-table-column", parent=grid, index=1, text="Value"),
        op("set-table-column-width", path=grid + "/col[2]", widthEmu=2000000),
    ], [(slide + "/shape[1]", "Quarter", {}), (slide + "/shape[2]", "Change", {}),
        (grid + "/tr[1]/tc[1]", "Name", {}), (grid + "/col[2]", None, {"widthEmu": "2000000"})]

    shape = slide + "/shape[1]"
    yield "slide-order", "pptx", [
        add, op("add-shape", parent=slide, text="Other"),
        op("add-table", parent=slide, rows=1, columns=1),
        op("set-text", path=grid + "/tr[1]/tc[1]", text="合计"),
        op("swap", path=shape, **{"with": grid}),
        op("add-slide", parent="/", title="Next"),
        op("copy", path="/slide[2]"),
        op("move", path="/slide[3]", position=dict(kind="index", index=0)),
        op("remove", path="/slide[3]"),
        op("swap", path=slide, **{"with": "/slide[2]"}),
    ], [(shape, "Other", {}), (slide + "/shape[2]", "Quarter", {}),
        (grid + "/tr[1]/tc[1]", "合计", {}), ("/slide[2]/shape[1]", "Next", {})]

    word = "/body/tbl[1]/tr[1]/tc[1]/p[1]"
    for label, ext, setup, path in (
        ("styled-word-cell", "docx", [op("add-table", parent="/body", rows=1, columns=1)], word),
        ("styled-slide-cell", "pptx", [add, op("add-table", parent=slide, rows=1, columns=1)],
         grid + "/tr[1]/tc[1]/paragraph[1]"),
        ("styled-slide-title", "pptx", [add], slide + "/shape[1]/paragraph[1]"),
    ):
        run = path + ("/r[1]" if ext == "docx" else "/run[1]")
        yield label, ext, [
            *setup,
            op("set-text", path=path, text="Draft"),
            op("set-text-format", path=path, format=dict(alignment="center")),
            op("set-text", path=run, text="正文 B"),
            op("set-text-format", path=run, format=dict(bold=True, underline="single", fontFamily="Arial",
                                                         fontSizeCentipoints=1150, textColor=rgb)),
        ], [(path, "正文 B", {"alignment": "center" if ext == "docx" else "ctr"}),
            (run, "正文 B", {"bold": "true" if ext == "docx" else "1", "underline": "single",
                             "color": "0B55F1", "size": "11.5pt", "font": "Arial"})]

    for ext, parent, init in (("docx", first, [para]), ("xlsx", sheet + "/A1", []), ("pptx", slide, [add])):
        image = dict(format="png", data=b64encode(small_png()).decode("ascii"), name="Logo", altText="Test", widthPx=20)
        if ext == "pptx":
            image["presentationPosition"] = dict(xEmu=172990, yEmu=594274)
        yield "image-" + ext, ext, [*init, op("add-image", parent=parent, image=image)], []

    # Keep the live document small while retiring more than 64 MiB of old XML.
    for count, pad in ((151, 512 * 1024), (4096, 32)):
        xml = raw.replace("</d:body>", "<!--" + "x" * pad + "--></d:body>")
        path = first + "/r[1]"
        edits = [op("replace-xml-part", part="/word/document.xml", xml=xml)]
        edits.extend(op("set-text", path=path, text=str(i)) for i in range(1, count))
        yield f"repeated-{count}", "docx", edits, [(path, str(count - 1), {})]


def mcp_batch(binary, source, dest, operations, check):
    # MCP takes base64 without a declared media type or slide offset.
    actions = []
    for item in operations:
        if item["operation"] == "add-image":
            image = dict(item["image"])
            image["dataBase64"] = image.pop("data")
            image.pop("format")
            image.pop("presentationPosition", None)
            item = dict(item, image=image)
        actions.append(item)
    requests = []
    for index, (tool, params) in enumerate((
        ("open", dict(file=source.name)),
        ("apply_batch", dict(mutations=actions)),
        ("save", dict(output=dest.name)),
    ), 1):
        requests.append(json.dumps(dict(jsonrpc="2.0", id=index, method="tools/call",
                                       params=dict(name="office_" + tool, arguments=dict(session="batch", **params)))))
    proc = subprocess.run([binary, "mcp"], input=("\n".join(requests) + "\n").encode("utf-8"), capture_output=True,
                          check=True, cwd=source.parent, timeout=60)
    responses = [json.loads(line) for line in proc.stdout.splitlines()]
    check([r["id"] for r in responses], [1, 2, 3])
    for reply in responses:
        if "error" in reply or reply["result"]["isError"]:
            raise ValueError((source.name, str(reply)[:400]))
        payload = reply["result"]["structuredContent"]
        check(payload, json.loads(reply["result"]["content"][0]["text"]))
    batch = responses[1]["result"]["structuredContent"]
    check([batch["atomic"], batch["persisted"], batch["document"]["dirty"]], [True, False, True])
    return batch["result"]


def exercise(cli, reference):
    cli, reference = (p.resolve(strict=True) for p in (cli, reference))
    before = [sha256_file(p) for p in (cli, reference)]
    if before[0] == before[1]:
        raise ValueError("The two Office executables must be independent")
    totals = Counter()
    tested = set()
    label = "schema"

    def check(actual, expected):
        if actual != expected:
            raise ValueError((label, str(actual)[:600], str(expected)[:600]))
        totals["checks"] += 1

    def call(binary, *args, reject=False):
        totals["commands"] += 1
        return invoke(binary, *args, reject=reject)

    spec = call(cli, "schema", "batch")["commands"][0]["inputSchema"]
    check(spec["required"], ["schemaVersion", "mutations"])
    check(spec["properties"]["schemaVersion"]["const"], 1)
    variants = spec["definitions"]["OfficeMutation"]["oneOf"]
    declared = {v["properties"]["operation"]["const"] for v in variants}
    check((len(declared), len(variants)), (48, 48))
    with TemporaryDirectory(prefix="KOffice 批量 编辑 ") as folder:
        root = Path(folder)
        plan = root / "操作 序列.json"
        for label, ext, operations, reads in examples():
            source = root / f"{label} base.{ext}"
            call(cli, "create", source)
            digest = sha256_file(source)
            plan.write_bytes(json.dumps(dict(schemaVersion=1, mutations=operations), ensure_ascii=False).encode("utf-8"))
            results = []
            for writer, binary in (("aster", reference), ("koffice", cli), ("mcp", cli)):
                dest = root / f"{label} {writer}.{ext}"
                if writer == "mcp":
                    result = mcp_batch(cli, source, dest, operations, check)
                    totals["mcpCalls"] += 3
                else:
                    batch = call(binary, "batch", source, "--input", plan, "--output", dest)
                    check([batch["atomic"], batch["inPlace"]], [True, False])
                    if writer == "koffice":
                        check(batch["revision"]["archiveBytes"], dest.stat().st_size)
                        check(batch["revision"]["sha256"], sha256_file(dest))
                        check(batch["inputMutations"], len(operations))
                    result = batch["result"]
                results.append(result)
                check(sha256_file(source), digest)
                check([result["applied"], len(result["paths"])], [len(operations)] * 2)
                with ZipFile(dest) as archive:
                    check(archive.testzip(), None)
                    for name in archive.namelist():
                        if name.endswith((".rels", ".xml", ".vml")):
                            ET.fromstring(archive.read(name))
                    if label.startswith("image-"):
                        part = result["createdImages"][0]["part"].lstrip("/")
                        check(archive.read(part), small_png())
                        if ext == "pptx" and writer != "mcp":
                            xml = ET.fromstring(archive.read("ppt/slides/slide1.xml"))
                            off = xml.find(".//{*}pic/{*}spPr/{*}xfrm/{*}off")
                            check(off.attrib, {"x": "172990", "y": "594274"})
                    if label == "cells":
                        xml = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
                        check(xml.find(".//{*}c[@r='D1']/{*}v").text, "10.2")
                        check(xml.find(".//{*}mergeCell"), None)
                for reader in (reference, cli):
                    for path, text, properties in reads:
                        node = call(reader, "get", dest, path, "--depth", "0")["node"]
                        if text is not None:
                            check(node["text"], text)
                        check({key: node["format"][key] for key in properties}, properties)
                        totals["readbacks"] += 1
            check(results[1], results[0])
            check(results[2], results[0])
            tested.update(item["operation"] for item in operations)
            totals["batches"] += 1
            totals["mutationsPerWriter"] += len(operations)
        check(tested, declared)
        totals["operationKinds"] = len(tested)
        label = "rollback"
        source = root / "事务.docx"
        dest = root / "先前.docx"
        absent = root / "未创建.docx"
        call(cli, "create", source)
        digest = sha256_file(source)
        dest.write_bytes(b"preserve previous contents")
        previous = sha256_file(dest)
        first = op("add-paragraph", parent="/body", text="unstaged")
        for bad, expected in [
            (op("remove", path="/body/p[99]"), "node_not_found"),
            (dict(first, extra=42), "batch_input_invalid"),
            (dict(first, text=7), "batch_input_invalid"),
            (op("replace-xml-part", part="/word/document.xml", xml="<other/>"), "raw_root_mismatch"),
            (op("replace-xml-part", part="/_rels/.rels", xml="<Relationships/>"), "raw_part_protected"),
            (op("replace-placeholder", key="missing", replace="X"), "template_placeholder_missing"),
        ]:
            plan.write_bytes(json.dumps(dict(schemaVersion=1, mutations=[first, bad])).encode("utf-8"))
            for binary in (reference, cli):
                for options in ((), ("--output", dest), ("--output", absent)):
                    error = call(binary, "batch", source, "--input", plan, *options, reject=True)
                    check(error, "use.office." + expected)
                    check([sha256_file(source), sha256_file(dest), absent.exists()], [digest, previous, False])
                    totals["rollbacks"] += 1
        for payload, code in [
            (dict(schemaVersion=2, mutations=[first]), "batch_schema_unsupported"),
            (dict(schemaVersion=1, mutations=[]), "batch_input_invalid"),
            (dict(schemaVersion=1, mutations=[first] * 4097), "batch_mutation_limit"),
            (dict(schemaVersion=1, mutations=[first], resultSha256="0" * 64), "batch_input_invalid"),
        ]:
            plan.write_bytes(json.dumps(payload).encode("utf-8"))
            check(call(cli, "batch", source, "--input", plan, reject=True), "use.office." + code)
            check(sha256_file(source), digest)
    check([sha256_file(p) for p in (cli, reference)], before)
    return dict(totals, kofficeSha256=before[0], asterSha256=before[1])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice.exe" if os.name == "nt" else "koffice"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
