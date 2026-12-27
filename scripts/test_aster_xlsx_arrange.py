"""Compare worksheet and row ordering, cell clearing and attachment ownership."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import posixpath
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from test_aster_annotations import small_png
from test_aster_cell_styles import invoke
from test_aster_sheet_copy import read
from toolchain import ROOT, aster_office_baseline, sha256_file


def grid(parts):
    cells = {}
    for key, data in parts.items():
        if key.startswith("xl/worksheets/") and key.endswith(".xml"):
            cells[key] = [(c.get("r"), "".join(c.itertext())) for c in ET.fromstring(data).iterfind(".//{*}c")]
    return cells


def exercise(cli, reference):
    binaries = [p.resolve(strict=True) for p in (reference, cli)]
    hashes = [sha256_file(p) for p in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def check(actual, expected):
        if actual != expected:
            raise ValueError((actual, expected))
        totals["checks"] += 1

    def run(binary, *args, reject=False):
        totals["commands"] += 1
        return invoke(binary, *args, reject=reject)

    def verify(parts):
        for element in ET.fromstring(parts["[Content_Types].xml"]).findall("{*}Override"):
            check(element.get("PartName").lstrip("/") in parts, True)
        for key, data in parts.items():
            if not key.endswith(".rels"):
                continue
            for rel in ET.fromstring(data).findall("{*}Relationship"):
                if rel.get("TargetMode") == "External":
                    continue
                base = posixpath.dirname(posixpath.dirname(key))
                path = posixpath.normpath(posixpath.join(base, rel.get("Target"))).lstrip("/")
                check(path in parts, True)

    with TemporaryDirectory(prefix="KOffice 工作表顺序 ") as directory:
        folder = Path(directory)
        sheet = "/Sheet1"
        first = sheet + "/row[1]"
        second = sheet + "/row[2]"
        third = sheet + "/row[3]"
        rows = folder / "Rows.xlsx"
        multi = folder / "两页.xlsx"
        formula = folder / "公式.xlsx"
        attached = folder / "图表.xlsx"
        source = binaries[0]
        run(source, "create", rows)
        for cell, text in [("A1", "A"), ("B1", "X"), ("A2", "B"), ("D2", "Y"), ("A3", "C")]:
            run(source, "set", rows, f"{sheet}/{cell}", "--text", text)
        run(source, "copy", rows, sheet, "--name", "Other", "--output", multi)
        run(source, "set", multi, "/Other/C1", "--formula", "Sheet1!A2+1", "--output", formula)
        png = folder / "共享 图.png"
        png.write_bytes(small_png())
        run(source, "add", multi, "/Sheet1", "--type", "table", "--name", "Sales", "--range", "B2:C5",
            "--table-column", "Label", "--table-column", "Price", "--output", attached)
        run(source, "add", attached, "/Sheet1/A2", "--type", "hyperlink", "--url", "https://example.org", "--text", "home")
        run(source, "add", attached, "/Sheet1/B2", "--type", "comment", "--author", "Li", "--text", "Review")
        run(source, "add", attached, "/Sheet1/F6", "--type", "picture", "--input", png, "--alt", "Bird")
        run(source, "add", attached, "/Sheet1", "--type", "named-range", "--name", "Revenue",
            "--refers-to", "A1:B2", "--scope", "Sheet1")
        run(source, "add", attached, "/Other", "--type", "named-range", "--name", "Keep",
            "--refers-to", "A1:B2", "--scope", "Other")
        shared = folder / "共享.xlsx"
        parts = read(attached)
        with ZipFile(shared, "w") as archive:
            for key, data in parts.items():
                archive.writestr(key, data)
            archive.writestr("xl/worksheets/_rels/sheet2.xml.rels",
                             '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
                             '<Relationship Id="rId2" Target="../media/image1.png" '
                             'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"/>'
                             '</Relationships>')

        def compare(file, op, *args, reject=None):
            before = file.read_bytes()
            results = []
            for index, writer in enumerate(binaries):
                dest = folder / f"输出 {totals['cases']} {index}.xlsx"
                data = run(writer, op, file, *args, "--output", dest, reject=reject is not None)
                check(file.read_bytes() == before, True)
                if reject:
                    check(data, "use.office." + reject)
                    check(dest.exists(), False)
                    continue
                parts = read(dest)
                verify(parts)
                for binary in binaries:
                    check(run(binary, "validate", dest)["valid"], True)
                wb = ET.fromstring(parts["xl/workbook.xml"])
                tabs = [node.get("name") for node in wb.findall(".//{*}sheet")]
                names = [(node.get("name"), node.get("localSheetId")) for node in wb.findall(".//{*}definedName")]
                if file in (attached, shared) and op == "remove":
                    check(any(k.startswith("xl/comments") for k in parts), False)
                    check(any(k.endswith(".vml") for k in parts), False)
                    check("xl/media/image1.png" in parts, file == shared or args[0] != sheet)
                    if args[0] == sheet:
                        check(any(k.startswith(("xl/drawings/", "xl/tables/")) for k in parts), False)
                        check(names, [("Keep", "0")])
                    else:
                        check(ET.fromstring(parts["xl/worksheets/sheet1.xml"]).find(".//{*}hyperlink") is None, True)
                if file == formula:
                    check(("C1", "#REF!A2+1") in grid(parts)["xl/worksheets/sheet2.xml"], True)
                receipt = [data.get(field) for field in ("path", "resultPath", "result", "changed")]
                nodes = [data["node"]] if "node" in data else data.get("nodes", [])
                receipt.append([(node["path"], node["type"], node["text"]) for node in nodes])
                results.append((receipt, tabs, names, grid(parts)))
            if not reject:
                check(results[1], results[0])
            totals["cases"] += 1

        for args in [("move", first), ("move", third, "--before", first), ("move", first, "--after", second),
                     ("copy", first), ("copy", second, "--index", "0"), ("copy", third, "--to", sheet, "--before", second),
                     ("swap", third, first), ("swap", second, second), ("remove", sheet + "/A1"),
                     ("remove", sheet + "/B2:A1"), ("remove", sheet + "/D1:E5")]:
            compare(rows, *args)
        compare(multi, "swap", sheet, "/Other")
        compare(multi, "swap", sheet, "/sheet1")
        compare(multi, "remove", "/Other")
        compare(formula, "remove", sheet)
        compare(attached, "remove", sheet + "/A2:B2")
        compare(attached, "remove", sheet)
        compare(shared, "remove", sheet)
        for file, code, args in [
            (rows, "spreadsheet_last_sheet", ("remove", sheet)),
            (rows, "spreadsheet_range_too_large", ("remove", sheet + "/A1:XFD1048576")),
            (rows, "node_not_found", ("remove", sheet + "/B2")),
            (rows, "spreadsheet_cell_reference_invalid", ("remove", first)),
            (rows, "mutation_path_unsupported", ("swap", sheet + "/A1", sheet + "/B2")),
            (rows, "mutation_type_unsupported", ("swap", first, sheet)),
            (rows, "position_invalid", ("copy", second, "--index", "9")),
            (multi, "mutation_parent_unsupported", ("swap", first, "/Other/row[2]")),
            (multi, "mutation_parent_unsupported", ("move", first, "--to", "/Other")),
            (multi, "position_parent_mismatch", ("copy", second, "--before", "/Other/row[1]")),
            (formula, "spreadsheet_row_arrange_unsupported", ("swap", first, second)),
            (attached, "spreadsheet_row_arrange_unsupported", ("move", second)),
        ]:
            compare(file, *args, reject=code)
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
