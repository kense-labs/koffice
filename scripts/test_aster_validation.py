"""Cross-open XLSX validation edits in KOffice and Aster using the same seeded inputs."""
import argparse
import datetime
import json
import os
from pathlib import Path
import random
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file


TYPES = ("list", "whole", "decimal", "date", "time", "text-length", "custom")
OPERATORS = ("between", "not-between", "equal", "not-equal", "gt", "gte", "lt", "lte")


def options(rng, kind, index):
    def boolean():
        return rng.choice(("true", "false"))

    args = ["--validation-type", kind, "--allow-blank", boolean(), "--show-error", boolean(),
            "--show-input", boolean(), "--prompt-title", "说明", "--prompt", f"输入 <{index}> & 确认",
            "--error-title", "检查", "--error-message", '请输入 "有效值"', "--error-style",
            rng.choice(("warning", "information", "stop"))]
    if kind == "list":
        return args + ["--in-cell-dropdown", boolean(), "--formula1",
                       rng.choice(("A,B,C", "批准,待定", "=$Z$1:$Z$3", '=INDIRECT("Z1:Z3")', "Source", "=$B$3#"))]
    if kind == "custom":
        return args + ["--formula1", f"=AND(A{index}>0,A{index}<100)"]
    op = rng.choice(OPERATORS)
    args.extend(("--operator", op))
    for operand in ("--formula1", "--formula2") if op.endswith("between") else ("--formula1",):
        if kind == "date":
            value = str(datetime.date(1900, 1, 1) + datetime.timedelta(days=rng.randrange(900000)))
        elif kind == "time":
            value = f"{rng.randrange(24)}:{rng.randrange(60):02}:{rng.randrange(60):02}"
        elif kind == "decimal":
            value = f"{rng.randrange(300)}.{rng.randrange(100):02}"
        else:
            value = str(rng.randrange(300))
        args.extend((operand, value))
    return args


def stored(file):
    with ZipFile(file) as z:
        group = ET.fromstring(z.read("xl/worksheets/sheet1.xml")).find("{*}dataValidations")
    if group is None:
        return []
    if int(group.get("count")) != len(group) or not len(group):
        raise ValueError("incorrect dataValidations count")
    return [(rule.attrib, [(f.tag, f.text) for f in rule]) for rule in group]


def observe(writer, reader, path, command, target, args):
    receipt = invoke(writer, command, path, target, *args)
    nodes = invoke(reader, "query", path, "dataValidation")
    xml = stored(path)
    if nodes["matches"] != len(xml) or len(nodes["results"]) != len(xml):
        raise ValueError("inconsistent XML and semantic count")
    if command != "remove":
        node = invoke(reader, "get", path, receipt["path"])["node"]
        if node != receipt["node"] or node not in nodes["results"]:
            raise ValueError(("cross-open mismatch", node, receipt["node"]))
    return receipt["operation"], receipt["path"], nodes["results"], xml


def cycle(seed, binaries, files):
    rng = random.Random(seed)
    files[0].unlink(missing_ok=True)
    invoke(binaries[0], "create", files[0])
    files[1].write_bytes(files[0].read_bytes())
    order = list(TYPES)
    rng.shuffle(order)
    actions = []
    for i, kind in enumerate(order, 1):
        col = chr(64 + i)
        actions.append(("add", "/Sheet1", ["--type", "data-validation", "--range", f"{col}9:{col}2",
                                           "--sqref", f"{col}11", *options(rng, kind, i)]))
    for i, kind in enumerate(order[1:] + order[:1], 1):
        actions.append(("set", f"/Sheet1/dataValidation[{i}]", options(rng, kind, i)))
    for i in range(len(order), 0, -1):
        actions.append(("remove", f"/Sheet1/dataValidation[{rng.randint(1, i)}]", []))
    for command, target, args in actions:
        try:
            left, right = (observe(binaries[i], binaries[1-i], files[i], command, target, args) for i in range(2))
            if left != right:
                raise ValueError(("different operation, path, semantic collection or XML", left, right))
        except Exception as e:
            raise RuntimeError((seed, command, target, args)) from e
    return len(actions)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice.exe" if os.name == "nt" else "koffice"))
    parser.add_argument("--seed", type=int, default=20261226)
    parser.add_argument("--cycles", type=int, default=1)
    args = parser.parse_args()
    if not 1 <= args.cycles <= 10000:
        parser.error("cycles must be 1..10000")
    binaries = [args.cli.resolve(strict=True), Path(aster_office_baseline()).resolve(strict=True)]
    hashes = [sha256_file(binary) for binary in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("expected two distinct executables")
    total = 0
    with TemporaryDirectory(prefix="KOffice 核验 ") as tmp:
        files = [Path(tmp) / name for name in ("candidate.xlsx", "reference.xlsx")]
        for i in range(args.cycles):
            total += cycle(args.seed + i, binaries, files)
            if (i + 1) % 50 == 0:
                print(json.dumps(dict(cycles=i+1, observations=total)), flush=True)
    if [sha256_file(binary) for binary in binaries] != hashes:
        raise ValueError("executable changed during the run")
    print(json.dumps(dict(start=args.seed, cycles=args.cycles, observations=total, hashes=hashes)))
