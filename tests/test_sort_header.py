"""Verify worksheet commands with independent XLSX part inspection."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET
from zipfile import ZIP_DEFLATED, ZipFile


ROOT = Path(__file__).resolve().parents[1]
CLI = Path(os.environ.get("KOFFICE_CLI", ROOT / "target/bin/koffice-cli")).resolve()


class HeaderTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.env = dict(PATH="/usr/bin:/bin", HOME=str(self.home), TMPDIR=str(self.home),
                        USERPROFILE=str(self.home), TEMP=str(self.home), TMP=str(self.home))
        (self.home / "data.csv").write_bytes(b"9,99\n2,22\n1,11\n")
        self.call("create", "base.xlsx")

    def call(self, *args, invalid=False, stdin=b""):
        before = self.snapshot()
        p = subprocess.run([CLI, *args, "--json"], cwd=self.home, env=self.env, capture_output=True, timeout=15, input=stdin)
        self.assertEqual(p.returncode, int(bool(invalid)), (args, p.stdout, p.stderr))
        reply = json.loads(p.stdout)
        self.assertIs(reply["ok"], not invalid)
        if invalid:
            self.assertEqual(reply["error"]["code"], "use.cli.invalid_usage" if invalid is True else invalid)
            self.assertEqual(before, self.snapshot())
            return reply["error"]
        return reply["data"]

    def snapshot(self):
        return {p.name: p.read_bytes() for p in self.home.iterdir()}

    def worksheet(self, name):
        with ZipFile(self.home / name) as package:
            return ET.fromstring(package.read("xl/worksheets/sheet1.xml"))

    def test_move_implicit_end_and_unchanged_compressed_archive(self):
        book = "分 表.xlsx"
        self.call("copy", "base.xlsx", "/Sheet1", "--name", "二", "--output", book)
        moved = self.call("move", book, "/Sheet1")
        self.assertTrue(moved["changed"])
        with ZipFile(self.home / book) as source, ZipFile(self.home / "compressed.xlsx", "w", ZIP_DEFLATED) as z:
            xml = ET.fromstring(source.read("xl/workbook.xml"))
            self.assertEqual([s.get("name") for s in xml.findall("{*}sheets/{*}sheet")], ["二", "Sheet1"])
            for part in source.namelist():
                z.writestr(part, source.read(part))
        path = self.home / "compressed.xlsx"
        original = path.read_bytes()
        for options in ((), ("--after", "/二", "--output", "same.xlsx")):
            result = self.call("move", path.name, "/Sheet1", *options)
            self.assertFalse(result["changed"])
            self.assertEqual(result["revision"]["archiveBytes"], len(original))
            self.assertEqual(path.read_bytes(), original)
        self.assertEqual((self.home / "same.xlsx").read_bytes(), original)

    def test_table_keeps_all_value_filter_members_on_style_update(self):
        book, path = "表格 订单.xlsx", "/Sheet1/table[1]"
        values = ["未完成", "A & B", "OK"]
        criteria = json.dumps(dict(column=0, criteria=dict(type="values", values=values)), ensure_ascii=False)
        self.call("add", "base.xlsx", "/Sheet1", "--type", "table", "--name", "Orders", "--range", "A1:B5",
                  "--table-column", "状态", "--table-column", "数量", "--filter", criteria, "--output", book)
        self.call("set", book, path, "--style", "light:8")
        self.assertEqual(self.call("get", book, path)["node"]["format"]["styleNumber"], "8")
        node = self.call("get", book, path + "/autofilter", "--depth", "2")["node"]
        self.assertEqual([v["text"] for v in node["children"][0]["children"]], values)
        with ZipFile(self.home / book) as z:
            table = ET.fromstring(z.read("xl/tables/table1.xml"))
            self.assertEqual([v.get("val") for v in table.findall(".//{*}filter")], values)
        self.call("set", book, path, "--clear-filters")
        self.assertEqual(self.call("get", book, path + "/autofilter")["node"]["childCount"], 0)
        self.call("set", book, path, "--filter", criteria, "--clear-filters", invalid=True)

    def test_formula_import_set_and_recalculate(self):
        self.call("import", "base.xlsx", "/Sheet1", "--stdin", "--format", "csv",
                  stdin=b'2,3,=A1+B1\n4,5,"==SUM(A1:B2)"\n')
        for addr, expression in (("C1", "A1+B1"), ("C2", "SUM(A1:B2)")):
            cell = self.worksheet("base.xlsx").find(f".//{{*}}c[@r='{addr}']")
            self.assertEqual(cell.findtext("{*}f"), expression)
            self.assertIsNone(cell.find("{*}v"))
            node = self.call("get", "base.xlsx", "/Sheet1/" + addr)["node"]
            self.assertEqual(node["format"]["formula"], expression)
            self.assertEqual(node["format"]["formulaCached"], "false")
        self.call("recalculate", "base.xlsx")
        for addr, value in (("C1", "5"), ("C2", "14")):
            node = self.call("get", "base.xlsx", "/Sheet1/" + addr)["node"]
            self.assertEqual(node["format"]["formulaCached"], "true")
            self.assertEqual(node["text"], value)
        self.call("set", "base.xlsx", "/Sheet1/C1", "--formula", '="A&B"<>"<"')
        cell = self.worksheet("base.xlsx").find(".//{*}c[@r='C1']")
        self.assertEqual(cell.findtext("{*}f"), '"A&B"<>"<"')
        self.assertIsNone(cell.find("{*}v"))

    def test_invalid_formulas_leave_workbook_untouched(self):
        for expr, offset, chars in (("A1+", 3, 3), ('"世界"+', 9, 5), ("IF(1,A1,1+)", 10, 10)):
            for args, data in [(("set", "base.xlsx", "/Sheet1/A1", "--formula", "=" + expr), b""),
                               (("import", "base.xlsx", "/Sheet1", "--stdin", "--format", "tsv"),
                                ('2\t3\t"=' + expr.replace('"', '""') + '"\n').encode())]:
                with self.subTest(expr=expr, cmd=args[0]):
                    err = self.call(*args, stdin=data, invalid="use.office.spreadsheet_formula_invalid")
                    self.assertEqual(err["details"]["byteOffset"], offset)
                    self.assertEqual(err["details"]["characterOffset"], chars)

    def test_sort_boolean_and_omitted(self):
        self.call("import", "base.xlsx", "/Sheet1", "data.csv")
        for index, value in enumerate((None, "true", "FALSE", "TrUe", "false")):
            with self.subTest(value=value):
                output = f"sorted-{index}.xlsx"
                flags = [] if value is None else ["--header", value]
                result = self.call("native", "sort", "base.xlsx", "/Sheet1", "--key", "A", *flags, "--output", output)
                expected = (value or "").lower() == "true"
                self.assertIs(result["sort"]["header"], expected)
                rows = [[int(v.text) for v in r.findall(".//{*}v")] for r in self.worksheet(output).findall(".//{*}row")]
                self.assertEqual(rows, [[9, 99], [1, 11], [2, 22]] if expected else [[1, 11], [2, 22], [9, 99]])

    def test_range_keys_roundtrip_and_clear(self):
        (self.home / "sort.csv").write_bytes(b"name,rank,side\nb,3,a\nB,5,b\na,7,c\n")
        self.call("import", "base.xlsx", "/Sheet1", "sort.csv")
        original = self.snapshot()["base.xlsx"]
        for sensitive, expected in [(False, ["a", "7", "a", "B", "5", "b", "b", "3", "c"]),
                                    (True, ["B", "5", "a", "a", "7", "b", "b", "3", "c"])]:
            output = f"sorted-{sensitive}.xlsx"
            result = self.call("sort", "base.xlsx", "/Sheet1/A1:B4", "--header", "true",
                               "--key", "a:ascending", "--key", "B:descending",
                               "--case-sensitive", str(sensitive).lower(), "--output", output)
            self.assertEqual(original, self.snapshot()["base.xlsx"])
            self.assertEqual(result["range"], "/Sheet1/A1:B4")
            self.assertEqual(result["sort"], dict(header=True, caseSensitive=sensitive, keys=[
                dict(column="a", direction="ascending"), dict(column="B", direction="descending")]))
            sheet = self.worksheet(output)
            rows = sheet.findall("./{*}sheetData/{*}row")
            self.assertEqual([c.get("r") for row in rows for c in row],
                             [f"{col}{n}" for n in range(1, 5) for col in "ABC"])
            self.assertEqual(["".join(c.itertext()) for row in rows for c in row],
                             ["name", "rank", "side", *expected])
            state, = sheet.findall("./{*}sortState")
            self.assertEqual(state.get("ref"), "A1:B4")
            self.assertEqual(state.get("caseSensitive"), "1" if sensitive else None)
            self.assertEqual([c.attrib for c in state], [{"ref": "A2:A4"}, {"ref": "B2:B4", "descending": "1"}])
            node = self.call("get", output, "/Sheet1/sort")["node"]
            self.assertEqual(node, result["node"])
            self.assertEqual(node["text"], "A ascending, B descending")
            self.assertEqual([k["format"]["ref"] for k in node["children"]], ["A2:A4", "B2:B4"])
            self.call("sort", output, "/Sheet1", "--key", "B:desc", "--header", "true")
            replaced = self.worksheet(output)
            state, = replaced.findall("./{*}sortState")
            self.assertEqual([c.attrib for c in state], [{"ref": "B2:B4", "descending": "1"}])
            self.call("remove", output, "/Sheet1/sort")
            cleared = self.worksheet(output)
            self.assertIsNone(cleared.find("./{*}sortState"))
            self.assertEqual(ET.tostring(cleared.find("./{*}sheetData")), ET.tostring(replaced.find("./{*}sheetData")))

    def test_sparse_range_refreshes_dimension_and_preserves_row_metadata(self):
        with ZipFile(self.home / "base.xlsx") as source, ZipFile(self.home / "sparse.xlsx", "w") as dest:
            for name in source.namelist():
                data = source.read(name)
                if name == "xl/worksheets/sheet1.xml":
                    root = ET.fromstring(data)
                    ns = root.tag.split("}")[0] + "}"
                    root.insert(0, ET.Element(ns + "dimension", ref="B3:C5"))
                    body = root.find(ns + "sheetData")
                    row = ET.SubElement(body, ns + "row", r="3", ht="23", customHeight="1")
                    ET.SubElement(ET.SubElement(row, ns + "c", r="B3", s="0"), ns + "v").text = "9"
                    ET.SubElement(ET.SubElement(row, ns + "c", r="C3"), ns + "v").text = "11"
                    row = ET.SubElement(body, ns + "row", r="5")
                    ET.SubElement(ET.SubElement(row, ns + "c", r="B5"), ns + "v").text = "1"
                    data = ET.tostring(root, encoding="utf-8")
                dest.writestr(name, data)
        self.call("sort", "sparse.xlsx", "/Sheet1/B2:B5", "--key", "B")
        sheet = self.worksheet("sparse.xlsx")
        self.assertEqual(sheet.find("{*}dimension").get("ref"), "B2:C3")
        self.assertEqual(sheet.find(".//{*}row[@r='3']").get("ht"), "23")
        self.assertEqual(sheet.find(".//{*}c[@r='B3']").get("s"), "0")
        self.assertEqual([(c.get("r"), c.find("{*}v").text) for c in sheet.findall(".//{*}c")],
                         [("B2", "1"), ("B3", "9"), ("C3", "11")])

    def test_sort_is_stable_and_blanks_stay_last(self):
        (self.home / "sort.csv").write_bytes(b"9,1\n,2\nA,3\n10,4\na,5\n")
        self.call("import", "base.xlsx", "/Sheet1", "sort.csv")
        result = self.call("sort", "base.xlsx", "/Sheet1", "--key", "A:desc")
        self.assertEqual(result["range"], "/Sheet1")
        self.assertEqual([c.find("{*}v").text for c in self.worksheet("base.xlsx").findall(".//{*}c")
                          if c.get("r").startswith("B")], ["4", "1", "3", "5", "2"])

    def test_sort_rejects_invalid_options_and_ranges(self):
        self.call("import", "base.xlsx", "/Sheet1", "data.csv")
        args = ("sort", "base.xlsx", "/Sheet1/A1:B3", "--key", "A")
        for flags in [("--case-sensitive",), ("--case-sensitive", "yes"), ("--force",),
                      ("--case-sensitive", "true", "--case-sensitive", "false"),
                      ("--output", "first.xlsx", "--output", "second.xlsx")]:
            self.call(*args, *flags, invalid=True)
        self.call(*args, "--key", "a:desc", invalid="use.office.spreadsheet_sort_column_duplicate")
        self.call(*args, "--key", "C", invalid="use.office.spreadsheet_sort_column_outside_range")
        self.call("sort", "base.xlsx", "/Sheet1/A1:B50001", "--key", "A",
                  invalid="use.office.spreadsheet_sort_range_limit")
        self.call("set", "base.xlsx", "/Sheet1/C3", "--formula", "A3+B3")
        self.call(*args, "--output", "unsafe.xlsx", invalid="use.office.spreadsheet_sort_formula_unsupported")

    def test_import_header_is_switch(self):
        for enabled in (False, True):
            output = f"import-{enabled}.xlsx"
            flags = ["--header"] if enabled else []
            result = self.call("import", "base.xlsx", "/Sheet1", "--file", "data.csv", *flags,
                               "--start-cell", "B2", "--output", output)
            self.assertIs(result["result"]["header"], enabled)
            self.assertEqual(result["source"], "data.csv")
            self.assertFalse(result["inPlace"])
            self.assertEqual(result["result"]["range"], "B2:C4")
            self.assertEqual(result["result"]["format"], "csv")
            sheet = self.worksheet(output)
            self.assertEqual(len(sheet.findall(".//{*}row")), 3)
            self.assertEqual(sheet.find(".//{*}c").get("r"), "B2")
            pane = sheet.find(".//{*}pane")
            auto = sheet.find(".//{*}autoFilter")
            if enabled:
                self.assertEqual(pane.get("topLeftCell"), "B3")
                self.assertEqual(pane.get("ySplit"), "2")
                self.assertEqual(auto.get("ref"), "B2:C4")
            else:
                self.assertIsNone(pane)
                self.assertIsNone(auto)

    def test_stdin_and_file_metadata(self):
        before = self.snapshot()["base.xlsx"]
        result = self.call("import", "base.xlsx", "/Sheet1", "--stdin", "--format", "CSV",
                           "--output", "copy.xlsx", stdin=b'"one,one",two\nthree,four')
        self.assertEqual(result["source"], "stdin")
        self.assertFalse(result["inPlace"])
        self.assertEqual(result["result"]["range"], "A1:B2")
        self.assertEqual(self.snapshot()["base.xlsx"], before)
        self.assertEqual([t.text for t in self.worksheet("copy.xlsx").findall(".//{*}t")],
                         ["one,one", "two", "three", "four"])
        (self.home / "table.tab").write_bytes(b"Name\tAmount\tDate\nAlpha\t42\t2026-07-17\nBeta\tTRUE\t2026-07-18")
        result = self.call("import", "base.xlsx", "/Sheet1", "table.tab", "--header", "--start-cell", "B2")
        self.assertTrue(result["inPlace"])
        self.assertEqual(result["result"]["range"], "B2:D4")
        self.assertEqual(result["result"]["format"], "tsv")
        self.assertEqual(result["result"]["freezePath"], "/Sheet1/freeze")
        result = self.call("import", "base.xlsx", "/Sheet1", "data.csv")
        self.assertEqual(result["result"]["range"], "A1:B3")
        sheet = self.worksheet("base.xlsx")
        cells = {c.get("r"): "".join(c.itertext()) for c in sheet.findall(".//{*}c")}
        self.assertEqual(cells, {"A1": "9", "B1": "99", "A2": "2", "B2": "22", "A3": "1", "B3": "11",
                                 "C2": "Amount", "D2": "Date", "C3": "42", "D3": "46220",
                                 "B4": "Beta", "C4": "1", "D4": "46221"})
        self.assertEqual(sheet.find("{*}autoFilter").get("ref"), "B2:D4")
        self.assertEqual(sheet.find(".//{*}pane").get("topLeftCell"), "B3")

    def test_import_partial_rows_explicit_empties_and_sparse_insert(self):
        args = ("import", "base.xlsx", "/Sheet1", "--stdin", "--format", "csv")
        self.call(*args, stdin=b"left,old,keep,right\nL,old,clear,R\nL3,clear,old,R3")
        self.call(*args, "--start-cell", "D5", stdin=b"tail")
        before = self.snapshot()["base.xlsx"]
        result = self.call(*args, "--start-cell", "B1", "--output", "result.xlsx",
                           stdin=b'new\r\nb2,\n"",c3\rB4,C4')
        self.assertEqual(before, self.snapshot()["base.xlsx"])
        self.assertEqual(result["result"], dict(path="/Sheet1/B1:C4", sheet="/Sheet1", startCell="B1",
                         range="B1:C4", format="csv", rowCount=4, columnCount=2, header=False, changed=True))
        sheet = self.worksheet("result.xlsx")
        cells = [(c.get("r"), "".join(c.itertext())) for c in sheet.findall(".//{*}c")]
        self.assertEqual(cells, [("A1", "left"), ("B1", "new"), ("C1", "keep"), ("D1", "right"),
                                 ("A2", "L"), ("B2", "b2"), ("C2", ""), ("D2", "R"),
                                 ("A3", "L3"), ("B3", ""), ("C3", "c3"), ("D3", "R3"),
                                 ("B4", "B4"), ("C4", "C4"), ("D5", "tail")])
        self.assertEqual(sheet.find("{*}dimension").get("ref"), "A1:D5")
        for addr in ["C2", "B3"]:
            cell = sheet.find(f".//{{*}}c[@r='{addr}']")
            self.assertIsNone(cell.get("t"))
            self.assertEqual(len(cell), 0)

    def test_import_bom_multiline_types_and_repeated_header(self):
        args = ("import", "base.xlsx", "/Sheet1", "--stdin", "--format", "csv", "--header")
        data = '\ufeffName,Value,Date\r\n"上海, ""A""",001,"line 1\nline 2"\r\n\r\nBeta,TRUE,2025-01-01'
        receipt = self.call(*args, "--start-cell", "B2", stdin=data.encode())["result"]
        self.assertEqual(receipt["range"], "B2:D5")
        self.assertEqual(receipt["filterPath"], "/Sheet1/autofilter")
        self.assertEqual(receipt["freezePath"], "/Sheet1/freeze")
        sheet = self.worksheet("base.xlsx")
        cells = {c.get("r"): c for c in sheet.findall(".//{*}c")}
        self.assertNotIn("B4", cells)
        self.assertEqual(cells["B3"].find(".//{*}t").text, '上海, "A"')
        self.assertEqual(cells["D3"].find(".//{*}t").text, "line 1\nline 2")
        self.assertEqual(cells["C3"].find("{*}v").text, "001")
        self.assertEqual(cells["C5"].get("t"), "b")
        self.assertEqual(cells["C5"].find("{*}v").text, "1")
        self.assertEqual(cells["D5"].find("{*}v").text, "45658")
        with ZipFile(self.home / "base.xlsx") as package:
            styles = ET.fromstring(package.read("xl/styles.xml"))
            style = styles.find("{*}cellXfs")[int(cells["D5"].get("s"))]
            formats = {n.get("numFmtId"): n.get("formatCode") for n in styles.find("{*}numFmts")}
            self.assertEqual(formats[style.get("numFmtId")], "yyyy-mm-dd")
            calc = ET.fromstring(package.read("xl/workbook.xml")).find("{*}calcPr")
            self.assertEqual(calc.get("fullCalcOnLoad"), "1")
            self.assertEqual(calc.get("forceFullCalc"), "1")
        self.call(*args, "--start-cell", "C3", stdin=b"a,b\nfalse,2025-01-02")
        sheet = self.worksheet("base.xlsx")
        self.assertEqual([f.get("ref") for f in sheet.findall("{*}autoFilter")], ["C3:D4"])
        self.assertEqual([p.get("topLeftCell") for p in sheet.findall(".//{*}pane")], ["C4"])
        freeze = self.call("get", "base.xlsx", receipt["freezePath"])["node"]
        self.assertEqual(freeze["type"], "frozen-pane")
        self.assertEqual(freeze["format"]["frozenRows"], "3")
        self.assertEqual(freeze["format"]["topLeftCell"], "C4")
        auto = self.call("get", "base.xlsx", receipt["filterPath"])["node"]
        self.assertEqual(auto["type"], "auto-filter")
        self.assertEqual(auto["format"]["ref"], "C3:D4")

    def test_import_preserves_styled_cells_and_1904_epoch(self):
        with ZipFile(self.home / "base.xlsx") as source, ZipFile(self.home / "styled.xlsx", "w") as dest:
            for name in source.namelist():
                data = source.read(name)
                if name == "xl/workbook.xml":
                    root = ET.fromstring(data)
                    ns = root.tag.split("}")[0] + "}"
                    root.insert(0, ET.Element(ns + "workbookPr", date1904="1"))
                    data = ET.tostring(root, encoding="utf-8")
                if name == "xl/worksheets/sheet1.xml":
                    root = ET.fromstring(data)
                    ns = root.tag.split("}")[0] + "}"
                    body = root.find(ns + "sheetData")
                    row = ET.SubElement(body, ns + "row", r="2", ht="21", customHeight="1")
                    cell = ET.SubElement(row, ns + "c", r="B2", s="0")
                    ET.SubElement(cell, ns + "f").text = "1+2"
                    ET.SubElement(cell, ns + "v").text = "3"
                    ext = ET.SubElement(ET.SubElement(cell, ns + "extLst"), ns + "ext", uri="test")
                    ET.SubElement(ext, "{urn:sample}note").text = "retain"
                    ET.SubElement(ET.SubElement(row, ns + "c", r="D2"), ns + "f").text = "B2+1"
                    ET.SubElement(body, ns + "row", r="3", ht="26", customHeight="1")
                    data = ET.tostring(root, encoding="utf-8")
                dest.writestr(name, data)
        self.call("import", "styled.xlsx", "/Sheet1", "--stdin", "--format", "tsv", "--start-cell", "B2",
                  stdin=b"25\t1904-01-02\nfoo\tbar")
        sheet = self.worksheet("styled.xlsx")
        cell = sheet.find(".//{*}c[@r='B2']")
        self.assertEqual(cell.get("s"), "0")
        self.assertIsNone(cell.find("{*}f"))
        self.assertEqual(cell.find("{*}v").text, "25")
        self.assertEqual(cell.find(".//{urn:sample}note").text, "retain")
        self.assertEqual(sheet.find(".//{*}c[@r='C2']/{*}v").text, "1")
        self.assertEqual(sheet.find(".//{*}c[@r='D2']/{*}f").text, "B2+1")
        self.assertEqual(sheet.find(".//{*}c[@r='B3']//{*}t").text, "foo")
        self.assertEqual([row.get("ht") for row in sheet.findall(".//{*}row")], ["21", "26"])

    def workbook_without_styles(self):
        with ZipFile(self.home / "base.xlsx") as source, ZipFile(self.home / "plain.xlsx", "w") as dest:
            for name in source.namelist():
                if name == "xl/styles.xml":
                    continue
                data = source.read(name)
                if name in {"xl/_rels/workbook.xml.rels", "[Content_Types].xml"}:
                    root = ET.fromstring(data)
                    for child in list(root):
                        if child.get("Type", "").endswith("/styles") or child.get("PartName") == "/xl/styles.xml":
                            root.remove(child)
                    ET.register_namespace("", root.tag[1:].split("}")[0])
                    data = ET.tostring(root, encoding="utf-8")
                dest.writestr(name, data)

    def test_date_import_into_workbook_without_styles(self):
        self.workbook_without_styles()
        for start in ["A1", "A2"]:
            self.call("import", "plain.xlsx", "/Sheet1", "--stdin", "--format", "csv",
                      "--start-cell", start, stdin=b"2025-01-01")
        with ZipFile(self.home / "plain.xlsx") as package:
            styles = ET.fromstring(package.read("xl/styles.xml"))
            xfs = styles.find("{*}cellXfs")
            self.assertEqual(len(xfs), int(xfs.get("count")))
            rels = ET.fromstring(package.read("xl/_rels/workbook.xml.rels"))
            self.assertEqual(len({item.get("Id") for item in rels}), len(rels))
            link, = [item for item in rels if item.get("Type").endswith("/styles")]
            self.assertIn(link.get("Target"), ("styles.xml", "/xl/styles.xml"))
            types = ET.fromstring(package.read("[Content_Types].xml"))
            override, = [item for item in types if item.get("PartName") == "/xl/styles.xml"]
            self.assertTrue(override.get("ContentType").endswith("spreadsheetml.styles+xml"))
        cells = self.worksheet("plain.xlsx").findall(".//{*}c")
        self.assertEqual([c.find("{*}v").text for c in cells], ["45658", "45658"])
        self.assertTrue(all(0 < int(c.get("s")) < len(xfs) for c in cells))

    def test_range_styles_on_a_workbook_without_styles(self):
        self.workbook_without_styles()
        dest = "格式 预算.xlsx"
        self.call("set", "plain.xlsx", "/Sheet1/A1", "--formula", "1+2", "--output", dest)
        self.call("set", dest, "/Sheet1/A1", "--numfmt", "percent", "--border", "thin")
        self.call("set", dest, "/Sheet1/B2", "--number", "42", "--fill-color", "ABCDEF")
        row = self.call("set", dest, "/sheet1/c3:a1", "--border-top", "mediumDashDotDot", "--border-top-color", "#091F0F")
        self.assertEqual(row["node"]["childCount"], 9)
        first = self.call("get", dest, "/Sheet1/A1")["node"]["format"]
        self.assertEqual((first["formula"], first["borderLeft"], first["numberFormat"]), ("1+2", "thin", "0.00%"))
        other = self.call("get", dest, "/Sheet1/B2")["node"]
        self.assertEqual((other["text"], other["format"]["fill"]), ("42", "ABCDEF"))
        with ZipFile(self.home / dest) as archive:
            self.assertIsNone(archive.testzip())
            rels = ET.fromstring(archive.read("xl/_rels/workbook.xml.rels"))
            self.assertEqual([r.get("Target") for r in rels if r.get("Type").endswith("/styles")], ["styles.xml"])
            types = ET.fromstring(archive.read("[Content_Types].xml"))
            self.assertEqual(sum(t.get("PartName") == "/xl/styles.xml" for t in types), 1)
            styles = ET.fromstring(archive.read("xl/styles.xml"))
            sheet = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
            cells = sheet.findall(".//{*}c")
            self.assertEqual([c.get("r") for c in cells], [f"{c}{r}" for r in range(1, 4) for c in "ABC"])
            self.assertEqual(len({c.get("s") for c in cells}), 3)
            for cell in cells:
                xf = styles.find("{*}cellXfs")[int(cell.get("s"))]
                border = styles.find("{*}borders")[int(xf.get("borderId"))]
                self.assertEqual(border.find("{*}top/{*}color").get("rgb"), "FF091F0F")

    def test_sparse_merge_conflicts_and_virtual_cells(self):
        dest = "base.xlsx"
        self.call("set", dest, "/Sheet1/B2", "--text", "保留")
        for ref in ("C3:A1", "F1:G2"):
            self.call("set", dest, "/Sheet1/" + ref, "--merge-cells", "true")
        anchor = self.call("get", dest, "/Sheet1/A1")["node"]
        self.assertEqual(anchor["format"]["mergeAnchor"], "true")
        self.assertEqual(self.call("get", dest, "/Sheet1/C1")["node"]["format"]["mergeAnchor"], "false")
        self.assertEqual(self.call("get", dest, "/Sheet1/mergeCell[2]")["node"]["text"], "F1:G2")
        before = self.snapshot()
        self.assertFalse(self.call("set", dest, "/Sheet1/A1:C3", "--merge-cells", "true")["changed"])
        self.assertFalse(self.call("set", dest, "/Sheet1/H3:J4", "--merge-cells", "false")["changed"])
        self.assertEqual(before, self.snapshot())
        err = self.call("set", dest, "/Sheet1/C1:G1", "--merge-cells", "false", "--text", "丢弃",
                        invalid="use.office.spreadsheet_merge_not_exact")
        self.assertEqual(err["details"], {"requested": "C1:G1", "validRanges": ["A1:C3", "F1:G2"]})
        self.call("set", dest, "/Sheet1/C1:G1", "--merge-cells", "true", "--fill", "001122",
                  invalid="use.office.spreadsheet_merge_overlap")
        self.call("set", dest, "/Sheet1/A1:C3", "--merge-cells", "false")
        sheet = self.worksheet(dest)
        self.assertEqual([c.get("r") for c in sheet.findall(".//{*}c")], ["B2"])
        self.assertEqual(sheet.find(".//{*}t").text, "保留")
        self.assertEqual(sheet.find("{*}mergeCells").get("count"), "1")
        self.assertEqual(sheet.find("{*}mergeCells/{*}mergeCell").get("ref"), "F1:G2")
        self.call("set", dest, "/Sheet1/F1:G2", "--merge-cells", "false")
        self.assertIsNone(self.worksheet(dest).find("{*}mergeCells"))

    def test_table_overlap_and_worksheet_order(self):
        with ZipFile(self.home / "base.xlsx") as source, ZipFile(self.home / "tables.xlsx", "w") as dest:
            for name in source.namelist():
                data = source.read(name)
                if name == "xl/worksheets/sheet1.xml":
                    data = data.replace(b"</worksheet>", b'<pageMargins left="1"/><tableParts count="1" '
                        b'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
                        b'<tablePart r:id="rId9"/></tableParts></worksheet>')
                dest.writestr(name, data)
            dest.writestr("xl/worksheets/_rels/sheet1.xml.rels", b'<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
                          b'<Relationship Id="rId9" Target="../tables/table1.xml" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/table"/></Relationships>')
            dest.writestr("xl/tables/table1.xml", b'<table xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" ref="B4:D7"/>')
        self.call("set", "tables.xlsx", "/Sheet1/B2:B4", "--merge-cells", "true",
                  invalid="use.office.spreadsheet_merge_table_overlap")
        self.call("set", "tables.xlsx", "/Sheet1/A1:C1", "--merge-cells", "true")
        children = [n.tag.split("}")[-1] for n in self.worksheet("tables.xlsx")]
        self.assertLess(children.index("mergeCells"), children.index("pageMargins"))

    def test_unmerge_preserves_unknown_collection_attributes(self):
        self.worksheet_fixture('<mergeCells count="1" xmlns:v="urn:sample" v:keep="yes">'
                                '<mergeCell ref="A1:C2"/></mergeCells>')
        self.call("set", "rules.xlsx", "/Sheet1/A1:C2", "--merge-cells", "false", "--output", "lost.xlsx",
                  invalid="use.office.spreadsheet_merge_unknown_content")

    def test_invalid_existing_merges_block_edits(self):
        for left, right in (("A1:C2", "C2:A1"), ("B2:B4", "A1:C2"), ("BK4:CM10", "BL9:XFD11"),
                            ("XFD10:XFD11", "A1:XFD10")):
            self.worksheet_fixture(f'<mergeCells count="2"><mergeCell ref="{left}"/>'
                                    f'<mergeCell ref="{right}"/></mergeCells>')
            self.call("set", "rules.xlsx", "/Sheet1/F20:G21", "--merge-cells", "true",
                      invalid="use.office.spreadsheet_merge_invalid")
            self.call("set", "rules.xlsx", "/Sheet1/" + left, "--merge-cells", "false",
                      invalid="use.office.spreadsheet_merge_invalid")
        self.worksheet_fixture('<mergeCells count="4"><mergeCell ref="BM4:XFD6"/><mergeCell ref="A7:XFD8"/>'
                                '<mergeCell ref="A4:BL6"/><mergeCell ref="A1:XFD3"/></mergeCells>')
        self.call("set", "rules.xlsx", "/Sheet1/F9:G10", "--merge-cells", "true")
        self.assertEqual(self.worksheet("rules.xlsx").find("{*}mergeCells").get("count"), "5")

    def test_filter_rejects_merge_overlap_and_precedes_merges(self):
        self.call("set", "base.xlsx", "/Sheet1/A1:C2", "--merge-cells", "true")
        args = ["add", "base.xlsx", "/Sheet1", "--type", "auto-filter", "--range"]
        self.call(*args, "B1:D10", invalid="use.office.spreadsheet_filter_merge_overlap")
        self.call(*args, "A0:D2", invalid="use.office.spreadsheet_filter_range_invalid")
        self.call(*args, "D10:B3")
        sheet = self.worksheet("base.xlsx")
        tags = [child.tag.split("}")[-1] for child in sheet]
        self.assertLess(tags.index("autoFilter"), tags.index("mergeCells"))
        self.assertEqual(sheet.find("{*}autoFilter").get("ref"), "B3:D10")
        self.call(*args, "F1:G9", invalid="use.office.spreadsheet_filter_exists")

    def worksheet_fixture(self, xml, date1904=False):
        with ZipFile(self.home / "base.xlsx") as source, ZipFile(self.home / "rules.xlsx", "w") as dest:
            for name in source.namelist():
                data = source.read(name)
                if name == "xl/worksheets/sheet1.xml":
                    data = data.replace(b"</worksheet>", xml.encode() + b"</worksheet>")
                if name == "xl/workbook.xml" and date1904:
                    data = data.replace(b"<sheets>", b'<workbookPr date1904="1"/><sheets>')
                dest.writestr(name, data)

    def test_validation_implicit_operator_epoch_and_attribute_retention(self):
        other = '<dataValidation sqref="F1" type="custom"><formula1>F1&gt;0</formula1></dataValidation>'
        self.worksheet_fixture('<dataValidations count="2"><dataValidation xmlns:v="urn:sample" v:note="A&amp;B" '
                                'type="date" sqref="c4:c1  B2"><formula1>2</formula1><formula2>5</formula2>'
                                '</dataValidation>' + other + '</dataValidations>', date1904=True)
        path = "/Sheet1/dataValidation[1]"
        previous = self.call("get", "rules.xlsx", path)["node"]["format"]
        self.assertEqual(previous, dict(type="date", operator="between", ref="C1:C4 B2", formula1="2", formula2="5",
                                       allowBlank="false", showError="false", showInput="false",
                                       errorStyle="stop", inCellDropdown="true"))
        result = self.call("set", "rules.xlsx", path, "--formula1", "1904-01-01", "--formula2", "1904-01-10",
                           "--prompt-title", "中文" * 16)["node"]
        self.assertEqual(result["format"], dict(previous, formula1="0", formula2="9", promptTitle="中文" * 16))
        self.assertEqual(self.call("get", "rules.xlsx", path)["node"], result)
        self.assertEqual(self.worksheet("rules.xlsx").find("{*}dataValidations/{*}dataValidation").get("{urn:sample}note"), "A&B")
        with ZipFile(self.home / "rules.xlsx") as package:
            self.assertIn(other.encode(), package.read("xl/worksheets/sheet1.xml"))

    def test_validation_does_not_discard_unknown_content(self):
        unknown = "use.office.spreadsheet_validation_unknown_content"
        path = "/Sheet1/dataValidation[1]"
        for child in ('<formula1 v="1">abc</formula1>', '<formula1>abc</formula1><extLst/>',
                      '<!--note--><formula1>abc</formula1>', '<formula1>A<!--note-->1</formula1>'):
            self.worksheet_fixture('<dataValidations count="1"><dataValidation type="list" sqref="A1">' +
                                    child + '</dataValidation></dataValidations>')
            self.call("set", "rules.xlsx", path, "--prompt", "test", "-o", "out.xlsx", invalid=unknown)
        self.worksheet_fixture('<dataValidations count="1" disablePrompts="1"><dataValidation type="list" sqref="A1">'
                                '<formula1>abc</formula1></dataValidation></dataValidations>')
        self.call("remove", "rules.xlsx", path, invalid=unknown)

    def test_validation_scope_bounds_and_rejected_edits(self):
        base = ["add", "base.xlsx", "/Sheet1", "--type", "data-validation", "--range", "A1:A4"]
        for args, reason in (
                (["--validation-type", "list", "--formula1", 'a"b,c'], "list_invalid"),
                (["--validation-type", "custom", "--formula1", "="], "formula_required"),
                (["--validation-type", "decimal", "--formula1", "1"], "operator_required"),
                (["--validation-type", "list", "--formula1", "1", "--operator", "lt"], "operator_unsupported"),
                (["--validation-type", "list", "--formula1", "1", "--formula2", "2"], "formula2_unsupported"),
                (["--validation-type", "whole", "--formula1", "1", "--operator", "between"], "formula2_required"),
                (["--validation-type", "date", "--formula1", "1900-02-29", "--operator", "eq"], "date_invalid"),
                (["--validation-type", "time", "--formula1", "1:62", "--operator", "eq"], "time_invalid"),
                (["--validation-type", "custom", "--formula1", "1", "--in-cell-dropdown", "false"], "dropdown_unsupported"),
                (["--validation-type", "list", "--formula1", "1", "--error-message", "一" * 226], "text_invalid"),
                (["--validation-type", "list", "--formula1", "1", "--range", "B1:A3"], "overlap"),
                (["--validation-type", "list", "--formula1", "1", "--range", " ".join(f"B{i+1}" for i in range(1024))],
                 "range_invalid")):
            self.call(*base, *args, "-o", "other.xlsx", invalid="use.office.spreadsheet_validation_" + reason)
        conflict = self.call(*base, "--validation-type", "list", "--formula1", "1", "--range", "B4:A3",
                             invalid="use.office.spreadsheet_validation_overlap")
        self.assertEqual(conflict["details"], dict(requested="A3:B4", existing="A1:A4"))
        self.call(*base, "--validation-type", "list", "--formula1", "1", "--range", "XFE1",
                  invalid="use.office.spreadsheet_column_invalid")
        self.call(*base, "--validation-type", "list", "--formula1", "1", "--range", "A1048577",
                  invalid="use.office.spreadsheet_cell_reference_invalid")
        self.call(*base, "--validation-type", "list", invalid=True)
        self.call(*base, "--validation-type", "list", "--formula1", "A,B", "--allow-blank", "0", invalid=True)
        self.call("set", "base.xlsx", "/Sheet1/A1", "--text", "no", "--show-input", "true", invalid=True)
        self.call("add", "base.xlsx", "/Sheet1", "--type", "auto-filter", "--range", "A1:A2", "--range", "C1:C2", invalid=True)

    def test_validation_sparse_read_update_and_order(self):
        self.worksheet_fixture('<conditionalFormatting sqref="B2"/><pageMargins left="1"/>')
        book, path = "rules.xlsx", "/Sheet1/dataValidation[1]"
        self.call("add", book, "/Sheet1", "--type", "data-validation", "--range", "A1:B2", "--validation-type", "list",
                  "--formula1", "=$D$1:$D$3", "--prompt", "多选", "--in-cell-dropdown", "false")
        self.call("set", book, "/Sheet1/A1:B2", "--number", "5", "--merge-cells", "true")
        tags = [child.tag.split("}")[-1] for child in self.worksheet(book)]
        self.assertLess(tags.index("mergeCells"), tags.index("conditionalFormatting"))
        self.assertLess(tags.index("conditionalFormatting"), tags.index("dataValidations"))
        self.assertLess(tags.index("dataValidations"), tags.index("pageMargins"))
        cells = self.call("get", book, "/Sheet1/A1:B2", "--depth", "1")["node"]["children"]
        self.assertEqual([n["format"]["dataValidation"] for n in cells], [path] * 4)
        self.assertEqual(self.call("get", book, path)["node"]["format"]["formula1"], "$D$1:$D$3")
        self.call("set", book, path, "--validation-type", "text-length", "--operator", "not-between",
                  "--formula1", "2", "--formula2", "5", "--prompt", "none")
        self.call("set", book, path, "--operator", "gte", "--formula1", "6", "--validation-type", "decimal")
        fmt = self.call("get", book, path)["node"]["format"]
        self.assertEqual(fmt, dict(type="decimal", operator="greaterThanOrEqual", ref="A1:B2", formula1="6",
                                   showInput="true", showError="true", allowBlank="true", inCellDropdown="true", errorStyle="stop"))
        self.call("set", book, path, "--text", "bad", invalid=True)
        self.call("set", book, path, "--operator", "none", "--validation-type", "custom", "--formula1", "=A1>0")
        self.call("remove", book, path)
        self.assertNotIn("dataValidation", self.call("get", book, "/Sheet1/A1")["node"]["format"])

    def test_range_limits_and_value_types(self):
        path = "/Sheet1/A1:B2"
        self.call("set", "base.xlsx", path, "--number", "bad", invalid="use.office.spreadsheet_number_invalid")
        self.call("set", "base.xlsx", "/Sheet1/A1:A100001", "--border-all", "thin",
                  invalid="use.office.spreadsheet_range_too_large")
        self.call("set", "base.xlsx", path, "--formula", "1+", "--merge-cells", "true",
                  invalid="use.office.spreadsheet_formula_invalid")
        for flag, value, kind in [("--text", "TRUE", "String"), ("--boolean", "false", "Boolean"),
                                  ("--number", "1.25", "Number"), ("--formula", "1+2", "Number")]:
            self.call("set", "base.xlsx", path, flag, value, "--merge-cells", "true")
            children = self.call("get", "base.xlsx", path, "--depth", "1")["node"]["children"]
            self.assertEqual([c["format"]["valueType"] for c in children], [kind]*4)
        self.assertEqual([c["format"]["formula"] for c in children], ["1+2"]*4)

    def test_import_limits_and_empty_input(self):
        args = ("import", "base.xlsx", "/Sheet1", "--stdin", "--format", "csv")
        self.call(*args, stdin=b"original")
        result = self.call(*args, stdin=b"")
        self.assertIs(result["changed"], False)
        self.assertEqual(result["result"], dict(path="/Sheet1", sheet="/Sheet1", startCell="A1",
                         format="csv", rowCount=0, columnCount=0, header=False, changed=False))
        self.assertEqual(self.worksheet("base.xlsx").find(".//{*}t").text, "original")
        (self.home / "bad.xlsx").write_bytes(b"must not change")
        for data, code in [(b"valid\nbad\x01", "cell_invalid"), (("😀" * 16384).encode(), "cell_limit"),
                           (b"," * 999 + b"\n" * 101, "cell_count_limit")]:
            self.call(*args, "--output", "bad.xlsx", stdin=data, invalid="use.office.spreadsheet_import_" + code)
        err = self.call(*args, stdin=b'"a\nb",c\nx,"bad', invalid="use.office.spreadsheet_import_delimited_invalid")
        self.assertEqual(err["details"], {"row": 2, "column": 2})

    def test_non_utf8_quotes_shape_and_source_ambiguity(self):
        base = ("import", "base.xlsx", "/Sheet1")
        for args in [("--file", "data.csv", "--stdin"), ("--file", "data.csv", "--file", "data.csv"),
                     ("--format", "invalid", "--stdin"), ("--stdin", "--stdin"), ("--stdin", "data.csv")]:
            self.call(*base, *args, invalid=True)
        for bad in [b'"unterminated', b'a"b', b'"x"extra']:
            (self.home / "bad.csv").write_bytes(bad)
            error = self.call(*base, "bad.csv", invalid="use.office.spreadsheet_import_delimited_invalid")
            self.assertEqual(error["details"], {"row": 1, "column": 1})
        self.call(*base, "--stdin", stdin=b"\xff\xfe", invalid="use.office.spreadsheet_import_input_invalid")
        self.call(*base, "data.csv", "--start-cell", "XFD2", invalid="use.office.spreadsheet_import_column_limit")
        self.call(*base, "data.csv", "--start-cell", "A1048576", invalid="use.office.spreadsheet_import_row_limit")

    def test_bad_options_do_not_modify_package(self):
        for args in ([], ["--header"], ["--header", "1"], ["--header", "yes"],
                     ["--header", "false", "--header", "true"]):
            flags = ["--key", "A"] if args else []
            self.call("sort", "base.xlsx", "/Sheet1", *flags, *args, invalid=True)
        for key in ("A1", "XFE"):
            self.call("sort", "base.xlsx", "/Sheet1", "--key", key,
                      invalid="use.office.spreadsheet_sort_column_invalid")
        for key in ("A:sideways", ":asc", "AA:", "A:asc:desc"):
            self.call("sort", "base.xlsx", "/Sheet1", "--key", key, invalid=True)
        self.call("sort", "base.xlsx", "/Sheet1", "--key", "A", "--key", "B",
                  invalid="use.office.spreadsheet_sort_column_outside_range")
        for value in ("true", "false", "--header"):
            self.call("import", "base.xlsx", "/Sheet1", "data.csv", "--header", value, invalid=True)
            self.call("import", "base.xlsx", "/Sheet1", "--file", "data.csv", "--header", value, invalid=True)


if __name__ == "__main__":
    unittest.main()
