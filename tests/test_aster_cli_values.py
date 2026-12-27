"""Compare Boolean XLSX writes and worksheet positioning in disposable books."""
from hashlib import sha256
import json
import os
from pathlib import Path
import posixpath
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from gate_ga import parse, require
from test_aster_cli_native import Probe, REL, same, sheets, snapshot
from toolchain import aster_office_baseline, sha256_file

SAMPLE_OPTIONS = {"copy-sheet": ["--position", "--output"], "set": ["--boolean", "--bool", "--output"]}
USAGE = "use.cli.invalid_usage"


def boolean_node(sheet, address, value):
    return dict(path=f"/{sheet}/{address}", tag="cell", type="cell", text=value, childCount=0,
                format=dict(column=address[0], row=address[1:], valueType="Boolean",
                            empty="false", valuePresent="true"))


def cell_types(path):
    with ZipFile(path) as book:
        rels = ET.fromstring(book.read("xl/_rels/workbook.xml.rels"))
        targets = {r.get("Id"): posixpath.join("xl", r.get("Target")).lstrip("/") for r in rels}
        root = ET.fromstring(book.read("xl/workbook.xml"))
        items = root.findall("./{*}sheets/{*}sheet")
        require(len({s.get("sheetId") for s in items}) == len(items), "duplicate sheet ID")
        cells = {}
        for sheet in items:
            part = targets[sheet.attrib[f"{{{REL}}}id"]]
            xml = ET.fromstring(book.read(part))
            rows = xml.findall("./{*}sheetData/{*}row")
            ids = [int(row.get("r")) for row in rows]
            require(sorted(set(ids)) == ids, "duplicate or out-of-order workbook row")
            cells[sheet.get("name")] = {
                node.get("r"): node.get("t") for row in rows for node in row.findall("./{*}c")}
        return cells


