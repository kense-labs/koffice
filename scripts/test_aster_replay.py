"""Round-trip native replay artifacts, including the original KOffice v1 encodings."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from test_aster_cell_styles import invoke
from test_aster_mutations import examples, op, value
from toolchain import ROOT, aster_office_baseline, sha256_file


SHEET = "/Sheet1"
PAGE = op("add-slide", parent="/", title="")
TABLE = op("add-table", parent="/body", rows=2, columns=2)
CELL = op("set-text", path="/body/tbl[1]/tr[1]/tc[2]", text="条款 & 数量")
GRID = op("add-table", parent="/slide[1]", rows=1, columns=2)
PRICE = value("A1", "number", "42")
DATE = op("set-cell-format", path=SHEET + "/A1", format={"numberFormat": "yyyy-mm-dd"})
WIDTH = op("set-table-column-width", path="/slide[1]/table[1]/col[2]", widthEmu=1999000)
LOCAL = op("add-named-range", namedRange=dict(
    name="Total", ref="'Q 王''s'!$A$1", scope="Q 王's", comment="Clients' \"甲\"&", volatile=True))
LEGACY = ("docx-table", "xlsx-calculated", "xlsx-named", "pptx-title", "pptx-ops-width", "pptx-ops-pages")


def scenarios():
    for ext in ("docx", "xlsx", "pptx"):
        yield ext + "-blank", ext, []
    yield "word-table", "docx", [TABLE, CELL]
    yield "word-first-table", "docx", [op("remove", path="/body/p[1]"), TABLE]
    yield "slides", "pptx", [PAGE, PAGE]
    yield "slide-table", "pptx", [PAGE, GRID]
    for name, ext, steps, _ in examples():
        if name in ("import", "table", "filters"):
            yield name, ext, steps
    yield "sheets", "xlsx", [op("add-worksheet", name="Budget"), op("add-worksheet", name="数据"),
                              value("A1", "text", "甲方 & 乙方")]
    yield "date-import", "xlsx", [op("import-spreadsheet-delimited", sheet=SHEET, **{
        "import": dict(format="csv", content="date,qty\n2023-10-11,4\n2024-02-29,1\n", startCell="A1", header=True)})]
    yield "date-merge", "xlsx", [PRICE, DATE, op("merge-cells", path=SHEET + "/A2:C2")]
    yield "date-types", "xlsx", [
        PRICE, value("B1", "text", "hi"), value("C1", "boolean", True), DATE,
        dict(DATE, path=SHEET + "/B1"), dict(DATE, path=SHEET + "/C1")]
    yield "local-name", "xlsx", [op("rename-worksheet", path=SHEET, name="Q 王's"), LOCAL]
    yield "calculated", "xlsx", [PRICE, value("B1", "formula", "A1*2"), op("recalculate-spreadsheet-formulas")]
    yield "freeze", "xlsx", [PRICE, op("set-spreadsheet-frozen-pane", sheet=SHEET,
                                      pane=dict(frozenRows=1, frozenColumns=2, topLeftCell="C2"))]
    yield "sort", "xlsx", [PRICE, value("A2", "number", "10"), op("sort-spreadsheet-range",
                           path=SHEET + "/A1:A2", sort=dict(header=False, keys=[dict(column="A", direction="ascending")]))]


def parts(path):
    with ZipFile(path) as archive:
        if len(archive.namelist()) != len(set(archive.namelist())):
            raise AssertionError(f"Duplicate package part in {path}")
        return {name: archive.read(name) for name in archive.namelist() if not name.endswith("/")}


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    counts = Counter()

    def call(binary, *args, reject=False):
        counts["koffice" if binary == k else "aster"] += 1
        return invoke(binary, *args, reject=reject)

    def same(label, actual, expected):
        if actual != expected:
            raise AssertionError((label, str(actual)[:600], str(expected)[:600]))
        counts["checks"] += 1

    def compare(source, replay):
        left, right = parts(source), parts(replay)
        same(source.name, sorted(left), sorted(right))
        for name in left:
            same((source.name, name), left[name], right[name])
            counts["parts"] += 1
        counts["roundtrips"] += 1

    with TemporaryDirectory(prefix="KOffice 回放 ") as work:
        folder = Path(work)
        seeds = {}
        originals = {}
        for ext in ("docx", "xlsx", "pptx"):
            for program, label in ((aster, "reference"), (k, "local")):
                seed = folder / f"{label}.{ext}"
                call(program, "create", seed)
                seeds[program, ext] = seed
                originals[seed] = seed.read_bytes()

        def generate(binary, seed, name, steps):
            if not steps:
                return seed
            output = folder / (name + seed.suffix)
            plan = folder / (name + ".plan.json")
            plan.write_text(json.dumps({"schemaVersion": 1, "mutations": steps}), encoding="utf-8")
            call(binary, "batch", seed, "--input", plan, "--output", output)
            return output

        def dump(program, source, name):
            dest = folder / (name + ".json")
            before = source.read_bytes()
            result = call(program, "dump", source, "/", "--output", dest)
            same(dest.name, dest.stat().st_size, result["bytes"])
            same(source.name, source.read_bytes(), before)
            return dest

        def replay(program, seed, artifact, source, name):
            restored = folder / (name + seed.suffix)
            call(program, "batch", seed, "--input", artifact, "--output", restored)
            compare(source, restored)

        for name, ext, steps in scenarios():
            seed = seeds[aster, ext]
            source = generate(aster, seed, name, steps)
            original = dump(aster, source, name + "-ref")
            actual = dump(k, source, name + "-k")
            same(name, json.loads(actual.read_bytes()), json.loads(original.read_bytes()))
            replay(k, seed, original, source, name + "-ref-to-k")
            replay(aster, seed, actual, source, name + "-k-to-ref")
            counts["shared"] += 1

            # The KOffice Word template has no initial empty paragraph.
            if name != "word-first-table":
                local = seeds[k, ext]
                made = generate(k, local, name + "-local", steps)
                journal = dump(k, made, name + "-local")
                replay(k, local, journal, made, name + "-roundtrip")

        # KOffice can reconstruct some shapes and text runs for which the Aster
        # dumper has no representation. Its batch reader still accepts these edits.
        for name, ext, steps in (
            ("paragraph", "docx", [op("add-paragraph", parent="/body", text="Agreement")]),
            ("heading", "pptx", [dict(PAGE, title="Notes")]),
            ("mixed", "pptx", [dict(PAGE, title="Budget"), GRID, WIDTH,
                               op("set-text", path="/slide[1]/table[1]/tr[1]/tc[2]", text="季度"),
                               op("add-shape", parent="/slide[1]", text="Body"), PAGE]),
        ):
            for writer, label in ((aster, "aster"), (k, "k")):
                case = name + "-" + label
                seed = seeds[writer, ext]
                source = generate(writer, seed, case, steps)
                artifact = dump(k, source, case)
                replay(k, seed, artifact, source, case + "-replay")
                if writer == aster:
                    replay(aster, seed, artifact, source, case + "-replay-ref")

        for label in LEGACY:
            ext = label.split("-")[0]
            seed = seeds[k, ext]
            artifact = ROOT / "tests" / "fixtures" / "replay-v1" / (label + ".json")
            restored = folder / ("legacy-" + label + "." + ext)
            call(k, "batch", seed, "--input", artifact, "--output", restored)
            current = dump(k, restored, "legacy-" + label)
            same(label, json.loads(current.read_bytes()), json.loads(artifact.read_bytes()))
            counts["legacy"] += 1

        def refuse(seed, artifact, error):
            output = folder / ("failed" + seed.suffix)
            same(error, call(k, "batch", seed, "--input", artifact, "--output", output, reject=True),
                 "use.office." + error)
            same(output.name, output.exists(), False)
            counts["rejected"] += 1

        for ext in ("docx", "xlsx", "pptx"):
            native = folder / f"{ext}-blank-ref.json"
            refuse(seeds[k, ext], native, "replay_base_mismatch")
            payload = json.loads(native.read_bytes())
            payload["resultSha256"] = "0" * 64
            invalid = folder / f"invalid-{ext}.json"
            invalid.write_text(json.dumps(payload), encoding="utf-8")
            refuse(seeds[aster, ext], invalid, "replay_result_mismatch")
        for label in LEGACY:
            artifact = ROOT / "tests" / "fixtures" / "replay-v1" / (label + ".json")
            payload = json.loads(artifact.read_bytes())
            payload["resultSha256"] = "f" * 64
            stale = folder / f"stale-{label}.json"
            stale.write_text(json.dumps(payload), encoding="utf-8")
            refuse(seeds[k, label.split("-")[0]], stale, "replay_result_mismatch")
        for seed in originals:
            same(seed.name, seed.read_bytes(), originals[seed])
        extra = folder / "extra.xlsx"
        extra.write_bytes(seeds[aster, "xlsx"].read_bytes())
        with ZipFile(extra, "a") as package:
            package.writestr("customXml/item1.xml", b"<data/>")
        rejected = folder / "extra.json"
        same(extra.name, call(k, "dump", extra, "--output", rejected, reject=True), "use.office.dump_unsupported")
        same(rejected.name, rejected.exists(), False)
        counts["rejected"] += 1
    return dict(hashes=hashes, **counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
