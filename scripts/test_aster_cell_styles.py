"""Seeded differential walk over real XLSX files using the two native CLI programs."""
import argparse
from collections import Counter
from hashlib import sha256
import json
import os
from pathlib import Path
import random
import subprocess
import tempfile
import time
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from toolchain import ROOT, aster_office_baseline, sha256_file

STYLES = ("none", "thin", "medium", "thick", "double", "dashed", "dotted", "dashDot",
          "dashDotDot", "hair", "mediumDashed", "mediumDashDot", "mediumDashDotDot", "slantDashDot")
SIDES = ("left", "top", "right", "bottom", "diagonal")
FORMATS = ("number", "currency", "percent", "0%", "date", "0.00E+00", "general", "text",
           '0.000 "米 & 件"', '[Green]0;[Red]0;0;@')
FIELDS = ("alignment", "verticalAlignment", "indent", "wrapText", "readingOrder", "textRotation",
          "shrinkToFit", "fill", "numberFormat", "formula", "formulaCached", "valueType")


def options(rng, step):
    def color():
        return rng.choice(("", "#")) + f"{rng.randrange(1 << 24):06x}"

    if step % 17 == 16:
        return rng.choice([["--border-left-color", color()], ["--border-all", "none", "--border-color", color()],
                           ["--border-diagonal", "none", "--border-diagonal-color", color()],
                           ["--border-left", "invalid"], ["--fill", "#12"], ["--number-format", "[Red"]]), True
    pairs = []
    if rng.randrange(2):
        pairs.append(("--border-all", rng.choice(STYLES)))
    for side in rng.sample(SIDES, rng.randrange(1, 6)):
        style = rng.choice(STYLES)
        pairs.append(("--border-" + side, style))
        if style != "none" and rng.randrange(2):
            pairs.append(("--border-" + side + "-color", color()))
    for flag, values in (
        ("border-diagonal-up", ("true", "false")), ("border-diagonal-down", ("false", "true")),
        ("number-format", FORMATS), ("fill", ("none", color(), color())),
        ("align", ("center", "justify", "left", "right")), ("wrap-text", ("true", "false")),
        ("text-rotation", ("0", "45", "180", "255")), ("reading-order", ("context", "ltr", "rtl")),
        ("vertical-align", ("top", "center", "bottom", "justify", "distributed")),
        ("indent", ("0", "2", "255")), ("shrink-to-fit", ("true", "false")),
    ):
        if rng.randrange(4) == 0:
            pairs.append(("--" + flag, rng.choice(values)))
    if step % 3 == 0:
        pairs.append(rng.choice([("--number", str(rng.randrange(100000))), ("--text", f"预算 & <{step}>"),
                                 ("--boolean", rng.choice(("true", "false"))), ("--formula", "1+2")]))
    rng.shuffle(pairs)
    return [v for pair in pairs for v in pair], False


def invoke(binary, *args, reject=False):
    proc = subprocess.run([binary, *args, "--json"], capture_output=True, timeout=30)
    payload = json.loads(proc.stdout or proc.stderr)
    if proc.returncode != int(reject) or payload["ok"] == reject:
        raise ValueError((binary.name, args, proc.returncode, str(payload)[:500]))
    return payload["error"]["code"] if reject else payload["data"]


def projection(node):
    fmt = node["format"]
    return [node["path"], node["text"], {k: v for k, v in fmt.items()
                                        if k in FIELDS or (k.startswith("border") and k != "borderId")}]


def sheet_state(path):
    with ZipFile(path) as archive:
        styles = ET.fromstring(archive.read("xl/styles.xml"))
        sheet = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
    xfs = styles.find("{*}cellXfs")
    borders = styles.find("{*}borders")
    fills = styles.find("{*}fills")
    for group in (xfs, borders, fills):
        if int(group.get("count")) != len(group):
            raise ValueError(("count", group.tag))
    result = {}
    for c in sheet.findall(".//{*}c"):
        addr = c.get("r")
        if addr in result:
            raise ValueError(("duplicate", addr))
        xf = xfs[int(c.get("s", "0"))]
        border = borders[int(xf.get("borderId", "0"))]
        fill = fills[int(xf.get("fillId", "0"))]
        lines = {}
        for side in SIDES:
            line = border.find("{*}" + side)
            if line is not None and line.get("style"):
                color = line.find("{*}color")
                lines[side] = [line.get("style"), None if color is None else color.get("rgb")]
        result[addr] = [border.attrib, lines, [fg.get("rgb") for fg in fill.iterfind(".//{*}fgColor")],
                        c.findtext("{*}f"), c.findtext("{*}v"), c.findtext("{*}is/{*}t")]
    return result


def walk(binary, path, addr, flags, reject):
    before = sha256(path.read_bytes()).digest() if reject else sheet_state(path)
    target = "/Sheet1/" + addr
    receipt = invoke(binary, "set", path, target, *flags, reject=reject)
    if reject:
        if sha256(path.read_bytes()).digest() != before:
            raise ValueError("rejected write changed file")
        return receipt
    node = invoke(binary, "get", path, target)["node"]
    if projection(node) != projection(receipt["node"]):
        raise ValueError(("readback", binary.name, projection(node), projection(receipt["node"])))
    after = sheet_state(path)
    current = after.pop(addr)
    before.pop(addr, None)
    if after != before:
        raise ValueError(("unrelated change", binary.name, addr))
    return receipt["operation"], projection(node), current