class Values(Probe):
    def mutation(self, cmd, args, dest, expected):
        row = self.run(cmd, *args, dest=dest)
        label = f"{cmd}.{self.calls[cmd]}"
        data = (self.root / dest).read_bytes()
        self.check(label + ".revision", row.pop("revision") == dict(archiveBytes=len(data),
                   sha256=sha256(data).hexdigest()), True)
        row.pop("outputPath")  # Probe already compared the resolved path with dest.
        self.check(label + ".response", row, dict(expected, changed=True, kind="spreadsheet",
                                                  inPlace=dest == args[0]))

    def rejected(self, cmd, args, code):
        before = snapshot(self.root)
        proc = subprocess.run([self.binary, cmd, *args, "--json"], cwd=self.root, env=self.env, timeout=30,
                              stdin=subprocess.DEVNULL, capture_output=True)
        payload = parse(proc.stdout)
        self.calls[cmd] += 1
        label = f"{cmd}.{self.calls[cmd]}"
        self.check(label + ".refused", [proc.returncode, payload["schemaVersion"], payload["ok"],
                                         payload["error"]["code"]], [1, 1, False, code])
        self.check(label + ".no-write", before == snapshot(self.root), True)

    def boolean(self, source, sheet, ref, flag, value, dest=None):
        path = f"/{sheet}/{ref}"
        node = boolean_node(sheet, ref, value.lower())
        args = [source, path, flag, value]
        if dest:
            args += ["--output", dest]
        self.mutation("set", args, dest or source, dict(operation="set-cell-value", path=path, node=node))
        reopened = self.run("get", dest or source, path)
        self.check(f"reopened.{self.calls['get']}", reopened, dict(node=node))

    def copy(self, source, sheet, name, position=None, dest=None):
        args = [source, "/" + sheet, name]
        if position is not None:
            args += ["--position", str(position)]
        if dest:
            args += ["--output", dest]
        self.mutation("copy-sheet", args, dest or source,
                      {"operation": "copy-sheet", "from": "/" + sheet, "path": "/" + name, "position": position})

    def observe(self):
        source, typed, copied = "seed.xlsx", "typed.xlsx", "copy.xlsx"
        self.run("create", source, dest=source)
        self.boolean(source, "Sheet1", "B2", "--boolean", "TrUe", typed)
        self.boolean(typed, "Sheet1", "B2", "--bool", "false")
        self.boolean(typed, "Sheet1", "A2", "--bool", "TRUE")
        self.boolean(typed, "Sheet1", "B1", "--boolean", "False")
        base = {"A2": "1", "B2": "0", "B1": "0"}
        self.check("ordered.row-insertion", sheets(self.root / typed), [["Sheet1", base, {}]])

        self.copy(typed, "Sheet1", "一月", 1, copied)
        self.check("insert.first", sheets(self.root / copied), [[s, base, {}] for s in ["一月", "Sheet1"]])
        self.boolean(copied, "一月", "B2", "--boolean", "true")
        self.copy(copied, "一月", "February")  # default is immediately after source
        self.copy(copied, "Sheet1", "Last", 4)
        self.copy(copied, "February", "Middle", 2)
        clone = dict(base, B2="1")
        self.check("sheet.relationships", sheets(self.root / copied),
                   [[name, clone if i < 3 else base, {}]
                    for i, name in enumerate(["一月", "Middle", "February", "Sheet1", "Last"])])
        self.check("typed.boolean", cell_types(self.root / copied),
                   {name: dict.fromkeys(base, "b") for name in ("一月", "Middle", "February", "Sheet1", "Last")})
        self.check("seed.preserved", sheets(self.root / typed), [["Sheet1", base, {}]])

        for value in (["--boolean", "1"], ["--bool", "yes"], ["--bool", "true", "--boolean", "false"],
                      ["--boolean", "true", "--number", "1"], ["--text", "false", "--bool", "false"],
                      ["--boolean"]):
            self.rejected("set", [typed, "/Sheet1/A2", *value], USAGE)
        self.rejected("set", [typed, "/Missing/A2", "--boolean", "true", "--output", copied],
                      "use.office.node_not_found")
        self.rejected("set", [typed, "/Sheet1/Z0", "--bool", "false"],
                      "use.office.spreadsheet_cell_reference_invalid")
        for option in (["0"], ["-1"], ["abc"], ["2", "--position", "1"], []):
            self.rejected("copy-sheet", [typed, "/Sheet1", "Invalid", "--position", *option], USAGE)
        self.rejected("copy-sheet", [typed, "/Sheet1", "X", "--position", "3", "--output", copied],
                      "use.office.spreadsheet_sheet_position_invalid")
        self.rejected("copy-sheet", [typed, "/Sheet1", "sheet1"], "use.office.spreadsheet_sheet_exists")
        self.rejected("copy-sheet", [typed, "/Absent", "X"], "use.office.node_not_found")
        for cmd, flags in SAMPLE_OPTIONS.items():
            require({"--json", *flags} <= self.flags[cmd], f"unexercised option in {cmd}")
        return dict(calls=dict(self.calls), assertions=self.checks)


def exercise(cli, aster=None):
    binaries = [Path(aster or aster_office_baseline()).resolve(strict=True), Path(cli).resolve(strict=True)]
    hashes = [sha256_file(path) for path in binaries]
    require(len(set(hashes)) == 2, "comparison requires independent reference")
    observed = []
    for binary in binaries:
        with tempfile.TemporaryDirectory(prefix="KOffice CLI values ") as temp:
            observed.append(Values(binary, Path(temp).resolve()).observe())
    same(observed[0], observed[1], "CLI Boolean and sheet copy")
    require(hashes == [sha256_file(path) for path in binaries], "CLI changed during comparison")
    return dict(scope="partial", reference_sha256=hashes[0], cli_sha256=hashes[1],
                sample_options=SAMPLE_OPTIONS, **observed[1])


if __name__ == "__main__":
    default = ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli")
    print(json.dumps(exercise(os.environ.get("KOFFICE_CLI", default)), ensure_ascii=False, sort_keys=True))
