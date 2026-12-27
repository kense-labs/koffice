"""Edit identical PPTX packages and cross-read each table with the other native CLI."""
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

PAGE = "/slide[1]"
TABLE = PAGE + "/table[1]"
PART = "ppt/slides/slide1.xml"


def lifecycle(rng):
    rows, cols = rng.randint(1, 5), rng.randint(2, 13)
    col = TABLE + "/col"
    first, second = rng.sample(range(1, cols+1), 2)
    a, b = f"{col}[{first}]", f"{col}[{second}]"
    row = f"{TABLE}/tr[{rng.randint(1, rows)}]"
    text = rng.choice(("A & B", "中文 <X>", "Total \"Q1\"", "𝄞", "A\nB", "123"))
    yield "add", PAGE, "--type", "table", "--rows", str(rows), "--columns", str(cols)
    yield "set", f"{row}/tc[{first}]", "--text", text
    yield "set", a, "--width-emu", str(rng.randint(1, 6000000))
    yield "add", TABLE, "--type", "row", "--columns", str(cols)
    yield "add", TABLE, "--type", "column", "--index", str(rng.randint(0, cols)), "--text", text
    yield "move", a, rng.choice(("--before", "--after")), b
    yield "copy", b, "--index", str(rng.randint(0, cols+1))
    yield "swap", a, b
    yield "set", f"{row}/tc[{first}]", "--text", "确认✓"
    yield "remove", a
    yield "remove", row
    yield "remove", TABLE


def parts(path):
    with ZipFile(path) as package:
        return {item: package.read(item) for item in package.namelist() if item != PART}


def readback(binary, path):
    with ZipFile(path) as package:
        page = ET.fromstring(package.read(PART))
    frames = page.findall(".//{*}graphicFrame")
    if not frames:
        return None
    if len(frames) != 1:
        raise ValueError("expected exactly one frame")
    frame = frames[0]
    grid = frame.find(".//{*}tbl")
    rows = grid.findall("{*}tr")
    widths = [int(c.attrib["w"]) for c in grid.findall("{*}tblGrid/{*}gridCol")]
    height = sum(int(r.attrib["h"]) for r in rows)
    ext = frame.find("{*}xfrm/{*}ext").attrib
    if (int(ext["cx"]), int(ext["cy"])) != (sum(widths), height):
        raise ValueError("frame dimensions disagree with grid")
    if any(len(r.findall("{*}tc")) != len(widths) for r in rows):
        raise ValueError("non-rectangular result")
    node = invoke(binary, "get", path, TABLE, "--depth", "3")["node"]
    return dict(frame=ET.tostring(frame), node=node)


def run(cli, seed, count):
    binaries = [cli.resolve(), aster_office_baseline()]
    hashes = [sha256_file(b) for b in binaries]
    print(json.dumps(dict(start=seed, hashes=hashes)), flush=True)
    begin = time.monotonic()
    totals = Counter()
    with TemporaryDirectory(prefix="KOffice 演示表格 ") as root:
        paths = [Path(root)/name for name in ("candidate.pptx", "reference.pptx")]
        for i in range(count):
            creator = binaries[(seed+i) % 2]
            paths[0].unlink(missing_ok=True)
            invoke(creator, "create", paths[0])
            invoke(creator, "add", paths[0], "/", "--type", "slide", "--text", "季度")
            paths[1].write_bytes(paths[0].read_bytes())
            unchanged = parts(paths[0])
            for action in lifecycle(random.Random(seed+i)):
                states = []
                for j, path in enumerate(paths):
                    result = invoke(binaries[j], action[0], path, *action[1:])
                    if parts(path) != unchanged:
                        raise ValueError((seed+i, action, "unrelated package parts changed"))
                    state = readback(binaries[1-j], path)
                    if (state is None) != (action == ("remove", TABLE)):
                        raise ValueError((seed+i, action, "unexpected frame count"))
                    states.append(dict(operation=result["operation"], path=result["path"], state=state))
                if states[0] != states[1]:
                    for key in ("operation", "path", "frame", "node"):
                        a, b = (s[key] if key in s else s["state"][key] for s in states)
                        if a != b:
                            raise ValueError((seed+i, action, key, str(a)[:600], str(b)[:600]))
                totals[action[0]] += 1
            if i == 0 or (i+1) % 25 == 0 or i+1 == count:
                print(json.dumps(dict(cycles=i+1, seconds=round(time.monotonic()-begin, 2), **totals)), flush=True)
    if [sha256_file(b) for b in binaries] != hashes:
        raise ValueError("binary changed while testing")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice.exe" if os.name == "nt" else "koffice"))
    parser.add_argument("--seed", type=int, default=20261227)
    parser.add_argument("--count", type=int, default=1)
    args = parser.parse_args()
    if not 1 <= args.count <= 10000:
        parser.error("count must be 1..10000")
    run(args.cli, args.seed, args.count)
