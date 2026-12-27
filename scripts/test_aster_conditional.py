"""Seeded, cross-reader checks of SpreadsheetML conditional formatting in two real CLIs."""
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

CLASSIC = ("cell-is", "formula", "contains-text", "not-contains-text", "begins-with", "ends-with",
           "top", "bottom", "above-average", "below-average", "duplicate-values", "unique-values",
           "contains-blanks", "not-contains-blanks", "contains-errors", "not-contains-errors", "time-period")
VISUAL = ("data-bar", "icon-set", "color-scale")
OPERATORS = ("between", "not-between", "eq", "ne", "lt", "lte", "gt", "gte")
PERIODS = ("yesterday", "today", "tomorrow", "last-7-days", "this-week", "last-week", "next-week",
           "this-month", "last-month", "next-month")
ICONS = ("3Arrows", "3ArrowsGray", "3Flags", "3TrafficLights1", "3TrafficLights2", "3Signs",
         "3Symbols", "3Symbols2", "4Arrows", "4ArrowsGray", "4RedToBlack", "4Rating", "4TrafficLights",
         "5Arrows", "5ArrowsGray", "5Rating", "5Quarters")


def options(rng, kind):
    def flag():
        return rng.choice(("true", "false"))

    def color():
        return rng.choice(("", "#")) + f"{rng.randrange(1 << 24):06x}"

    pairs = [(rng.choice(("--rule-type", "--cf-type")), kind), ("--stop-if-true", flag())]
    if kind in CLASSIC:
        pairs.append((rng.choice(("--fill", "--fill-color")), color()))
        if rng.randrange(2):
            pairs.extend([("--text-color", color()), ("--bold", flag())])
    if kind == "cell-is":
        op = rng.choice(OPERATORS)
        pairs.extend([("--operator", op), ("--formula1", str(rng.randrange(1, 10)))])
        if op.endswith("between"):
            pairs.append(("--formula2", str(rng.randrange(11, 99))))
    elif kind == "formula":
        pairs.append((rng.choice(("--formula", "--formula1")), f"AND(A2<{rng.randrange(50, 100)},A2>10)"))
    elif kind in ("contains-text", "not-contains-text", "begins-with", "ends-with"):
        pairs.append(("--text", rng.choice(("已审核", "A & B", '1" x 2"', "A<B", "计划 📋"))))
    elif kind in ("top", "bottom"):
        pairs.extend([("--rank", str(rng.randrange(1, 101))), ("--percent", flag())])
    elif kind in ("above-average", "below-average"):
        pairs.extend([("--equal-average", flag()), (rng.choice(("--std-dev", "--standard-deviations")), str(rng.randrange(4)))])
    elif kind == "time-period":
        pairs.append(("--period", rng.choice(PERIODS)))
    elif kind == "data-bar":
        pairs.extend([(rng.choice(("--color", "--bar-color")), color()), ("--show-value", flag()),
                      ("--min", rng.choice(("min", "number:-10", "percent:10"))),
                      ("--max", rng.choice(("max", "percentile:90", "formula:MAX(D2:D10)"))),
                      ("--min-length", str(rng.randrange(25))), ("--max-length", str(rng.randrange(75, 101)))])
    elif kind == "color-scale":
        pairs.extend([("--min-color", color()), ("--max-color", color())])
        if rng.randrange(2):
            pairs.extend([("--mid-color", color()), ("--midpoint", f"percentile:{rng.randrange(1, 100)}")])
    elif kind == "icon-set":
        icons = rng.choice(ICONS)
        pairs.extend([(rng.choice(("--icons", "--icon-set")), icons), ("--reverse", flag()), ("--show-value", flag())])
    rng.shuffle(pairs)
    if kind == "icon-set" and rng.randrange(2):
        for level in sorted(rng.sample(range(100), int(icons[0]))):
            pairs.append(("--threshold", f"percent:{level}"))
    return [item for pair in pairs for item in pair]


def xml_tree(element):
    return element.tag, element.attrib, (element.text or "").strip(), [xml_tree(child) for child in element]