def walk_range(binary, path, address, flags):
    target = "/Sheet1/" + address
    before = sheet_state(path)
    receipt = invoke(binary, "set", path, target, *flags)
    check = invoke(binary, "get", path, target, "--depth", "1")["node"]
    nodes = check.pop("children", [])
    if check != receipt["node"]:
        raise ValueError(("range readback", binary.name, check, receipt["node"]))
    after = sheet_state(path)
    touched = {node["path"].split("/")[-1] for node in nodes}
    if {c: v for c, v in before.items() if c not in touched} != {c: v for c, v in after.items() if c not in touched}:
        raise ValueError(("outside range", binary.name, address))
    return receipt["operation"], check, [projection(n) for n in nodes], after


def walk_merges(binary, path, rng):
    # Fixed disjoint ranges allow repeated requests and exact unmerges. Check
    # both conflict directions against a deliberately intersecting rectangle.
    addr, overlap = rng.choice([("A1:C2", "B2:C4"), ("E4:H8", "E7:H9"), ("A12:E15", "B13:B14")])
    target = "/Sheet1/" + addr
    before = sheet_state(path)
    first = invoke(binary, "set", path, target, "--merge-cells", "true")
    again = invoke(binary, "set", path, target, "--merge-cells", "true")
    if again["changed"] or first["node"]["format"]["merge"] != "true":
        raise ValueError(("unstable merge", binary.name, addr))
    digest = sha256(path.read_bytes()).digest()
    for flag, suffix in (("true", "overlap"), ("false", "not_exact")):
        error = invoke(binary, "set", path, "/Sheet1/" + overlap, "--merge-cells", flag, reject=True)
        if error != "use.office.spreadsheet_merge_" + suffix or sha256(path.read_bytes()).digest() != digest:
            raise ValueError(("conflict", binary.name, overlap, error))
    nodes = invoke(binary, "query", path, "mergeCell")["results"]
    if rng.randrange(2):
        invoke(binary, "set", path, target, "--merge-cells", "false")
    if sheet_state(path) != before:
        raise ValueError(("merge changed cell data", binary.name, addr))
    return first["node"], first["changed"], nodes


def run(cli, reference, start, seconds, steps, ranges):
    hashes = [sha256_file(b) for b in (cli, reference)]
    if hashes[0] == hashes[1]:
        raise ValueError("expected two different executables")
    begin = time.monotonic()
    seed = start
    counts = Counter()
    print(json.dumps(dict(candidate=hashes[0], reference=hashes[1], start=start, steps=steps)), flush=True)
    with tempfile.TemporaryDirectory(prefix="KOffice 预算 ") as tmp:
        files = [Path(tmp) / name for name in ("k.xlsx", "a.xlsx")]
        while True:
            rng = random.Random(seed)
            files[0].unlink(missing_ok=True)
            invoke(cli, "create", files[0])
            files[1].write_bytes(files[0].read_bytes())
            for step in range(steps):
                if ranges and step % 13 == 12:
                    state = rng.getstate()
                    try:
                        a = walk_merges(cli, files[0], rng)
                        rng.setstate(state)
                        b = walk_merges(reference, files[1], rng)
                        if a != b:
                            raise ValueError((a, b))
                    except Exception as exc:
                        raise RuntimeError((seed, step, "merge")) from exc
                    counts["merges"] += 1
                    continue
                addr = rng.choice(("A1", "B2", "A1", "C3", "G11", "C3"))
                flags, reject = options(rng, step)
                try:
                    if ranges and step % 4 == 1 and not reject:
                        addr = rng.choice(("B2:C4", "A1:B2", "H12:G11", "A1:A2", "D6:G6"))
                        a, b = [walk_range(binary, path, addr, flags)
                                for binary, path in zip((cli, reference), files)]
                    else:
                        a, b = [walk(binary, path, addr, flags, reject)
                                for binary, path in zip((cli, reference), files)]
                    if a != b:
                        raise ValueError((a, b))
                except Exception as exc:
                    raise RuntimeError((seed, step, addr, flags)) from exc
                counts["rejected" if reject else "ranges" if ":" in addr else "accepted"] += 1
            elapsed = time.monotonic() - begin
            if seed == start or (seed - start + 1) % 25 == 0 or elapsed >= seconds:
                print(json.dumps(dict(seed=seed, seconds=round(elapsed, 2), **counts)), flush=True)
            if elapsed >= seconds:
                break
            seed += 1
    if [sha256_file(b) for b in (cli, reference)] != hashes:
        raise ValueError("executable changed during the run")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice.exe" if os.name == "nt" else "koffice"))
    parser.add_argument("--seed", type=int, default=20261226)
    parser.add_argument("--steps", type=int, default=34)
    parser.add_argument("--seconds", type=int, default=0)
    parser.add_argument("--ranges", action="store_true")
    args = parser.parse_args()
    if not 1 <= args.steps <= 256 or not 0 <= args.seconds <= 86400:
        parser.error("steps must be 1..256 and seconds 0..86400")
    run(args.cli.resolve(strict=True), Path(aster_office_baseline()).resolve(strict=True),
        args.seed, args.seconds, args.steps, args.ranges)
