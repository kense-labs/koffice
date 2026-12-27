"""Compare native filtering, header-safe sorting, saved XML and independent reopens."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from test_aster_cell_styles import invoke
from test_aster_sheet_copy import read
from toolchain import ROOT, aster_office_baseline, sha256_file


SHEET = "/Sheet1"
PART = "xl/worksheets/sheet1.xml"
TABLE = "xl/tables/table1.xml"
RULE = json.dumps(dict(column=1, criteria=dict(type="greater-than", value="3")))
TABLE_OPTIONS = ["--type", "table", "--name", "Orders", "--range", "A1:B4",
                 "--table-column", "Name", "--table-column", "Amount"]
STATE = b'<sortState ref="A1:B4"><sortCondition ref="B2:B4"/></sortState>'


def cells(xml):
    result = {}
    for row in ET.fromstring(xml).findall("./{*}sheetData/{*}row"):
        for cell in row.findall("./{*}c"):
            result[cell.get("r")] = "".join(cell.itertext())
    return result


def exercise(cli, reference):
    binaries = [p.resolve(strict=True) for p in (reference, cli)]
    hashes = [sha256_file(b) for b in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    counts = Counter()

    def check(expected, actual, label):
        if expected != actual:
            raise ValueError((label, str(expected)[:350], str(actual)[:350]))
        counts["checks"] += 1

    def call(binary, *args, reject=False):
        counts["commands"] += 1
        return invoke(binary, *args, reject=reject)

    with TemporaryDirectory(prefix="KOffice 筛选排序 ") as folder:
        root = Path(folder)
        base = root / "原 表.xlsx"
        call(reference, "create", base)
        for i, (label, score) in enumerate([("Name", "Amount"), ("Beta", "5"), ("Gamma", "3"), ("Alpha", "7")], 1):
            call(reference, "set", base, f"{SHEET}/A{i}", "--text", label)
            call(reference, "set", base, f"{SHEET}/B{i}", "--text" if i == 1 else "--number", score)

        def refuse(source, command, path, options, code):
            before = source.read_bytes()
            output = root / "拒绝.xlsx"
            for b in binaries:
                error = call(b, command, source, path, *options, "--output", output, reject=True)
                check(code, error, (b.name, command, path, options))
                check(False, output.exists(), "rejected output")
            check(before, source.read_bytes(), "source after rejected operation")

        def sort_pair(source, target, key, header, node, order=None):
            original = source.read_bytes()
            parts = read(source)
            answers = []
            for i, writer in enumerate(binaries):
                dst = root / f"sorted-{counts['sorts']}-{i}.xlsx"
                reader = binaries[1 - i]
                data = call(writer, "sort", source, target, "--key", key, "--header", str(header).lower(),
                            "--output", dst)
                reopened = call(reader, "get", dst, data["path"], "--depth", "1")["node"]
                check(data["node"], reopened, (writer, "sort readback"))
                updated = read(dst)
                check(parts.keys(), updated.keys(), "part names")
                for name in parts:
                    if name != PART:
                        check(parts[name], updated[name], (writer, name))
                if order:
                    values = cells(updated[PART])
                    check(order, [values[f"B{index}"] for index in range(1, 5)], (target, key))
                state = ET.fromstring(updated[PART]).findall("./{*}sortState")
                check(1, len(state), "single state")
                check(data["node"]["format"]["ref"], state[0].get("ref"), "persisted sort range")
                obj = call(reader, "get", dst, node, "--depth", "4")["node"]
                answers.append(({k: data[k] for k in ("operation", "range", "path", "sort", "node")}, obj,
                                cells(updated[PART]), ET.tostring(state[0]), dst))
            check(answers[0][:-1], answers[1][:-1], (source.name, target, key))
            check(original, source.read_bytes(), "sort source unchanged")
            counts["sorts"] += 1
            return answers[1][-1]

        refuse(base, "set", SHEET + "/table[1]", ["--clear-filters"], "use.cli.invalid_usage")
        for table in (True, False):
            node = SHEET + ("/table[1]" if table else "/autofilter")
            args = TABLE_OPTIONS if table else ["--type", "auto-filter", "--range", "A1:B4"]
            source = root / ("table.xlsx" if table else "filter.xlsx")
            refuse(base, "add", SHEET, [*args, "--clear-filters"], "use.cli.invalid_usage")
            refuse(base, "add", SHEET, [*args, "--sort-state", "A"], "use.cli.invalid_usage")
            call(reference, "add", base, SHEET, *args, "--output", source)
            partial = "use.office.spreadsheet_sort_" + ("table_partial" if table else "filter_partial")
            refuse(source, "sort", SHEET + "/A1:B4", ["--key", "B"], partial)
            refuse(source, "set", node, ["--filter", RULE, "--clear-filters"], "use.cli.invalid_usage")
            refuse(source, "set", node, ["--sort-state", "A"], "use.cli.invalid_usage")
            filtered = root / ("filtered-" + source.name)
            call(cli, "set", source, node, "--filter", RULE, "--output", filtered)
            initial = call(reference, "get", filtered, node, "--depth", "4")["node"]
            asc = ["Amount", "3", "5", "7"]
            desc = ["Amount", "7", "5", "3"]
            first = sort_pair(filtered, SHEET, "B", True, node, asc)
            second = sort_pair(first, SHEET + "/A2:B4", "B:desc", False, node, desc)
            check(initial, call(reference, "get", second, node, "--depth", "4")["node"], "criteria retained")
            sort_pair(filtered, SHEET + "/C1:D4", "C", False, node, ["Amount", "5", "3", "7"])
            refuse(filtered, "sort", SHEET + "/A2:A4", ["--key", "A"], partial)
            refuse(filtered, "sort", SHEET + "/A2:A4", ["--key", "B"], "use.office.spreadsheet_sort_column_outside_range")
            cleared = root / ("cleared-" + source.name)
            call(cli, "set", second, node, "--clear-filters", "--output", cleared)
            check([], ET.fromstring(read(cleared)[TABLE if table else PART]).findall(".//{*}filterColumn"), "cleared")
            check(read(second)[PART].count(b"<sortState "), read(cleared)[PART].count(b"<sortState "), "sort retained")
            sort_pair(cleared, SHEET + "/A1:B4", "B", True, node, asc)

            imported = root / ("imported-" + source.name)
            parts = read(filtered)
            part = TABLE if table else PART
            if b"</autoFilter>" not in parts[part]:
                raise ValueError("expected embedded filter")
            parts[part] = parts[part].replace(b"</autoFilter>", STATE + b"</autoFilter>")
            with ZipFile(imported, "w") as archive:
                for name, content in parts.items():
                    archive.writestr(name, content)
            reason = "use.office.spreadsheet_table_semantic_invalid" if table else "use.cli.invalid_usage"
            refuse(imported, "set", node, ["--clear-filters"], reason)
            refuse(imported, "set", node, ["--filter", "bad"], reason)
            refuse(imported, "sort", SHEET + "/A2:B4", ["--key", "B"],
                   "use.office.spreadsheet_sort_" + ("table_unsupported" if table else "filter_unsupported"))
            sort_pair(imported, SHEET + "/C1:D4", "C", False, node)

        totals = root / "totals.xlsx"
        call(reference, "add", base, SHEET, *TABLE_OPTIONS, "--totals-row", "true", "--output", totals)
        refuse(totals, "sort", SHEET, ["--header", "true", "--key", "B"],
               "use.office.spreadsheet_sort_table_totals_unsupported")
    return dict(hashes=hashes, **counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
