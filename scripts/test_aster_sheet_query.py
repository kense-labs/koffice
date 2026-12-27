"""Compare complete workbook nodes, document-order selectors and nested annotations."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from test_aster_annotations import small_png
from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file


def exercise(cli, reference):
    binaries = (reference.resolve(strict=True), cli.resolve(strict=True))
    hashes = [sha256_file(binary) for binary in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    with TemporaryDirectory(prefix="查询 Sheet ") as folder:
        path = Path(folder) / "多张 表.xlsx"
        image = Path(folder) / "标 记.png"
        image.write_bytes(small_png())

        def call(binary, action, *args):
            totals["commands"] += 1
            return invoke(binary, action, path, *args)

        def compare(action, *args, empty=False):
            expected, actual = [call(binary, action, *args) for binary in binaries]
            if expected != actual:
                left, right = (json.dumps(item, ensure_ascii=False, sort_keys=True) for item in (expected, actual))
                offset = next((i for i, pair in enumerate(zip(left, right)) if pair[0] != pair[1]), 0)
                raise ValueError((action, args, left[max(0, offset-140):offset+320], right[max(0, offset-140):offset+320]))
            if action == "query" and bool(expected["matches"]) == empty:
                raise ValueError(("Unexpected number of matches in fixture", args, expected["matches"]))
            totals[action] += 1

        call(reference, "create")
        call(reference, "set", "/Sheet1/B2", "--number", "32")
        call(reference, "set", "/Sheet1/C2", "--formula", "B2+1")
        call(reference, "add", "/Sheet1", "--type", "table", "--name", "Orders", "--range", "A1:B3",
             "--table-column", "Item", "--table-column", "Amount")
        call(reference, "add", "/Sheet1", "--type", "data-validation", "--range", "C1:C9",
             "--validation-type", "list", "--formula1", '"Open,Closed"')
        call(reference, "add", "/Sheet1", "--type", "conditional-format", "--range", "B1:B7",
             "--rule-type", "formula", "--formula", "B1>0", "--fill", "FF0000")
        call(reference, "add", "/Sheet1/A1", "--type", "picture", "--input", image, "--name", "Star", "--alt", "示例")
        call(reference, "add", "/Sheet1/A1", "--type", "hyperlink", "--url", "https://example.org")
        for address in ("F8", "A1"):
            call(reference, "add", "/Sheet1/" + address, "--type", "comment", "--author", "Li", "--text", "Hello " + address)
        call(reference, "add", "/", "--type", "worksheet", "--name", "数据")
        call(reference, "set", "/数据/A2", "--text", "Label 2")
        call(reference, "add", "/数据/A2", "--type", "picture", "--input", image, "--name", "Star 2", "--alt", "Second")
        call(reference, "add", "/", "--type", "named-range", "--name", "Revenue", "--ref", "Sheet1!A1:B3")
        original = path.read_bytes()
        for depth in ("0", "1", "2", "3", "4", "5"):
            compare("get", "/", "--depth", depth)
        for target in ("/Sheet1", "/Sheet1/row[1]", "/Sheet1/A1", "/Sheet1/A1/comment", "/Sheet1/F8/comment",
                       "/Sheet1/A1:B2", "/Sheet1/col[a]", "/Sheet1/col[2]", "/Sheet1/col[Z]", "/Sheet1/table[1]",
                       "/Sheet1/table[1]/column[2]", "/Sheet1/picture[1]", "/数据", "/数据/picture[1]"):
            compare("get", target, "--depth", "3")
        for selector in (
            "workbook", "worksheet", "workbook > sheet", "sheet:contains(Item)", "sheet[sheetId=1] > row",
            "row", "row[2]", "worksheet > row", "workbook > worksheet > row", "row > cell", "cell",
            "cell:contains(32)", "cell[valueType=number]", "cell[formula]", "cell[empty]", "cell[empty=false]",
            "cell[value>4 and not(empty)]", "cell[column=B]", "A", "B", "数据!cell", "/Sheet1/cell",
            "Sheet1!row", "Sheet1!cell,数据!cell", "cell,row", "cell,row,cell", "row[1] > cell > hyperlink",
            "comment", "note-comment", "comment[author=Li]", "cell > comment", "sheet > comment",
            "Sheet1!comment", "comment:contains(Hello)", "table", "tbl", "table:contains(Orders)",
            "table[1]", "worksheet > table", "table[1] > autofilter", "picture", "pic", "image", "img",
            "worksheet > picture", "Sheet1!picture", "/数据/picture", "picture[alt=示例]", "picture[1]",
            "picture[anchorCell=A1]", "sheet > validation", "data-validation[type=list]", "sheet > conditionalFormatting",
            "namedRange", "cell,hyperlink,comment,picture,table,row,sheet,workbook",
        ):
            compare("query", selector)
        for selector in ("sheet > cell", "cell[1]", "worksheet[1]", "column", "table[1] > column", "数据!comment"):
            compare("query", selector, empty=True)
        if path.read_bytes() != original:
            raise ValueError("Query or get modified the file")
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
