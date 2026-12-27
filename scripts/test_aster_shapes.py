"""Verify ordered PPTX shape mutations and semantic reads with both native CLIs."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file


def parts(file):
    with ZipFile(file) as archive:
        return {name: archive.read(name) for name in archive.namelist()}


def reverse_slides(file):
    content = parts(file)
    key = "ppt/presentation.xml"
    root = ET.fromstring(content[key])
    slides = root.find("{*}sldIdLst")
    slides[:] = reversed(slides[:])
    content[key] = ET.tostring(root, encoding="utf-8", xml_declaration=True)
    with ZipFile(file, "w") as archive:
        for name, data in content.items():
            archive.writestr(name, data)


def exercise(cli, reference):
    binaries = (cli.resolve(strict=True), reference.resolve(strict=True))
    hashes = [sha256_file(binary) for binary in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def check(actual, expected):
        if actual != expected:
            raise ValueError((actual, expected))
        totals["checks"] += 1

    def call(binary, action, file, *args, error=None):
        original = file.read_bytes() if error else None
        result = invoke(binary, action, file, *args, reject=bool(error))
        totals["commands"] += 1
        if error:
            check(result, error)
            check(file.read_bytes() == original, True)
            totals["rejected"] += 1
        return result

    with TemporaryDirectory(prefix="shape 验证 ") as folder:
        root = Path(folder)
        files = [root / name for name in ("KOffice 演示.pptx", "Aster 演示.pptx")]
        call(reference, "create", files[0])
        call(reference, "add", files[0], "/", "--type", "slide", "--text", "Title")
        call(reference, "add", files[0], "/", "--type", "slide")
        reverse_slides(files[0])
        files[1].write_bytes(files[0].read_bytes())

        def edit(action, target, *args):
            results = []
            for writer, file in zip(binaries, files):
                before = parts(file)
                data = call(writer, action, file, target, *args)
                after = parts(file)
                owner = "ppt/slides/slide1.xml" if target.startswith("/slide[2]") else "ppt/slides/slide2.xml"
                check(set(before), set(after))
                check([name for name in before if before[name] != after[name]], [owner])
                for reader in binaries:
                    node = call(reader, "get", file, data["path"], "--depth", "2" if action == "add" else "0")["node"]
                    check(node, data["node"])
                results.append({k: v for k, v in data.items() if k not in ("revision", "outputPath")})
            check(results[0], results[1])
            return results[0]["path"]

        shape = "/slide[2]/shape[2]"
        check(edit("add", "/slide[2]", "--type", "shape", "--text", " One & <二> "), shape)
        check(edit("add", "/slide[2]", "--type", "shape", "--text", "Third"), "/slide[2]/shape[3]")
        check(edit("add", "/slide[1]", "--type", "shape"), "/slide[1]/shape[1]")
        for suffix, value in (("", "设置 😀 "), ("/paragraph[1]", "Next"), ("/paragraph[1]/run[1]", "Last & <one>")):
            check(edit("set", shape + suffix, "--text", value), shape + suffix)
        for query in ("shape", "placeholder", "slide > shape", "shape[2]", "shape[title]", "shape:contains(last)"):
            check(call(cli, "query", files[0], query), call(reference, "query", files[1], query))
        check(call(cli, "get", files[0], "/slide[2]", "--depth", "3"),
              call(reference, "get", files[1], "/slide[2]", "--depth", "3"))

        missing = "use.office.node_not_found"
        unsupported = "use.office.mutation_path_unsupported"
        for binary, file in zip(binaries, files):
            for parent, code in (("/", unsupported), (shape, unsupported), ("/foo", missing),
                                 ("/slide[0]", missing), ("/slide[01]", missing), ("/slide[3]", missing),
                                 ("slide[1]", "use.office.path_invalid")):
                call(binary, "add", file, parent, "--type", "shape", "--text", "invalid", error=code)
            for target in ("/slide[3]/shape[1]", "/slide[2]/shape[4]", shape + "/paragraph[2]",
                           shape + "/paragraph[1]/run[2]", shape + "/"):
                call(binary, "set", file, target, "--text", "invalid", error=missing)

        blank = root / "原生.pptx"
        call(cli, "create", blank)
        call(cli, "add", blank, "/", "--type", "slide")
        for key in ("--x-emu", "--y-emu"):
            call(cli, "add", blank, "/slide[1]", "--type", "shape", key, "100000001", error="use.cli.invalid_usage")
        output = root / "副本.pptx"
        original = blank.read_bytes()
        placed = call(cli, "add", blank, "/slide[1]", "--type", "shape", "--x-emu", "-360000",
                      "--y-emu", "0", "--output", output, "--text", "placed")
        check(blank.read_bytes() == original, True)
        check(placed["node"]["format"]["x"], "-1.0000cm")
        check(placed["node"]["format"]["y"], "0.0000cm")
        check(call(reference, "get", output, placed["path"], "--depth", "2")["node"], placed["node"])
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
