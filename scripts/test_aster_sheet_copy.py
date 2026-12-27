"""Cross-read worksheet copies and prove isolation after editing both owners."""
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
from toolchain import ROOT, aster_office_baseline, sha256_file


def read(path):
    with ZipFile(path) as package:
        return {key: package.read(key) for key in package.namelist()}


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

    def call(program, *args):
        result = invoke(program, *args)
        totals["commands"] += 1
        return result

    def check_links(parts):
        overrides = ET.fromstring(parts["[Content_Types].xml"]).findall("{*}Override")
        for entry in overrides:
            check(entry.get("PartName").lstrip("/") in parts, True)
        for key, data in parts.items():
            if key.endswith((".xml", ".rels", ".vml")):
                ET.fromstring(data)
            if not key.endswith(".rels"):
                continue
            ids = set()
            for rel in ET.fromstring(data).findall("{*}Relationship"):
                check(rel.get("Id") in ids, False)
                ids.add(rel.get("Id"))
                if rel.get("TargetMode") == "External":
                    continue
                directory = posixpath.dirname(posixpath.dirname(key))
                target = posixpath.normpath(posixpath.join(directory, rel.get("Target"))).lstrip("/")
                check(target in parts, True)

    with TemporaryDirectory(prefix="KOffice 工作表 ") as folder:
        root = Path(folder)
        png = root / "小 图.png"
        png.write_bytes(small_png())
        original = root / "Source.xlsx"
        call(cli, "create", original)
        call(cli, "add", original, "/Sheet1", "--type", "table", "--name", "Sales", "--range", "B2:C5",
             "--table-column", "Label", "--table-column", "Price")
        call(cli, "add", original, "/Sheet1/A2", "--type", "hyperlink", "--url", "https://example.org", "--text", "home")
        call(cli, "add", original, "/Sheet1/B2", "--type", "comment", "--author", "Li", "--text", "Review")
        call(cli, "add", original, "/Sheet1/F6", "--type", "picture", "--input", png, "--alt", "Bird")
        call(cli, "add", original, "/Sheet1", "--type", "named-range", "--name", "Revenue",
             "--refers-to", "A1:B2", "--scope", "Sheet1")
        call(cli, "set", original, "/Sheet1/D3", "--formula", "Sheet1!C3+1")
        base = read(original)
        immutable = {k: v for k, v in base.items()
                     if k not in ("xl/workbook.xml", "xl/_rels/workbook.xml.rels", "[Content_Types].xml")}
        for i, writer in enumerate(binaries):
            file = root / f"副本 {i}.xlsx"
            call(writer, "copy", original, "/Sheet1", "--name", "Q Bob's", "--index", "0", "--output", file)
            parts = read(file)
            check(read(original) == base, True)
            check_links(parts)
            check(parts.keys() - base.keys(), {
                "xl/worksheets/sheet2.xml", "xl/worksheets/_rels/sheet2.xml.rels",
                "xl/tables/table2.xml", "xl/comments1.xml", "xl/drawings/vmlDrawing1.vml",
                "xl/drawings/drawing2.xml", "xl/drawings/_rels/drawing2.xml.rels", "xl/media/image2.png",
            })
            check(parts["xl/media/image2.png"], png.read_bytes())
            check(ET.fromstring(parts["xl/tables/table2.xml"]).get("displayName"), "Sales_Copy")
            check(ET.fromstring(parts["xl/worksheets/sheet2.xml"]).find(".//{*}f").text, "'Q Bob''s'!C3+1")
            names = ET.fromstring(parts["xl/workbook.xml"]).findall(".//{*}definedName")
            check([(n.get("localSheetId"), n.text) for n in names], [("1", "'Sheet1'!A1:B2"), ("0", "'Q Bob''s'!A1:B2")])
            targets = {"comment": "/Q Bob's/B2/comment", "picture": "/Q Bob's/picture[1]",
                       "table": "/Q Bob's/table[1]", "hyperlink": "/Q Bob's/A2/hyperlink",
                       "namedrange": "/namedrange[@name=Revenue][@scope=Q%20Bob%27s]"}
            for reader in binaries:
                check(call(reader, "validate", file)["valid"], True)
                for kind, path in targets.items():
                    nodes = call(reader, "query", file, kind)["results"]
                    check(len(nodes), 2)
                    check(path in [node["path"] for node in nodes], True)
            call(cli, "set", file, targets["comment"], "--author", "Bo", "--text", "Changed")
            call(cli, "set", file, targets["table"], "--name", "NewSales")
            call(cli, "set", file, targets["hyperlink"], "--url", "https://example.org/new")
            call(cli, "set", file, targets["namedrange"], "--ref", "A1:B5")
            changed = read(file)
            for key, expected in immutable.items():
                check(changed[key] == expected, True)
            for path in targets.values():
                call(cli, "remove", file, path)
            after = read(file)
            check_links(after)
            for key, expected in immutable.items():
                check(after[key] == expected, True)
            for reader in binaries:
                check(call(reader, "validate", file)["valid"], True)
                for kind in targets:
                    check(call(reader, "query", file, kind)["matches"], 1)
            totals["lifecycles"] += 1
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
