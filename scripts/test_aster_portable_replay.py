"""Replay KOffice Word and conditional-format edits across writers and older local files."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from test_aster_cell_styles import invoke
from test_aster_replay import parts
from toolchain import ROOT, aster_office_baseline, sha256_file


def cases():
    paragraph = ["/body", "--type", "paragraph", "--text"]
    yield "docx", [
        ("add", *paragraph, "校对初稿"),
        ("add", *paragraph, "新条款 & Q1"),
        ("set", "/body/p[1]", "--text", "修改稿"),
    ]
    rule = ["/Sheet1", "--type", "conditional-format", "--rule-type", "cell-is",
            "--operator", "greater-than", "--formula1", "100", "--fill", "FFE5BA", "--range"]
    yield "xlsx", [
        ("add", *rule, "B2:B8"),
        ("add", *rule, "D2:D8"),
        ("set", "/Sheet1/cf[1]", "--formula1", "102"),
    ]


def legacy_parts(reference, count):
    # Older writers always emitted xml:space and used type-first conditional rules.
    files = parts(reference)
    if reference.suffix == ".docx":
        name = "word/document.xml"
        expected = [(b"<w:t>", b'<w:t xml:space="preserve">', count)]
    else:
        name = "xl/worksheets/sheet1.xml"
        expected = [(f'<cfRule dxfId="0" operator="greaterThan" priority="{n}" type="cellIs">'.encode(),
                     f'<cfRule type="cellIs" priority="{n}" dxfId="0" operator="greaterThan">'.encode(), 1)
                    for n in range(1, count + 1)]
    for modern, old, occurrences in expected:
        if files[name].count(modern) != occurrences:
            raise AssertionError((reference, name, modern))
        files[name] = files[name].replace(modern, old)
    return files


def exercise(cli, reference):
    k, aster = [p.resolve(strict=True) for p in (cli, reference)]
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def call(binary, *args, **kwargs):
        totals["koffice" if binary == k else "aster"] += 1
        return invoke(binary, *args, **kwargs)

    with TemporaryDirectory(prefix="portable 回放 ") as tmp:
        root = Path(tmp)
        for ext, edits in cases():
            blank, model, fresh, old = [root / f"{label}.{ext}" for label in ("blank", "model", "new", "old")]
            call(k, "create", blank)
            seed = blank.read_bytes()
            model.write_bytes(seed)
            fresh.write_bytes(seed)
            for stage, (command, *args) in enumerate(edits):
                call(aster, command, model, *args)
                call(k, command, fresh, *args)
                legacy = legacy_parts(model, min(stage + 1, 2))
                if stage == 0:
                    with ZipFile(old, "w") as archive:
                        for name, content in legacy.items():
                            archive.writestr(name, content)
                else:
                    call(k, command, old, *args)
                for source, expected in ((fresh, parts(model)), (old, legacy)):
                    if parts(source) != expected:
                        raise AssertionError((source.name, stage, "unexpected OOXML after edit"))
                    original = source.read_bytes()
                    plan = root / f"{source.name}-{stage}.json"
                    call(k, "dump", source, "/", "--output", plan)
                    for reader in ([k, aster] if source == fresh else [k]):
                        dest = root / f"{plan.name}-{'local' if reader == k else 'shared'}.{ext}"
                        call(reader, "batch", blank, "--input", plan, "--output", dest)
                        if parts(dest) != expected:
                            raise AssertionError((source.name, stage, reader, "replay drift"))
                        totals["roundtrips"] += 1
                        totals["parts"] += len(expected)
                    forged = dict(json.loads(plan.read_bytes()), resultSha256="0" * 64)
                    bad = root / "tampered.json"
                    bad.write_text(json.dumps(forged), encoding="utf-8")
                    output = root / f"refused.{ext}"
                    code = call(k, "batch", blank, "--input", bad, "--output", output, reject=True)
                    if code != "use.office.replay_result_mismatch" or output.exists():
                        raise AssertionError((code, output))
                    if blank.read_bytes() != seed or source.read_bytes() != original:
                        raise AssertionError((source.name, stage, "input overwritten"))
                    totals["rejected"] += 1
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
