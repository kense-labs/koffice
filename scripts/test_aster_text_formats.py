"""Cross-open Word and PowerPoint direct formatting with the two native CLIs."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file


def exercise(cli, reference):
    binaries = (reference.resolve(strict=True), cli.resolve(strict=True))
    hashes = [sha256_file(binary) for binary in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def check(actual, expected):
        if actual != expected:
            raise ValueError((actual, expected))
        totals["checks"] += 1

    def call(binary, *args, reject=False):
        totals["commands"] += 1
        return invoke(binary, *args, reject=reject)

    with TemporaryDirectory(prefix="format 验证 ") as folder:
        for ext in ("docx", "pptx"):
            word = ext == "docx"
            files = [Path(folder) / f"{name} 格式.{ext}" for name in ("Aster", "KOffice")]
            main = "/body/p[1]" if word else "/slide[1]/shape[1]/paragraph[1]"
            cell = "/body/tbl[1]/tr[1]/tc[1]/p[1]" if word else "/slide[1]/table[1]/tr[1]/tc[1]/paragraph[1]"
            suffix = "/r[1]" if word else "/run[1]"
            for writer, file in zip(binaries, files):
                call(writer, "create", file)
                call(writer, "add", file, "/body" if word else "/", "--type",
                     "paragraph" if word else "slide", "--text", "标题")
                call(writer, "add", file, "/body" if word else "/slide[1]", "--type", "table", "--columns", "2")
                if not word:
                    call(writer, "add", file, "/slide[1]", "--type", "shape", "--text", " 正文 ")
            if not word:
                expected = call(reference, "query", files[0], "placeholder")
                check([n["format"]["placeholderType"] for n in expected["results"]], ["title", "body"])
                for reader in binaries:
                    for file in files:
                        check(call(reader, "query", file, "placeholder"), expected)
                        for index, size in ((1, "32pt"), (2, "20pt")):
                            shape = f"/slide[1]/shape[{index}]"
                            run = call(reader, "get", file, shape + "/paragraph[1]" + suffix, "--depth", "0")["node"]
                            check(run["format"], {"language": "en-US", "size": size})

            for paragraph in (main, cell):
                run = paragraph + suffix
                steps = [
                    (paragraph, "--text", "正文 & <一>", "--align", "justify"),
                    (run, "--text", "格式 😀", "--bold", "true", "--italic", "true", "--highlight", "dark-red"),
                    (run, "--bold", "false", "--text-case", "none", "--underline", "none",
                     "--script", "baseline", "--highlight", "none"),
                    (run, "--language", "fr-CA", "--font-family", "A&B", "--text-color", "00aacc",
                     "--font-size", "12.50" if word else "11.25"),
                ]
                for target, *options in steps:
                    results = []
                    for writer, file in zip(binaries, files):
                        node = call(writer, "set", file, target, *options)["node"]
                        for reader in binaries:
                            check(call(reader, "get", file, target, "--depth", "0")["node"], node)
                        results.append(node)
                    check(results[0], results[1])
                    totals["pairedEdits"] += 1

                invalid = ("--font-size", "11.25") if word else ("--strikethrough", "false")
                code = "font_size_unsupported" if word else "presentation_strikethrough_unsupported"
                for writer, file in zip(binaries, files):
                    before = file.read_bytes()
                    check(call(writer, "set", file, run, "--text", "BAD", *invalid, reject=True), "use.office." + code)
                    check(file.read_bytes() == before, True)
                    totals["rejected"] += 1
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
