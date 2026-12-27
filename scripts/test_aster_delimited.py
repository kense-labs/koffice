"""Compare native CSV/TSV typing, calculation, rollback and reopened cells via CLI and MCP."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET
from zipfile import ZipFile

from aster_mcp import server
from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file


AMOUNTS = 'Amount\r\n$500\r\n"1,250.25"\r\n(123.45)\r\n=SUM(A2:A4)\r\n'
TIMES = 'Times\n2024-02-29T12:00:00Z\n2024-03-01 06:00:00.500\n=(A3-A2)*24\n'
MIXED = ("0012.50E+2\t　$12　\t($1,230)\t(0)\t+003.50\t1,2,3\t+2e-3\t -55.00 \tTRUE\tFalse\n"
         "€20\t$ 3\t(4\t1,2.3.4\t5%\t1e999\tNaN\t2023-02-29T00:00:00Z\t2024-01-01T24:00:00Z\t  note  \n")
INVALID = [("1\n" + "9" * 129, "use.office.spreadsheet_number_invalid"),
           ("$1e128", "use.office.spreadsheet_number_invalid"),
           ("$3\n=SUM(", "use.office.spreadsheet_formula_invalid")]


def batch(content, fmt="csv"):
    spec = dict(format=fmt, content=content, startCell="A1", header=False)
    return [{"operation": "import-spreadsheet-delimited", "sheet": "/Sheet1", "import": spec},
            {"operation": "recalculate-spreadsheet-formulas"}]


def inspect(path):
    with ZipFile(path) as package:
        sheet = ET.fromstring(package.read("xl/worksheets/sheet1.xml"))
    return {node.get("r"): (node.get("t", "n"), node.findtext("{*}v"), node.findtext("{*}is/{*}t"),
                            node.findtext("{*}f"), node.get("s")) for node in sheet.iterfind(".//{*}c")}


def exercise(cli, reference):
    programs = (reference.resolve(strict=True), cli.resolve(strict=True))
    if sha256_file(programs[0]) == sha256_file(programs[1]):
        raise ValueError("Two distinct executables are required")
    counts = Counter()

    def check(actual, expected):
        if actual != expected:
            raise AssertionError((actual, expected))
        counts["checks"] += 1

    def call(binary, *args, **kwargs):
        counts["commands"] += 1
        return invoke(binary, *args, **kwargs)

    with TemporaryDirectory(prefix="KOffice 金额 ") as folder:
        root = Path(folder)
        seed = root / "blank.xlsx"
        call(programs[0], "create", seed)
        shifted = root / "1904.xlsx"
        with ZipFile(seed) as source, ZipFile(shifted, "w") as out:
            for name in source.namelist():
                data = source.read(name)
                if name == "xl/workbook.xml":
                    data = data.replace(b"<bookViews>", b'<workbookPr date1904="1"/><bookViews>')
                    check(b'date1904="1"' in data, True)
                out.writestr(name, data)

        for index, (base, fmt, content, area) in enumerate([
            (seed, "csv", AMOUNTS, "A1:A5"), (seed, "csv", TIMES, "A1:A4"),
            (shifted, "csv", TIMES, "A1:A4"), (seed, "tsv", MIXED, "A1:J2"),
        ]):
            data = root / f"财务 {index}.{fmt}"
            data.write_bytes(content.encode("utf-8"))
            outputs = []
            for writer, program in enumerate(programs):
                path = root / f"import-{index}-{writer}.xlsx"
                added = call(program, "import", base, "/Sheet1", data, "--format", fmt, "--output", path)
                calc = call(program, "recalculate", path) if fmt == "csv" else {}
                nodes = [call(reader, "get", path, "/Sheet1/" + area, "--depth", "1")["node"]
                         for reader in programs]
                check(nodes[0], nodes[1])
                outputs.append((added["result"], calc.get("result"), inspect(path), nodes[0]))
            check(outputs[0], outputs[1])
            cells = outputs[0][2]
            if index == 0:
                check([cells[f"A{i}"][1] for i in range(2, 6)], ["500", "1250.25", "-123.45", "1626.8"])
            elif fmt == "csv":
                check(cells["A2"][1], "45351.5" if base == seed else "43889.5")
                check(cells["A4"][1], "18.000138888834044")
            else:
                check([cells[c+"1"][1] for c in "ABCDEFGH"],
                      ["0012.50E+2", "12", "-1230", "-0", "3.5", "123", "0.002", "-55"])
                check([cells[c+"2"][2] for c in "ABCDEFGHIJ"], MIXED.splitlines()[1].split("\t"))

        for writer, binary in enumerate(programs):
            original = seed.read_bytes()
            for invalid, code in INVALID:
                raw = root / "failure.csv"
                raw.write_text(invalid, encoding="utf-8")
                check(call(binary, "import", seed, "/Sheet1", raw, reject=True), code)
                check(seed.read_bytes(), original)
            explicit = root / f"text-{writer}.xlsx"
            call(binary, "set", seed, "/Sheet1/A1", "--text", "$500", "--output", explicit)
            check(inspect(explicit)["A1"][2], "$500")

            with server(binary, root, accept_rpc_errors=True) as peer:
                def tool(name, **args):
                    counts["mcp"] += 1
                    return peer(name, session="report", **args)

                tool("open", file=str(seed))
                for content, target, value in [(AMOUNTS, "A5", "1626.8"), (TIMES, "A4", "18.000138888834044")]:
                    result = tool("apply_batch", mutations=batch(content))
                    calc = result["result"]["spreadsheetCalculations"][0]
                    check(calc["cells"][0]["value"]["value"], value)
                    before = tool("get", path="/Sheet1/" + target, depth=0)
                    check(before["node"]["text"], value)
                    for invalid, code in INVALID:
                        bad = [{"operation": "set-text", "path": "/Sheet1/" + target, "text": "rollback"},
                               *batch(invalid)]
                        check(tool("apply_batch", mutations=bad)["code"], code)
                        check(tool("get", path="/Sheet1/" + target, depth=0), before)
                    path = root / f"mcp-{writer}-{target}.xlsx"
                    tool("save", output=str(path))
                    check(inspect(path)[target][1], value)
                    check(call(programs[1-writer], "get", path, "/Sheet1/" + target)["node"]["text"], value)
                check(seed.read_bytes(), original)
    return dict(counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
