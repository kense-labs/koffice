"""Cross-replay cached and deferred XLSX array formulas with both native CLIs."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from test_aster_cell_styles import invoke
from test_aster_formulas import RECALCULATE, cell
from toolchain import ROOT, aster_office_baseline, sha256_file

SHEET = "xl/worksheets/sheet1.xml"
UNSUPPORTED = "use.office.dump_unsupported"
# Source operations in row order. Spill children must never become input values.
CASES = {
    "seq": [cell("A1", "SEQUENCE(2,2)"), RECALCULATE],
    "dependent": [cell("A1", 4), cell("B1", "A1/2"), cell("C1", "SEQUENCE(2,2,1,1)"), RECALCULATE],
    "scalar": [cell("A1", "SEQUENCE(1)"), RECALCULATE],
    "blocked": [cell("A1", "SEQUENCE(2,2)"), dict(operation="set-cell-value", path="/Sheet1/B2",
                value=dict(type="text", value="occupied")), RECALCULATE],
    "text": [cell("A1", "TRANSPOSE(D1:D3)"), *[
        dict(operation="set-cell-value", path=f"/Sheet1/D{i}", value=dict(type="text", value=v))
        for i, v in enumerate("abc", 1)], RECALCULATE],
    "mixed": [cell("A1", "TRANSPOSE(D1:D3)"), cell("D1", "TRUE"), cell("D3", "1/0"), RECALCULATE],
    "array": [cell("A1", "B1:B3*C1:C3"), cell("B1", 1), cell("C1", 10), cell("B2", 2),
              cell("C2", 20), cell("B3", 3), cell("C3", 30), RECALCULATE],
    "uncached": [cell("A1", "SEQUENCE(2,2)")],
    "unknown": [cell("A1", "ZZZ()")],
}

# Edit one original XML fragment so even a noncanonical attribute order is observable.
INVALID = {
    "stale": ("<v>1</v>", "<v>77</v>"),
    "stalechild": ("<v>2</v>", "<v>99</v>"),
    "missingchild": ('<c r="B1"><v>2</v></c>', ""),
    "stylechild": ('r="B1"', 'r="B1" s="1"'),
    "childformula": ("<v>2</v>", "<f>1+1</f><v>2</v>"),
    "overlap": ("<v>2</v>", '<f ref="B1:B2" t="array">SEQUENCE(2)</f><v>2</v>'),
    "nocache": ("<v>1</v>", ""),
    "noref": ('<f ref="A1:B2"', "<f"),
    "notype": (' t="array"', ""),
    "normal": (' ref="A1:B2" t="array"', ' t="normal"'),
    "wrongkind": (' t="array"', ' t="shared"'),
    "swapped": (' ref="A1:B2" t="array"', ' t="array" ref="A1:B2"'),
    "other": ('<f ref="A1:B2"', '<f ref="C1:D2"'),
    "badref": ('<f ref="A1:B2"', '<f ref="xyz"'),
    "shortref": ('<f ref="A1:B2"', '<f ref="A1:B1"'),
    "bigref": ('<f ref="A1:B2"', '<f ref="A1:XFD1048576"'),
}


def parts(path):
    with ZipFile(path) as z:
        return {name: z.read(name) for name in z.namelist() if not name.endswith("/")}


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def call(binary, *args, reject=False):
        totals["koffice" if binary == k else "aster"] += 1
        return invoke(binary, *args, reject=reject)

    def check(label, actual, expected):
        if actual != expected:
            raise AssertionError((label, str(actual)[:500], str(expected)[:500]))
        totals["checks"] += 1

    with TemporaryDirectory(prefix="K 数组回放 ") as directory:
        root = Path(directory)
        blank = root / "blank.xlsx"
        call(aster, "create", blank)

        def generate(binary, source, ops):
            plan = source.with_suffix(".plan.json")
            plan.write_text(json.dumps(dict(schemaVersion=1, mutations=ops)), encoding="utf-8")
            call(binary, "batch", blank, "--input", plan, "--output", source)

        for label, ops in CASES.items():
            artifacts = []
            for tag, writer, reader in (("aster", aster, k), ("k", k, aster)):
                source = root / f"{label}-{tag}.xlsx"
                generate(writer, source, ops)
                before = source.read_bytes()
                dest = source.with_suffix(".json")
                call(reader, "dump", source, "/", "--output", dest)
                payload = json.loads(dest.read_text(encoding="utf-8"))
                check(source.name, payload["mutations"], ops)
                artifacts.append(payload)
                replay = root / f"{label}-{tag}-replayed.xlsx"
                call(writer, "batch", blank, "--input", dest, "--output", replay)
                check(replay.name, parts(replay), parts(source))
                check(source.name, source.read_bytes(), before)
            check(label, artifacts[0], artifacts[1])

        def reject(source, code=UNSUPPORTED, scope="/"):
            before = source.read_bytes()
            for binary in (aster, k):
                dest = source.with_suffix(".rejected.json")
                error = call(binary, "dump", source, scope, "--output", dest, reject=True)
                check(source.name, error, code)
                check(dest.name, dest.exists(), False)
                check(source.name, source.read_bytes(), before)

        empty = root / "empty.xlsx"
        generate(aster, empty, [RECALCULATE])
        reject(empty)
        seq = root / "seq-aster.xlsx"
        reject(seq, "use.office.dump_scope_unsupported", "/Sheet1")
        original = parts(seq)
        for label, (old, new) in INVALID.items():
            file = root / f"{label}.xlsx"
            check(label, original[SHEET].count(old.encode()), 1)
            with ZipFile(file, "w") as z:
                for name, data in original.items():
                    z.writestr(name, data.replace(old.encode(), new.encode()) if name == SHEET else data)
            reject(file, "use.office.spreadsheet_style_invalid" if label == "stylechild" else UNSUPPORTED)
    return dict(hashes=hashes, roundtrips=2 * len(CASES), rejected=len(INVALID) + 2, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
