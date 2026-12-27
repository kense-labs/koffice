"""Compare Word query and get across headers, footers, nested tables and comments."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file

TABLE = "/body/tbl[1]"
CELL = TABLE + "/tr[1]/tc[1]"
HEADER = "/header[1]"
FOOTER = "/footer[1]"
COMMENT = "/comments/comment[1]"


def fill_stories(file):
    with ZipFile(file) as archive:
        parts = {name: archive.read(name) for name in archive.namelist()}
    for kind in ("header", "footer"):
        key = f"word/{kind}1.xml"
        text = f'<w:p><w:r><w:rPr><w:b/></w:rPr><w:t>{kind} 甲</w:t></w:r></w:p>'
        table = ('<w:tbl><w:tr><w:tc><w:p><w:r><w:t>Left</w:t></w:r></w:p></w:tc>'
                 '<w:tc><w:tcPr><w:gridSpan w:val="2"/></w:tcPr>'
                 '<w:p><w:r><w:t>Right</w:t></w:r></w:p></w:tc></w:tr></w:tbl>')
        if parts[key].count(b"<w:p/>") != 1:
            raise ValueError(f"Unexpected empty {kind} layout")
        parts[key] = parts[key].replace(b"<w:p/>", (text + table).encode("utf-8"))
    with ZipFile(file, "w") as archive:
        for key, data in parts.items():
            archive.writestr(key, data)


def exercise(cli, reference):
    binaries = (reference.resolve(strict=True), cli.resolve(strict=True))
    hashes = [sha256_file(binary) for binary in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    with TemporaryDirectory(prefix="查询 Word ") as folder:
        file = Path(folder) / "页眉 表格.docx"

        def call(binary, action, *args):
            totals["commands"] += 1
            return invoke(binary, action, file, *args)

        def compare(action, *args):
            expected, actual = [call(binary, action, *args) for binary in binaries]
            if expected != actual:
                raise ValueError((action, args, str(expected)[:700], str(actual)[:700]))
            if action == "query" and not expected["matches"]:
                raise ValueError(("Selector did not exercise any nodes", args))
            totals[action] += 1

        call(reference, "create")
        for selector in ("p,run", "body >", "p,", "document > body > p", "p,p"):
            compare("query", selector)
        call(reference, "add", "/body", "--type", "paragraph", "--text", "Body 甲")
        call(reference, "add", "/body", "--type", "table", "--rows", "2", "--columns", "2")
        call(reference, "add", CELL, "--type", "table", "--columns", "1")
        call(reference, "set", CELL + "/tbl[1]/tr[1]/tc[1]", "--text", "Nested 甲")
        for kind in ("header", "footer", "header"):
            call(reference, "add-part", "/", "--type", kind)
        for parent, author in (("/body/p[1]", "Alice"), (CELL + "/p[1]", "Bob")):
            call(reference, "add", parent, "--type", "comment", "--author", author, "--text", "Please check")
        fill_stories(file)
        original = file.read_bytes()

        for depth in ("0", "1", "2", "4"):
            compare("get", "/", "--depth", depth)
        for path in ("/body", HEADER, FOOTER, "/header[2]", COMMENT, "/comments/comment[2]",
                     CELL + "/tbl[1]", CELL + "/tbl[1]/tr[1]/tc[1]"):
            compare("get", path, "--depth", "2")
        for story in (HEADER, FOOTER):
            for suffix in ("/tbl[1]", "/tbl[1]/tr[1]", "/tbl[1]/tr[1]/tc[2]", "/tbl[1]/tr[1]/tc[2]/p[1]"):
                compare("get", story + suffix, "--depth", "2")
        for selector in (
            "p,run", "p,paragraph,run,r", "body >", "p,", "body > p, header > p, footer > p",
            "document > body > table > row > cell > p", "header:contains(Left) > tbl > tr > tc > p > r",
            "tc[column=2 and columnSpan=2] > p", "tc[column=2 or columnSpan=2] > paragraph:contains(right)",
            "header > p > run:has(bold)", "run[bold and not(italic)]", "p:contains(甲),run[bold],comment",
            "p[last()]", "tr[last()] > tc[last()]", "header[last()]", "header[1] > p:contains(header) > run",
            "document > comment:has(author)", "body,comment,header,footer", "document > body:contains(Body)",
            "document", "body", "document > body", "header", "footer", "header[2]", "header:contains(甲)",
            "header[part=word/header1.xml]", "header > p", "footer > p", "header > table", "footer > tbl",
            "header > tbl > tr > tc", "header[1] > table > row > cell[column=2]", "body > paragraph",
            "/body/p", "/header[1]/p", "p", "paragraph", "p[1]", "p:contains(nested)", "tbl", "table",
            "tc > tbl", "tr", "row", "tc", "cell", "tc[columnSpan=2]", "tc > p", "tr > tc > paragraph",
            "run", "r", "header > p > r", "footer > p > run[bold]", "p > run:contains(甲)",
            "comment", "note-comment", "document > comment", "comment[1]", "comment[author=Bob]",
            "comment[anchoredTo]", "comment:contains(CHECK)", 'comment[author=Alice]:contains("Please check")',
        ):
            compare("query", selector)
        if file.read_bytes() != original:
            raise ValueError("Query or get modified the file")
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