def inspect(file, nodes):
    with ZipFile(file) as z:
        sheet = ET.fromstring(z.read("xl/worksheets/sheet1.xml"))
        styles = ET.fromstring(z.read("xl/styles.xml")) if "xl/styles.xml" in z.namelist() else None
        formats = styles.findall("{*}dxfs/{*}dxf") if styles is not None else []
    entries = []
    for group in sheet.findall("{*}conditionalFormatting"):
        for rule in group.findall("{*}cfRule"):
            fmt = nodes[len(entries)]["format"]
            if (group.get("sqref"), rule.get("type"), rule.get("priority"), rule.get("dxfId")) != (
                    fmt["ref"], fmt["type"], fmt["priority"], fmt.get("dxfId")):
                raise ValueError(("record and readback differ", rule.attrib, fmt))
            dxf = xml_tree(formats[int(fmt["dxfId"])]) if "dxfId" in fmt else None
            entries.append((group.get("sqref"), xml_tree(rule), dxf))
    if len(entries) != len(nodes):
        raise ValueError("rule count mismatch")
    return entries


def observe(writer, reader, file, action, count):
    cmd, path, args = action
    receipt = invoke(writer, cmd, file, path, *args)
    result = invoke(reader, "query", file, "conditionalFormatting")
    nodes = result["results"]
    if result["matches"] != count or len(nodes) != count:
        raise ValueError(("unexpected collection size", count, result["matches"]))
    if cmd != "remove":
        readback = invoke(reader, "get", file, receipt["path"])["node"]
        if receipt["node"] != readback or readback not in nodes:
            raise ValueError(("readback", receipt["node"], readback))
    return receipt["operation"], receipt["path"], nodes, inspect(file, nodes)


def exercise(seed, paths, binaries, totals):
    rng = random.Random(seed)
    paths[0].unlink(missing_ok=True)
    invoke(binaries[seed % 2], "create", paths[0])
    paths[1].write_bytes(paths[0].read_bytes())
    kinds = [*VISUAL, *rng.sample(CLASSIC, 5)]
    rng.shuffle(kinds)
    actions = []
    for i, kind in enumerate(kinds):
        col = chr(ord("A") + i)
        args = ["--type", "conditional-format", "--range", f"{col}20:{col}2", *options(rng, kind)]
        if i % 2:
            args.extend(["--sqref", f"{col}30"])
        actions.append(("add", "/Sheet1", args))
    for i, kind in enumerate(kinds[1:] + kinds[:1], 1):
        actions.append(("set", f"/Sheet1/cf[{i}]", options(rng, kind)))
    for i in range(len(kinds), 0, -1):
        actions.append(("remove", f"/Sheet1/cf[{rng.randint(1, i)}]", []))
    count = 0
    for step, action in enumerate(actions):
        count += {"add": 1, "set": 0, "remove": -1}[action[0]]
        try:
            left, right = (observe(binaries[i], binaries[1-i], paths[i], action, count) for i in range(2))
            if left != right:
                for a, b in zip(left, right):
                    if a != b:
                        raise ValueError(("cross-writer difference", a, b))
        except Exception as error:
            raise RuntimeError((seed, step, action)) from error
        totals[action[0]] += 1


def run(cli, seed, seconds):
    binaries = [cli.resolve(strict=True), Path(aster_office_baseline()).resolve(strict=True)]
    hashes = [sha256_file(binary) for binary in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("expected two different executables")
    print(json.dumps(dict(start=seed, hashes=hashes)), flush=True)
    begin = time.monotonic()
    totals = Counter()
    with TemporaryDirectory(prefix="KOffice 条件格式 ") as tmp:
        paths = [Path(tmp) / name for name in ("candidate.xlsx", "reference.xlsx")]
        iteration = 0
        while True:
            exercise(seed + iteration, paths, binaries, totals)
            iteration += 1
            elapsed = time.monotonic() - begin
            if iteration == 1 or iteration % 25 == 0 or elapsed >= seconds:
                print(json.dumps(dict(cycles=iteration, seconds=round(elapsed, 2), **totals)), flush=True)
            if elapsed >= seconds:
                break
    if [sha256_file(binary) for binary in binaries] != hashes:
        raise ValueError("an executable changed during the run")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice.exe" if os.name == "nt" else "koffice"))
    parser.add_argument("--seed", type=int, default=20261227)
    parser.add_argument("--seconds", type=int, default=0)
    args = parser.parse_args()
    if not 0 <= args.seconds <= 86400:
        parser.error("seconds must be 0..86400")
    run(args.cli, args.seed, args.seconds)
