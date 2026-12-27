"""Recalculate and cross-open real XLSX fixtures in both native executables."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file

# One expression per native registry entry, then coercion and dependency cases.
FUNCTIONS = (
    "SUM(A1:A3)", 'SUMIF(A1:A3,">1",B1:B3)', 'COUNTIF(B1:B3,">12")',
    'AVERAGEIF(A1:A3,">1",B1:B3)', "SUBTOTAL(9,A1:A3)", "AVERAGE(A1:A3)",
    "MIN(A1:A3)", "MAX(A1:A3)", "COUNT(A1:A3)", "COUNTA(A1:A3)", "ABS(-3)",
    "SQRT(16)", "POWER(2,3)", "MOD(7,3)", "ROUND(3.14159,2)", 'IF(A1>0,"yes","no")',
    "IFERROR(1/0,42)", "AND(A1>0,A2>1)", "OR(A1>2,A3>2)", "NOT(FALSE)",
    'CONCAT("a","b")', 'CONCATENATE("T","e","s","t")', 'LEFT("A😀B",2)',
    'RIGHT("A😀B",2)', 'LEN("A😀B")', 'MID("A😀B",2,1)', "ROW()", "COLUMN()",
    "PI()", "NA()", "SEQUENCE(2,2,1,2)", "TRANSPOSE(A1:A3)",
)
EXTRA = (
    'SUM(TRUE,2,"3")', 'MAX(TRUE,"2")', "AVERAGE(1,TRUE,3)", 'COUNT("",TRUE,3)',
    "IF(TRUE,ROW(),1)", "IF(FALSE,1,COLUMN())", "SUM(ROW(),COLUMN())",
    'SUM("123")', '1=TRUE', '"a"="A"', "SEQUENCE(1)", "IF(FALSE,ZZZ(),0.3)",
    "1e-12", "1/0", "0.1+0.2", "B11", "ROUND(-2.5,0)", "A1:B1*2+1", 'CONCAT(A1:A3,"🐾")',
    "SUM(A1:A1048576)", "COUNT(B:B)", "AVERAGE(A1:B1000)", "TRANSPOSE(M1:M3)",
    "SUM(A1:A3*B1:B3)", "IF(TRUE,A1:A2,3)", "IF(FALSE,A1:A2,3)", "ABS(-A1:A2)",
    "SUM(ABS(-A1:A2))", "ROW(B1:C2)", "COLUMN(B1:C2)", "IFERROR(1/Q1:Q2,1)",
)
RECALCULATE = {"operation": "recalculate-spreadsheet-formulas"}


def cell(address, value):
    payload = (dict(type="number", value=str(value)) if isinstance(value, int)
               else dict(type="formula", expression=value))
    return dict(operation="set-cell-value", path=f"/Sheet1/{address}", value=payload)


def contents(file):
    """Compare decoded OOXML formula records and caches independently of CLI reports."""
    with ZipFile(file) as package:
        workbook = ET.fromstring(package.read("xl/workbook.xml"))
        sheet = ET.fromstring(package.read("xl/worksheets/sheet1.xml"))
        if "xl/calcChain.xml" in package.namelist():
            raise AssertionError("stale calculation chain")
    mode = workbook.find("{*}calcPr")
    records = {}
    for item in sheet.findall(".//{*}row/{*}c"):
        key = item.attrib["r"]
        if key in records:
            raise AssertionError(f"duplicate cell {key}")
        expr = item.find("{*}f")
        records[key] = (item.get("t", "n"), item.findtext("{*}v"),
                        None if expr is None else (expr.text, expr.attrib))
    return records, {k: mode.get(k) for k in ("calcMode", "forceFullCalc", "fullCalcOnLoad", "calcCompleted")}


def table_calculations():
    table = dict(name="Orders", range="A1:B4", columns=[dict(name="Qty"), dict(name="Price")])
    setup = [
        dict(operation="add-worksheet", name="Q1 Sales"),
        dict(operation="add-spreadsheet-table", sheet="/Sheet1", table=table),
        dict(operation="add-named-range", namedRange=dict(name="Prices", ref="Sheet1!$B$2:$B$4")),
        dict(operation="add-named-range", namedRange=dict(name="Prices", scope="Q1 Sales", ref="'Q1 Sales'!$A$1")),
        dict(cell("A1", 123), path="/Q1 Sales/A1"),
        dict(cell("B3", "SUM(Orders[Price])"), path="/Q1 Sales/B3"),
    ]
    for row in (2, 3, 4):
        setup.extend([cell(f"A{row}", row - 1), cell(f"B{row}", 10 * (row - 1))])
    expressions = {
        "D2": "SUM(Orders[Price])", "E2": "SUM(Orders[[#Data],[Price]])",
        "F2": "SUM(Orders[[Qty]:[Price]])", "G2": "Orders[[#Headers],[Price]]",
        "H2": "Orders[@Price]", "I2": "Orders[Price]", "J2": "SUM(Orders[Qty]*Orders[Price])",
        "K2": 'COUNTIF(Orders[Price],">10")', "L2": 'SUMIF(Orders[Qty],">1",Orders[Price])',
        "M2": 'AVERAGEIF(Orders[Qty],">1",Orders[Price])', "N2": "SUM(Prices)",
        "O2": "SUM('Q1 Sales'!Prices)", "P2": "SUM(Sheet1!Prices)", "Q2": "SUM(orders[pRiCe])",
        "R2": "SUM(Sheet1!Orders[Price])", "S2": '"Orders[Price]"',
    }
    return setup + [cell(key, expr) for key, expr in expressions.items()] + [RECALCULATE]


def verify_table_calculations(root, call, batch, check, k, aster):
    steps = table_calculations()
    expected = None
    for tag, writer, reader in (("aster", aster, k), ("k", k, aster)):
        out = root / f"{tag}-orders.xlsx"
        report = batch(writer, steps, "--output", out)["result"]["spreadsheetCalculations"][0]
        rows, flags = contents(out)
        check(report["formulaCount"], 17)
        check(report["spillCellCount"], 2)
        check(rows["I2"], ("n", "10", ("Orders[Price]", {"t": "array", "ref": "I2:I4"})))
        check([rows[c][1] for c in ("D2", "F2", "G2", "H2", "I4", "J2", "K2", "L2", "M2", "N2", "O2")],
              ["60", "66", "Price", "10", "30", "140", "2", "50", "25", "60", "123"])
        if expected is None:
            expected = (report, rows, flags)
        else:
            check((report, rows, flags), expected)
        check(call(reader, "recalculate", out)["result"], report)
        check(call(reader, "get", out, "/Q1 Sales/B3")["node"]["text"], "60")
        call(reader, "set", out, "/Sheet1/B3", "--number", "50")
        stale = dict(flags, forceFullCalc="1", fullCalcOnLoad="1")
        check(contents(out)[1], stale)
        call(writer, "recalculate", out)
        refreshed, clean = contents(out)
        check(clean, flags)
        check([refreshed[c][1] for c in ("D2", "I3", "J2", "L2", "M2", "N2", "O2")],
              ["90", "50", "200", "80", "40", "90", "123"])
        check(call(reader, "get", out, "/Q1 Sales/B3")["node"]["text"], "90")
        changes = root / f"{tag}-rename.json"
        table = dict(name="Sales", range="A1:B4", columns=[dict(name="Qty"), dict(name="Cost")])
        edit = dict(operation="set-spreadsheet-table", path="/Sheet1/table[1]", table=table)
        changes.write_text(json.dumps(dict(schemaVersion=1, mutations=[edit])), encoding="utf-8")
        call(reader, "batch", out, "--input", changes)
        renamed, needs_recalc = contents(out)
        check(needs_recalc, stale)
        check(renamed["D2"][2], ("SUM(Sales[Cost])", {}))
        check(renamed["S2"][2], ('"Orders[Price]"', {}))
        call(writer, "recalculate", out)
        check(contents(out)[0]["D2"], ("n", "90", ("SUM(Sales[Cost])", {})))
        broken = root / f"{tag}-bad-ref.xlsx"
        call(reader, "set", out, "/Sheet1/D2", "--formula", "SUM(Sales[Missing])", "--output", broken)
        before = broken.read_bytes()
        check(call(writer, "recalculate", broken, reject=True),
              "use.office.spreadsheet_formula_structured_reference_unsupported")
        check(broken.read_bytes(), before)


def verify_quoted_worksheets(root, call, batch, check, k, aster):
    # The delimiter, closing quote, parenthesis and exclamation point are all
    # part of one legal worksheet name. They cannot split function arguments.
    title = "Q1, O'Brien (!"
    qualifier = "'Q1, O''Brien (!'!"
    steps = [
        dict(operation="add-worksheet", name=title),
        dict(operation="add-worksheet", name="预算"), dict(cell("A1", 8), path="/预算/A1"),
        dict(cell("A1", 17), path=f"/{title}/A1"), dict(cell("A2", 25), path=f"/{title}/A2"),
        dict(operation="add-named-range", namedRange=dict(name="Costs", ref=qualifier + "$A$1:$A$2")),
        cell("B1", "SUM(Costs)"), cell("B2", qualifier.lower() + "A1*2"),
        cell("B3", "SUM(" + qualifier.lower() + "A1:A2)"), cell("B4", "预算!A1*2"), RECALCULATE,
    ]
    for tag, writer, reader in (("aster", aster, k), ("k", k, aster)):
        out = root / f"{tag}-quotes.xlsx"
        report = batch(writer, steps, "--output", out)["result"]["spreadsheetCalculations"][0]
        rows, _ = contents(out)
        check([rows[key][1] for key in ("B1", "B2", "B3", "B4")], ["42", "34", "42", "16"])
        check(call(reader, "recalculate", out)["result"], report)


CONSTANTS = {
    "A1": '{TRUE,FALSE;1,""}', "A5": '{#N/A,2;1,"x"}', "D1": "{1}",
    "D2": "TRANSPOSE({1,2;3,4})", "D5": 'TRANSPOSE({TRUE,"x";1,""})',
    "G1": "{1,2;3,4}*2+1", "G5": "{1;2}+{3,4}",
    "J1": "SUM({1,2;3,4})", "J2": 'SUM({1,"2",TRUE,FALSE})',
    "J3": 'COUNT({1,"2",TRUE,FALSE})', "J4": 'AVERAGE({1,"2",TRUE,FALSE})',
    "J5": "SUM({1,2}*{3,4})", "J6": "SUM({1,2}*D2:E2)", "J7": "CONCAT({1,2,3})",
    "K1": 'IF(TRUE,{1,2},0)', "K3": '{"x""y","",TRUE}', "K5": "{ -2 , +3 ; 4 , 5 }",
    "O1": "{1.25,-3.5;1e2,+2}", "O5": '{1,"华东, 税 & 费";2,"A;B"}', "O8": "{true,false}",
    "Q1": "IF(TRUE,{1},0)", "Q2": "TRANSPOSE({1})", "Q3": "{1}+2", "Q4": "SEQUENCE({2})",
    "S1": "SUM({1,#N/A})", "S2": "COUNT({1,#N/A,2})", "S3": "COUNT({TRUE,FALSE})",
}


def verify_constants(root, call, batch, check, k, aster):
    expected = None
    steps = [cell(key, expr) for key, expr in CONSTANTS.items()] + [RECALCULATE]
    for tag, writer, reader in (("aster", aster, k), ("k", k, aster)):
        out = root / f"{tag}-constants.xlsx"
        report = batch(writer, steps, "--output", out)["result"]["spreadsheetCalculations"][0]
        rows, flags = contents(out)
        check(report["formulaCount"], len(CONSTANTS))
        check(rows["A1"], ("b", "1", (CONSTANTS["A1"], {"t": "array", "ref": "A1:B2"})))
        check(rows["B2"], ("str", "", None))
        check(rows["A5"], ("e", "#N/A", (CONSTANTS["A5"], {"t": "array", "ref": "A5:B6"})))
        check(rows["P5"], ("str", "华东, 税 & 费", None))
        check([rows[key][1] for key in ("E2", "D3", "H6", "J1", "J2", "J3", "J4", "J5", "J6")],
              ["3", "2", "6", "10", "4", "1", "1", "11", "7"])
        if expected is None:
            expected = (report, rows, flags)
        else:
            check((report, rows, flags), expected)
        before = out.read_bytes()
        check(call(reader, "set", out, "/Sheet1/B2", "--number", "5", reject=True),
              "use.office.spreadsheet_formula_spill_cell_read_only")
        check(out.read_bytes(), before)
        check(call(reader, "recalculate", out)["result"], report)
        check(contents(out), (rows, flags))
        call(reader, "set", out, "/Sheet1/A1", "--formula", "{9;8}")
        call(writer, "recalculate", out)
        edited, _ = contents(out)
        check(edited["A1"], ("n", "9", ("{9;8}", {"t": "array", "ref": "A1:A2"})))
        check(edited["A2"], ("n", "8", None))
        check(("B1" in edited, "B2" in edited), (False, False))
        for expr in ("{}", "{1,,2}", "{1;2,3}", "IF(FALSE,{A1},1)", "{1+2,3}"):
            check(batch(writer, [cell("A1", 10), cell("B1", expr), RECALCULATE], reject=True),
                  "use.office.spreadsheet_formula_invalid")
        for function in ("SUMIF", "COUNTIF", "AVERAGEIF"):
            check(batch(writer, [cell("B1", f'{function}({{1,2}},">1")'), RECALCULATE], reject=True),
                  f"use.office.spreadsheet_formula_{function.lower()}_range_unsupported")

    # Independently materialize, reopen and replace arrays on either side.
    literal = "{" + ";".join([",".join(["1"] * 32)] * 32) + "}"
    for tag, writer, reader in (("aster", aster, k), ("k", k, aster)):
        for label, expr, size, last, expected in (
            ("edge", "SEQUENCE(257)", 257, "A257", "257"),
            ("grid", "SEQUENCE(32,32)", 1024, "AF32", "1024"),
            ("values", literal, 1024, "AF32", "1"),
            ("transpose", "TRANSPOSE(" + literal + ")", 1024, "AF32", "1"),
        ):
            out = root / f"{tag}-{label}.xlsx"
            result = batch(writer, [cell("A1", expr), RECALCULATE], "--output", out)["result"]
            report = result["spreadsheetCalculations"][0]
            check(report["spillCellCount"], size - 1)
            rows, flags = contents(out)
            check(len(rows), size)
            check(rows[last], ("n", expected, None))
            check(rows["A1"][2], (expr, {"t": "array", "ref": f"A1:{last}"}))
            check(call(reader, "recalculate", out)["result"], report)
            check(contents(out), (rows, flags))
            before = out.read_bytes()
            check(call(reader, "remove", out, f"/Sheet1/{last}", reject=True),
                  "use.office.spreadsheet_formula_spill_cell_read_only")
            check(out.read_bytes(), before)
            call(reader, "set", out, "/Sheet1/A1", "--formula", "SEQUENCE(2)")
            check(contents(out)[1]["forceFullCalc"], "1")
            call(writer, "recalculate", out)
            check(set(contents(out)[0]), {"A1", "A2"})

    # Aster permits larger arrays. The bounded K writer rejects those
    # atomically during calculation and replacement of an existing anchor.
    big = [cell("A1", "SEQUENCE(1025)"), RECALCULATE]
    check(batch(k, big, reject=True), "use.office.spreadsheet_formula_spill_limit")
    reference = root / "aster-large.xlsx"
    result = batch(aster, big, "--output", reference)["result"]["spreadsheetCalculations"][0]
    check(result["spillCellCount"], 1024)
    check(contents(reference)[0]["A1025"], ("n", "1025", None))
    original = reference.read_bytes()
    for command in (("recalculate", reference), ("set", reference, "/Sheet1/A1", "--number", "6"),
                    ("remove", reference, "/Sheet1/A1")):
        check(call(k, *command, reject=True), "use.office.spreadsheet_formula_spill_limit")
        check(reference.read_bytes(), original)


def verify_criteria(root, call, batch, check, k, aster):
    # Distinct weights expose which types matched even if the count agrees.
    keys = [0, 1, 2, None, "TRUE", "FALSE", '"1"', '"01"', '""', '"East"', '"east"', '"*"', '"?"', "1/0"]
    setup = []
    for row, key in enumerate(keys, 1):
        if key is not None:
            setup.append(cell(f"A{row}", key))
        setup.append(cell(f"B{row}", 2 ** (row - 1)))
    formulas = [
        ("SUMIF(A1:A14,0,B1)", "1"), ("SUMIF(A1:A14,1,B1:B2)", "2"),
        ("SUMIF(A1:A14,TRUE,B1:B14)", "16"), ("SUMIF(A1:A14,FALSE,B1)", "32"),
        ('SUMIF(A1:A14,"",B1)', "8"), ('SUMIF(A1:A14,"=01",B1)', "2"),
        ('SUMIF(A1:A14,"=EAST",B1)', "1536"), ('SUMIF(A1:A14,"~*",B1)', "2048"),
        ('SUMIF(A1:A14,"~?",B1)', "4096"), ('SUMIF(A1:A14,">"&A1,B1)', "6"),
        ('COUNTIF(A1:A14,"<>1")', "12"), ('COUNTIF(A1:A14,"<>")', "11"),
        ('COUNTIF(A1:A14," 1")', "0"), ('COUNTIF(A1:A14,">A")', "2"),
        ("COUNTIF(A1:A14,A7)", "1"), ("COUNTIF(A1:A14,A4)", "1"),
        ('COUNTIF(A1:A100000,"")', "99987"), ('AVERAGEIF(A1:A14,">0",B1)', "3"),
        ('AVERAGEIF(A1:A14,">2",B1)', "#DIV/0!"), ('SUMIF(B1:B14,8192,A1:A14)', "#DIV/0!"),
        ('SUMIF(A1:A2,1,B1:C2)', "2"), ('SUMIF(A1:B2,">0",B1)', "2"),
    ]
    steps = setup + [cell(f"D{i}", expr) for i, (expr, _) in enumerate(formulas, 1)] + [RECALCULATE]
    for tag, writer, reader in (("aster", aster, k), ("k", k, aster)):
        out = root / f"{tag}-criteria.xlsx"
        report = batch(writer, steps, "--output", out)["result"]["spreadsheetCalculations"][0]
        rows, flags = contents(out)
        for i, (expr, value) in enumerate(formulas, 1):
            check(rows[f"D{i}"], ("e" if value.startswith("#") else "n", value, (expr, {})))
        check(call(reader, "recalculate", out)["result"], report)
        check(contents(out), (rows, flags))
        call(reader, "set", out, "/Sheet1/A7", "--number", "1")
        check(contents(out)[1], dict(flags, forceFullCalc="1", fullCalcOnLoad="1"))
        call(writer, "recalculate", out)
        check(contents(out)[0]["D2"][1], "66")
        for expr, error in (
            ('SUMIF(A1:A4,"a*",B1)', "sumif_criteria_unsupported"),
            ('COUNTIF(A1:A4,"?")', "countif_criteria_unsupported"),
            ("AVERAGEIF(A1:A4,#N/A)", "averageif_criteria_unsupported"),
            ("SUMIF(A1:A4,1,10)", "sumif_range_unsupported"),
            ('COUNTIF(A1:A100001,"")', "spill_limit"),
            ("SUMIF(A1:A4,1,B1048576)", "spill_limit"),
        ):
            check(batch(writer, [cell("A1", 10), cell("D1", expr), RECALCULATE], reject=True),
                  f"use.office.spreadsheet_formula_{error}")
    return len(formulas)


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def call(binary, *args, reject=False):
        totals["koffice" if binary == k else "aster"] += 1
        return invoke(binary, *args, reject=reject)

    def check(actual, expected):
        if actual != expected:
            raise AssertionError(f"{actual!r} != {expected!r}"[:1500])
        totals["checks"] += 1

    with TemporaryDirectory(prefix="KOffice 公式 ") as folder:
        root = Path(folder)
        source = root / "源 文件.xlsx"
        spec = root / "重算.json"
        call(k, "create", source)
        original = source.read_bytes()

        def batch(binary, steps, *args, reject=False):
            spec.write_text(json.dumps({"schemaVersion": 1, "mutations": steps}), encoding="utf-8")
            response = call(binary, "batch", source, "--input", spec, *args, reject=reject)
            check(source.read_bytes(), original)
            return response

        inputs = [cell(f"{letter}{i}", i * scale) for letter, scale in (("A", 1), ("B", 10)) for i in (1, 2, 3)]
        expressions = [cell(f"D{3*i+1}", text) for i, text in enumerate(FUNCTIONS + EXTRA)]
        inputs.extend((cell("J1", "K1*2"), cell("K1", "L1+3"), cell("L1", "4+0"), cell("M2", '"受控文本"')))
        edits = [*inputs, *expressions, RECALCULATE]
        expected = None
        records = None
        workbook = None
        for tag, writer, reader in (("aster", aster, k), ("k", k, aster)):
            out = root / f"{tag}.xlsx"
            batch_data = batch(writer, edits, "--output", out)["result"]
            check(batch_data["applied"], len(edits))
            report, = batch_data["spreadsheetCalculations"]
            cells, flags = contents(out)
            with ZipFile(out) as package:
                workbook_xml = package.read("xl/workbook.xml")
            check(flags, dict(calcMode="auto", forceFullCalc="0", fullCalcOnLoad="0", calcCompleted="1"))
            check(report["formulaCount"], len(expressions) + 4)
            check(report["spillCellCount"], 17)
            check([entry["cell"] for entry in report["cells"]], report["calculationOrder"])
            check(cells["D91"], ("n", "1", ("SEQUENCE(2,2,1,2)", {"t": "array", "ref": "D91:E92"})))
            check(cells["E92"], ("n", "7", None))
            check(cells["J1"], ("n", "14", ("K1*2", {})))
            check(cells["D67"][1], "A😀")
            check(cells["D73"][1], "3")
            product_row = 3 * (len(FUNCTIONS) + EXTRA.index("SUM(A1:A3*B1:B3)")) + 1
            check(cells[f"D{product_row}"][1], "140")
            if expected is None:
                expected, records, workbook = report, cells, workbook_xml
            else:
                check(report, expected)
                check(workbook_xml, workbook)
                for address in records.keys() | cells.keys():
                    check((address, cells.get(address)), (address, records.get(address)))

            before = out.read_bytes()
            anchor = call(reader, "get", out, "/Sheet1/D91")["node"]
            check((anchor["format"]["formulaType"], anchor["format"]["formulaRef"]), ("array", "D91:E92"))
            child = call(reader, "get", out, "/Sheet1/E92")["node"]
            check((child["text"], "formula" in child["format"]), ("7", False))
            other = root / f"{tag}-recalculated.xlsx"
            again = call(reader, "recalculate", out, "--output", other)
            check(again["inPlace"], False)
            check(out.read_bytes(), before)
            check(again["result"], expected)
            check(contents(other), (records, flags))
            check(call(writer, "get", other, "/Sheet1/J1")["node"]["text"], "14")

            for expression, code in (("ZZZ()", "function_unsupported"), ("A1+1", "cycle"), ("MIN()", "function_arity")):
                failure = batch(writer, [cell("B1", 6), cell("A1", expression), RECALCULATE], reject=True)
                check(failure, "use.office.spreadsheet_formula_" + code)
            invalid = root / f"{tag}-invalid.xlsx"
            call(writer, "set", source, "/Sheet1/A1", "--formula", "ZZZ()", "--output", invalid)
            bad = invalid.read_bytes()
            check(call(reader, "recalculate", invalid, reject=True),
                  "use.office.spreadsheet_formula_function_unsupported")
            check(invalid.read_bytes(), bad)
            check(source.read_bytes(), original)
            spill = root / f"{tag}-spill.xlsx"
            steps = [cell("D1", 2), cell("A1", "SEQUENCE(D1,2)"), RECALCULATE]
            initial = batch(writer, steps, "--output", spill)["result"]["spreadsheetCalculations"][0]
            check(initial["cells"][0]["spillRange"], "A1:B2")
            before = spill.read_bytes()
            for command in (("set", "B2", "--number", "9"), ("set", "A1:B2", "--number", "9"), ("remove", "B2")):
                name, address, *args = command
                failure = call(reader, name, spill, f"/Sheet1/{address}", *args, reject=True)
                check(failure, "use.office.spreadsheet_formula_spill_cell_read_only")
                check(spill.read_bytes(), before)

            updated = root / f"{tag}-resize.xlsx"
            call(reader, "set", spill, "/Sheet1/D1", "--number", "1", "--output", updated)
            resized = call(reader, "recalculate", updated)
            check(resized["inPlace"], True)
            check(resized["result"]["cells"][0]["spillRange"], "A1:B1")
            check(set(contents(updated)[0]), {"A1", "B1", "D1"})
            check(call(writer, "get", updated, "/Sheet1/B1")["node"]["text"], "2")
            for action in ("set", "remove"):
                dest = root / f"{tag}-{action}.xlsx"
                args = ["--number", "9"] if action == "set" else []
                call(reader, action, spill, "/Sheet1/A1", *args, "--output", dest)
                check(set(contents(dest)[0]), {"A1", "D1"} if action == "set" else {"D1"})
                check(call(writer, "get", dest, "/Sheet1/D1")["node"]["text"], "2")
                if action == "set":
                    check(call(writer, "get", dest, "/Sheet1/A1")["node"]["text"], "9")
                check(spill.read_bytes(), before)

        verify_table_calculations(root, call, batch, check, k, aster)
        verify_quoted_worksheets(root, call, batch, check, k, aster)
        verify_constants(root, call, batch, check, k, aster)
        criteria_count = verify_criteria(root, call, batch, check, k, aster)

    return dict(hashes=hashes, formulas=len(expressions) + 4, tableFormulas=17, quotedFormulas=4,
                constantFormulas=len(CONSTANTS), largeArrays=4, criteriaFormulas=criteria_count, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
