"""Compare direct and MCP node lookups on isolated Aster Office packages."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from aster_mcp import server
from test_aster_cell_styles import invoke
from test_aster_mutations import op, value
from toolchain import ROOT, aster_office_baseline, sha256_file

COMMON = (
    None, "/", "", "//", "relative", "/./", "/../p", "/a/./b", "/a\\b", "/a\tb", "/\x7f", "/\x85",
    "/" + "a" * 4095, "/" + "a" * 4092 + "中文", "/placeholder[0]", "/placeholder[", "/col[0]", "/col[",
)


def examples():
    yield "docx", [
        op("add-paragraph", parent="/body", text="Hello"),
        op("add-table", parent="/body", rows=1, columns=2),
        op("set-text", path="/body/tbl[1]/tr[1]/tc[1]", text="甲"),
    ], ["/body", "/body/p[1]", "/body/p[1]/r[1]", "/body/tbl[1]/tr[1]/tc[1]", "/body/p[",
        "/body/p[0]", "/body/p[1]/", "/body/p[1]/r[2]", "/body/tbl[0]", "/name[0]"]
    yield "xlsx", [
        value("A1", "text", "甲"), value("B2", "number", "8"),
        op("add-spreadsheet-table", sheet="/Sheet1", table=dict(
            name="Orders", range="D1:E3", columns=[dict(name="Name"), dict(name="Price")])),
        op("add-named-range", namedRange=dict(name="Revenue", ref="Sheet1!$A$1")),
        op("add-named-range", namedRange=dict(name="Revenue", ref="Sheet1!$B$2", scope="Sheet1")),
        op("add-worksheet", name="价格 明细"), op("add-worksheet", name="Name"),
    ], ["/Sheet1", "/Sheet1/", "/sheet1/a1", "/Sheet1/row[1]", "/Sheet1/row[01]", "/Name", "/Sheet1/A1:b02", "/Sheet1/B2:A1",
        "/Sheet1/col[1]", "/Sheet1/col[001]", "/Sheet1/col[a]", "/Sheet1/col[0]", "/Sheet1/col[",
        "/Sheet1/col[]", "/Sheet1/col[XFE]", "/Sheet1/col[16385]", "/Sheet1/sort", "/Sheet1/:",
        "/Sheet1/A1:", "/Sheet1/A1:B", "/Sheet1/A1:B2:C3", "/Sheet1/A1:XFE1", "/Sheet1/A1:B1048577",
        "/Sheet1/A1:$B$2", "/absent/A1:", "/Sheet1/table[1]", "/Sheet1/table[0]", "/价格 明细",
        "/name[0]", "/namedrange[", "/namedrange[1]", "/namedrange[Revenue]",
        "/namedrange[@name=Revenue][@scope=Sheet1]", "/namedrange[Unknown]"]
    yield "pptx", [
        op("add-slide", parent="/", title="Plan"),
        op("add-table", parent="/slide[1]", rows=1, columns=2),
        op("set-text", path="/slide[1]/table[1]/tr[1]/tc[1]", text="Q3"),
    ], ["/slide[1]", "/slide[1]/placeholder[title]", "/slide[1]/placeholder[1]",
        "/slide[1]/placeholder[0]", "/slide[1]/placeholder[+0]", "/slide[1]/placeholder[000]",
        "/slide[1]/placeholder[title", "/slide[1]/placeholder[-1]", "/slide[1]/placeholder[bogus]",
        "/slide[2]/placeholder[0]", "/slide[1]/table[1]/tr[1]/tc[1]", "/slide[1]/table[1]/col[",
        "/slide[1]/table[1]/col[A]", "/slide[1]/table[1]/col[0]", "/slide[1]/table[1]/col[01]",
        "/slide[1]/table[1]/col[+1]", "/slide[1]/table[1]/col[2]", "/slide[1]/table[1]/col[3]"]


def direct(binary, source, path):
    args = [] if path is None else [path]
    proc = subprocess.run([binary, "get", source, *args, "--json"], capture_output=True, timeout=30)
    payload = json.loads(proc.stdout)
    if proc.returncode != int(not payload["ok"]):
        raise AssertionError((binary.name, path, proc.returncode))
    return payload["data" if payload["ok"] else "error"]


def projected(payload):
    if "code" in payload:
        return payload["code"], payload.get("details", {})
    node = payload["node"]
    return node["path"], node["type"]


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def check(label, actual, expected):
        if actual != expected:
            raise AssertionError((label, str(actual)[:320], str(expected)[:320]))
        totals["checks"] += 1

    with TemporaryDirectory(prefix="K 路径 ") as directory:
        root = Path(directory)
        for ext, actions, paths in examples():
            blank = root / f"blank.{ext}"
            source = root / f"source.{ext}"
            plan = root / f"{ext}.json"
            plan.write_text(json.dumps(dict(schemaVersion=1, mutations=actions)), encoding="utf-8")
            invoke(aster, "create", blank)
            invoke(aster, "batch", blank, "--input", plan, "--output", source)
            before = source.read_bytes()
            with server(aster, root) as a_tool, server(k, root) as k_tool:
                for tool in (a_tool, k_tool):
                    opened = tool("open", file=str(source), session="paths", readOnly=True)
                    check("session", opened.get("session"), "paths")
                for path in (*COMMON, *paths):
                    args = dict(session="paths") if path is None else dict(path=path, session="paths")
                    label = ext, str(path)[:80]
                    expected = projected(direct(aster, source, path))
                    check(("cli", label), projected(direct(k, source, path)), expected)
                    check(("aster mcp", label), projected(a_tool("get", **args)), expected)
                    check(("koffice mcp", label), projected(k_tool("get", **args)), expected)
                    totals["paths"] += 1
                if ext == "xlsx":
                    # Established KOffice behavior for an unmaterialized, valid address.
                    address = "/Sheet1/C10"
                    check("empty CLI", projected(direct(k, source, address)), (address, "cell"))
                    check("empty MCP", projected(k_tool("get", path=address, session="paths")), (address, "cell"))
            check("read only", source.read_bytes(), before)
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
