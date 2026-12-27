"""Exercise real table/filter edits and cross-reader semantics from reproducible seeds."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import random
from tempfile import TemporaryDirectory
import time
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file


def filters(rng, width, include_values):
    criteria = [dict(type="contains", value="季度 & 零售"), dict(type="greater-than", value=str(rng.randrange(100))),
                dict(type="between", lower="5", upper="25"), dict(type="blanks"), dict(type="non-blanks"),
                dict(type="dynamic", kind=rng.choice(("today", "last-month", "next-week", "above-average"))),
                dict(type="top-percent", percent=rng.randrange(1, 101)), dict(type="bottom", count=rng.randrange(1, 80))]
    if include_values:
        criteria.append(dict(type="values", values=["进行中", "A & B", '2" 目标'], includeBlanks=rng.choice((True, False))))
    args = []
    for col in rng.sample(range(width), rng.randint(1, width)):
        args.extend(["--filter", json.dumps(dict(column=col, criteria=rng.choice(criteria)), ensure_ascii=False)])
    return args


def lifecycle(rng):
    width = rng.randrange(2, 8)
    end = rng.randrange(7, 80)
    cols = [f"产品 {i} & 金额" for i in range(width)]
    family, last = rng.choice((("light", 21), ("medium", 28), ("dark", 11)))
    options = ["--name", "Inventory", "--range", f"A1:{chr(64+width)}{end}",
               "--totals-row", rng.choice(("true", "false")), "--style", f"{family}:{rng.randint(1, last)}"]
    for name in cols:
        options.extend(["--table-column", name])
    tab = "/Sheet1/table[1]"
    sheet = "/Sheet1/autofilter"
    yield "add", "/Sheet1", ["--type", "table", *options, *filters(rng, width, False)]
    yield "set", tab, ["--name", "Updated", "--display-name", "Prices", "--range", f"B2:{chr(65+width)}{end+1}",
                       "--show-last-column", "true", "--show-row-stripes", "false"]
    yield "set", tab, ["--clear-filters", "--style", "none"]
    yield "set", tab, ["--table-style", "medium:3", "--show-column-stripes", "true", *filters(rng, width, True)]
    yield "remove", tab, []
    yield "add", "/Sheet1", ["--type", "auto-filter", "--range", f"A1:{chr(64+width)}{end}", *filters(rng, width, True)]
    yield "set", sheet, ["--range", f"B1:{chr(65+width)}{end+1}"]
    yield "set", sheet, filters(rng, width, True)
    yield "set", sheet, ["--clear-filters"]
    yield "remove", sheet, []


def inspect(path, selectors, node):
    with ZipFile(path) as archive:
        entries = archive.namelist()
        if len(entries) != len(set(entries)):
            raise ValueError("duplicate ZIP entries")
        sheet = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
        parts = sheet.findall("{*}tableParts/{*}tablePart")
        if len(parts) != len(selectors["table"]):
            raise ValueError("tableParts and query count disagree")
        if not parts:
            if any(name.startswith("xl/tables/") for name in entries):
                raise ValueError("unreferenced table after remove")
            return
        rels = ET.fromstring(archive.read("xl/worksheets/_rels/sheet1.xml.rels"))
        rid = parts[0].get("{http://schemas.openxmlformats.org/officeDocument/2006/relationships}id")
        link = next(r for r in rels if r.get("Id") == rid)
        if not link.get("Type").endswith("/table") or link.get("Target") not in ("../tables/table1.xml", "/xl/tables/table1.xml"):
            raise ValueError(("wrong table relationship", link.attrib))
        table = ET.fromstring(archive.read("xl/tables/table1.xml"))
        fmt = selectors["table"][0]["format"]
        if any(table.get(key) != fmt[key] for key in ("name", "ref", "displayName")):
            raise ValueError(("table metadata differs", table.attrib, fmt))
        names = [col.get("name") for col in table.findall("{*}tableColumns/{*}tableColumn")]
        if names != [item["text"] for item in node["children"] if item["type"] == "table-column"]:
            raise ValueError(("table column mismatch", names, node["children"]))


def step(writer, reader, path, action):
    command, target, args = action
    receipt = invoke(writer, command, path, target, *args)
    selectors = {}
    for selector in ("table", "column", "autofilter", "filtercolumn", "filtervalue"):
        data = invoke(reader, "query", path, selector)
        if data["matches"] != len(data["results"]):
            raise ValueError(("unexpected truncation", selector))
        selectors[selector] = data["results"]
    node = None
    if command != "remove":
        node = invoke(reader, "get", path, receipt["path"], "--depth", "4")["node"]
        if node["format"] != receipt["node"]["format"]:
            raise ValueError(("receipt differs from readback", node, receipt["node"]))
    inspect(path, selectors, node)
    return dict(operation=receipt["operation"], path=receipt["path"], node=node, **selectors)


def run(cli, start, count):
    binaries = [cli.resolve(strict=True), Path(aster_office_baseline()).resolve(strict=True)]
    hashes = [sha256_file(b) for b in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("expected different executables")
    print(json.dumps(dict(start=start, hashes=hashes)), flush=True)
    begin = time.monotonic()
    totals = Counter()
    with TemporaryDirectory(prefix="KOffice 表格筛选 ") as root:
        paths = [Path(root)/name for name in ("candidate.xlsx", "reference.xlsx")]
        for i in range(count):
            seed = start + i
            paths[0].unlink(missing_ok=True)
            invoke(binaries[seed % 2], "create", paths[0])
            paths[1].write_bytes(paths[0].read_bytes())
            for n, action in enumerate(lifecycle(random.Random(seed))):
                try:
                    left, right = (step(binaries[j], binaries[1-j], paths[j], action) for j in range(2))
                    for key in left:
                        if left[key] != right[key]:
                            raise ValueError((key, left[key], right[key]))
                except Exception as error:
                    raise RuntimeError((seed, n, action)) from error
                totals[action[0]] += 1
            if i == 0 or (i+1) % 25 == 0 or i+1 == count:
                print(json.dumps(dict(cycles=i+1, seconds=round(time.monotonic()-begin, 2), **totals)), flush=True)
    if [sha256_file(b) for b in binaries] != hashes:
        raise ValueError("binary changed while testing")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice.exe" if os.name == "nt" else "koffice"))
    parser.add_argument("--seed", type=int, default=20261227)
    parser.add_argument("--count", type=int, default=1)
    args = parser.parse_args()
    if not 1 <= args.count <= 10000:
        parser.error("count must be 1..10000")
    run(args.cli, args.seed, args.count)
