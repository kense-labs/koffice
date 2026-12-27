"""Cross-replay native spreadsheet rules and compare every uncompressed OPC part."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import random
from tempfile import TemporaryDirectory

from test_aster_cell_styles import invoke
import test_aster_conditional as cf
from test_aster_sheet_copy import read
import test_aster_validation as dv
from toolchain import ROOT, aster_office_baseline, sha256_file


def cases():
    rng = random.Random(126)
    for i, kind in enumerate(dv.TYPES):
        col = chr(i + 65)
        yield kind, ["--type", "data-validation", "--range", f"{col}2:{col}9", "--sqref", f"{col}11",
                     *dv.options(rng, kind, i + 1)]
    for i, kind in enumerate(cf.CLASSIC + cf.VISUAL):
        col = chr(i + 65)
        yield kind, ["--type", "conditional-format", "--range", f"{col}2:{col}9", "--sqref", f"{col}11",
                     *cf.options(rng, kind)]
    yield "quoted-text", ["--type", "conditional-format", "--range", "D2", "--rule-type", "contains-text",
                          "--text", "O'Brien & <\">", "--bold", "true"]
    yield "quoted-formula", ["--type", "data-validation", "--range", "Z2", "--validation-type", "custom",
                             "--formula1", "=LEN('Sheet1'!A1)", "--prompt", "O'Brien"]
    yield "between", ["--type", "data-validation", "--range", "Y2:Y3", "--validation-type", "decimal",
                      "--operator", "between", "--formula1", "1.75", "--formula2", "10.5"]
    yield "dropdown", ["--type", "data-validation", "--range", "X2", "--validation-type", "list",
                       "--formula1", "red,blue", "--in-cell-dropdown", "false"]
    yield "between-cf", ["--type", "conditional-format", "--range", "D4:D5", "--rule-type", "cell-is",
                         "--operator", "not-between", "--formula1", "1", "--formula2", "100", "--bold", "true"]
    yield "threshold", ["--type", "conditional-format", "--range", "F3", "--rule-type", "data-bar",
                        "--color", "112233", "--max", "formula:MAX('Sheet1'!A1:A4)"]


def exercise(cli, reference):
    aster, koffice = [p.resolve(strict=True) for p in (reference, cli)]
    hashes = [sha256_file(p) for p in (aster, koffice)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def call(program, *args):
        totals["commands"] += 1
        return invoke(program, *args)

    def check(condition, label):
        if not condition:
            raise ValueError(label)
        totals["checks"] += 1

    def compare(source, result):
        expected = read(source)
        actual = read(result)
        check(actual.keys() == expected.keys(), (source.name, result.name, expected.keys() ^ actual.keys()))
        for name, data in expected.items():
            check(actual[name] == data, (source.name, result.name, name))
            totals["parts"] += 1

    with TemporaryDirectory(prefix="KOffice 规则重放 ") as folder:
        root = Path(folder)
        base = root / "空白.xlsx"
        call(aster, "create", base)
        original = base.read_bytes()
        combined = root / "混合.xlsx"
        combined.write_bytes(original)

        def replay(file):
            before = file.read_bytes()
            expected = call(aster, "dump", file, "/")["artifact"]
            actual = call(koffice, "dump", file, "/")["artifact"]
            check(actual == expected, (file.name, actual, expected))
            for i, (writer, artifact) in enumerate(((koffice, expected), (aster, actual))):
                plan = root / f"{file.stem}-{i}.json"
                dest = root / f"{file.stem}-{i}.xlsx"
                plan.write_text(json.dumps(artifact, ensure_ascii=False), encoding="utf-8")
                call(writer, "batch", base, "--input", plan, "--output", dest)
                compare(file, dest)
            check(file.read_bytes() == before and base.read_bytes() == original, file.name)
            totals["cases"] += 1

        for kind, flags in cases():
            model = root / f"{kind}.xlsx"
            direct = root / f"{kind}-direct.xlsx"
            call(aster, "add", base, "/Sheet1", *flags, "--output", model)
            call(koffice, "add", base, "/Sheet1", *flags, "--output", direct)
            compare(model, direct)
            call(aster, "add", combined, "/Sheet1", *flags)
            replay(model)
        replay(combined)
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
