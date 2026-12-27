"""Compare XLSX structural edits and reopen the resulting packages with both CLIs."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from test_aster_annotations import small_png
from test_aster_cell_styles import invoke
from test_aster_sheet_copy import read
from toolchain import ROOT, aster_office_baseline, sha256_file

SHEET = "xl/worksheets/sheet1.xml"
GRID = b"""<x:worksheet xmlns:x="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
<x:dimension ref="A1:D5"/><x:cols><x:col min="2" max="4" width="12" customWidth="1"/></x:cols>
<x:sheetData>
<x:row r="1"><x:c r="A1"><x:f>SUM($B$2:B4)+B2</x:f><x:v>2</x:v></x:c></x:row>
<x:row r="2" ht="17" customHeight="1"><x:c r="B2" s="0"/><x:c r="D2"><x:v>1</x:v></x:c></x:row>
<x:row r="3"/><x:row r="5"><x:c r="C5"><x:v>3</x:v></x:c></x:row></x:sheetData>
<x:mergeCells count="1"><x:mergeCell ref="B4:C4"/></x:mergeCells>
<x:conditionalFormatting sqref="A2:A5"><x:cfRule priority="1" type="expression">
<x:formula>B3&gt;2</x:formula></x:cfRule></x:conditionalFormatting>
<x:dataValidations count="1"><x:dataValidation type="custom" sqref="B2:B5 D4">
<x:formula1>C4</x:formula1></x:dataValidation></x:dataValidations></x:worksheet>"""


def exercise(cli, reference):
    binaries = [p.resolve(strict=True) for p in (cli, reference)]
    hashes = [sha256_file(p) for p in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()
    cli = binaries[0]

    def check(actual, expected):
        if actual != expected:
            raise ValueError((actual, expected))
        totals["checks"] += 1

    def call(program, *args, reject=False):
        result = invoke(program, *args, reject=reject)
        totals["commands"] += 1
        return result

    def pair(file, operation, start, count, reject=False):
        before = file.read_bytes()
        results = []
        for i, program in enumerate(binaries):
            output = root / f"{operation} {i}.xlsx"
            output.unlink(missing_ok=True)
            data = call(program, operation, file, "/Sheet1", start, "--count", str(count), "--output", output,
                        reject=reject)
            check(file.read_bytes() == before, True)
            if reject:
                check(output.exists(), False)
                results.append((data, {}))
                continue
            for reader in binaries:
                check(call(reader, "validate", output)["valid"], True)
            results.append((data["path"], read(output)))
        check(results[0][0], results[1][0])
        totals["pairs"] += 1
        return [parts for _, parts in results]

    with TemporaryDirectory(prefix="KOffice 行列 ") as folder:
        root = Path(folder)
        original = root / "源表.xlsx"
        call(cli, "create", original)
        grid = root / "带前缀.xlsx"
        with ZipFile(grid, "w") as package:
            for key, value in read(original).items():
                package.writestr(key, GRID if key == SHEET else value)
        for op, start in (("insert-rows", "2"), ("delete-rows", "2"),
                          ("insert-columns", "B"), ("delete-columns", "B")):
            sheets = [ET.fromstring(parts[SHEET]) for parts in pair(grid, op, start, 2)]
            for tag in ("dimension", "c", "f", "mergeCell", "conditionalFormatting", "dataValidation"):
                left, right = [[(node.attrib, node.text and node.text.strip() or "") for node in
                                sheet.iterfind(".//{*}" + tag)] for sheet in sheets]
                check(left, right)
            if op == "insert-rows":
                check(sheets[0].findtext(".//{*}formula"), "B5>2")
                check(sheets[0].findtext(".//{*}formula1"), "C6")

        png = root / "小 图.png"
        png.write_bytes(small_png())
        call(cli, "add", original, "/Sheet1", "--type", "table", "--name", "Sales", "--range", "B2:C4",
             "--table-column", "Label", "--table-column", "Price")
        call(cli, "add", original, "/Sheet1/A2", "--type", "hyperlink", "--url", "https://example.org", "--text", "home")
        call(cli, "add", original, "/Sheet1/B2", "--type", "comment", "--author", "Li", "--text", "Review")
        call(cli, "add", original, "/Sheet1/F6", "--type", "picture", "--input", png, "--alt", "Bird")
        call(cli, "add", original, "/Sheet1", "--type", "named-range", "--name", "Revenue",
             "--refers-to", "A1:B2", "--scope", "Sheet1")
        call(cli, "set", original, "/Sheet1/B4", "--formula", "Sheet1!B2+1")
        for op, start, count in (("insert-rows", "2", 2), ("delete-rows", "3", 1),
                                 ("insert-columns", "C", 1), ("delete-columns", "A", 1),
                                 ("delete-columns", "B", 1)):
            packages = pair(original, op, start, count)
            for key, tag, attr in ((SHEET, "hyperlink", "ref"), (SHEET, "f", None),
                                   ("xl/comments.xml", "comment", "ref"),
                                   ("xl/tables/table1.xml", "table", "ref"),
                                   ("xl/tables/table1.xml", "tableColumn", "name"),
                                   ("xl/drawings/vmlDrawing.vml", "Row", None),
                                   ("xl/drawings/vmlDrawing.vml", "Column", None),
                                   ("xl/drawings/drawing1.xml", "row", None),
                                   ("xl/drawings/drawing1.xml", "col", None),
                                   ("xl/workbook.xml", "definedName", None)):
                left, right = [[node.get(attr) if attr else node.text for node in ET.fromstring(parts[key]).iter()
                                if node.tag.split("}")[-1] == tag] for parts in packages]
                check(left, right)
            check(packages[0]["xl/media/image1.png"], png.read_bytes())
            if op == "insert-columns":
                check(ET.fromstring(packages[0][SHEET]).findtext(".//{*}c[@r='C2']/{*}is/{*}t"), "Column3")
            if op == "delete-columns" and start == "A":
                links = ET.fromstring(packages[0]["xl/worksheets/_rels/sheet1.xml.rels"])
                check(any(node.get("Type").endswith("/hyperlink") for node in links), False)
        pair(original, "delete-rows", "2", 1, True)
        pair(original, "delete-columns", "B", 2, True)
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
