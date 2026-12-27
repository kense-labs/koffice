"""Cross-read sheet renames, references and name rejection with two native CLIs."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET

from test_aster_cell_styles import invoke
from test_aster_sheet_copy import read
from toolchain import ROOT, aster_office_baseline, sha256_file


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

    def call(program, *args, reject=False):
        result = invoke(program, *args, reject=reject)
        totals["commands"] += 1
        return result

    with TemporaryDirectory(prefix="KOffice 表名 ") as folder:
        root = Path(folder)
        original = root / "源表.xlsx"
        call(cli, "create", original)
        call(cli, "copy", original, "/Sheet1", "--name", "Other")
        call(cli, "add", original, "/Sheet1", "--type", "named-range", "--name", "Revenue",
             "--refers-to", "A1:B2", "--scope", "Sheet1")
        call(cli, "set", original, "/Sheet1/B4", "--formula", "Sheet1!B2+1")
        call(cli, "set", original, "/Other/B4", "--formula", """'Sheet1'!B2+LEN("Sheet1!B2")""")
        before = original.read_bytes()
        for name in ("Q Bob's", "Revenue", "History", "Sheet1", "表" * 31):
            projections = []
            for i, writer in enumerate(binaries):
                output = root / f"结果 {i}.xlsx"
                output.unlink(missing_ok=True)
                data = call(writer, "rename-sheet", original, "/Sheet1", name, "--output", output)
                check((data["operation"], data["from"], data["path"], data["kind"], data["inPlace"]),
                      ("rename-sheet", "/Sheet1", "/" + name, "spreadsheet", False))
                check(data["changed"], name != "Sheet1")
                if name == "Sheet1" and writer == cli:
                    check(output.read_bytes() == before, True)
                    check(data["revision"]["sha256"], sha256_file(output))
                for reader in binaries:
                    check(call(reader, "validate", output)["valid"], True)
                parts = read(output)
                workbook = ET.fromstring(parts["xl/workbook.xml"])
                check([s.get("name") for s in workbook.findall(".//{*}sheet")], [name, "Other"])
                expression = workbook.find(".//{*}definedName")
                check((expression.get("name"), expression.get("localSheetId")), ("Revenue", "0"))
                formulas = [ET.fromstring(parts[f"xl/worksheets/sheet{n}.xml"]).findtext(".//{*}f")
                            for n in (1, 2)]
                check(formulas[1].endswith('+LEN("Sheet1!B2")'), True)
                projections.append([expression.text, *formulas])
            check(projections[0], projections[1])
            totals["pairs"] += 1
        for name in ("OTHER", "sheet1", "'Bad", "Bad'", "Bad:", "表" * 32):
            errors = []
            for writer in binaries:
                errors.append(call(writer, "rename-sheet", original, "/Sheet1", name, reject=True))
                check(original.read_bytes() == before, True)
            check(errors[0], errors[1])
            totals["pairs"] += 1
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
