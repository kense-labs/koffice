"""Edit identical Word packages and cross-check receipts, XML order and readback."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file

P = "/body/p[1]"
Q = "/body/p[2]"
T = "/body/tbl[1]"
U = "/body/tbl[2]"
ROW = T + "/tr[1]"
NEXT = T + "/tr[2]"
CELL = ROW + "/tc[1]"
ADJACENT = ROW + "/tc[2]"
PARA = CELL + "/p[1]"
RUN = P + "/r[1]"
LAST = P + "/r[2]"


def cases():
    yield "move", P
    yield "move", T, "--index", "0"
    yield "move", Q, "--before", T
    yield "move", T, "--after", Q
    yield "move", P, "--after", P
    yield "move", Q, "--after", P
    yield "copy", P
    yield "move", "/body/p[01]", "--to", "/"
    yield "copy", "/body/paragraph[1]", "--index", "0"
    yield "copy", T, "--before", P
    yield "move", ROW, "--to", T
    yield "copy", NEXT, "--before", ROW
    yield "move", CELL, "--after", ADJACENT
    yield "copy", PARA, "--to", CELL
    yield "copy", RUN
    yield "move", LAST, "--index", "0"
    for first, second in ((P, P), (P, Q), (P, U), (U, P), (T, U), (ROW, NEXT), (CELL, ADJACENT), (LAST, RUN)):
        yield "swap", first, second
    for target in (RUN, P, CELL, ROW, T):
        yield "remove", target


def rejected():
    yield "word_copy_unsupported", "copy", CELL
    yield "mutation_option_unsupported", "copy", P, "--name", "renamed"
    yield "mutation_parent_unsupported", "copy", P, "--to", CELL
    yield "mutation_parent_unsupported", "move", RUN, "--to", Q
    yield "mutation_parent_unsupported", "swap", ROW, U + "/tr[1]"
    yield "position_parent_mismatch", "move", PARA, "--before", P
    yield "mutation_type_unsupported", "move", RUN, "--after", Q
    yield "position_invalid", "move", T, "--index", "2"
    yield "position_invalid", "copy", ROW, "--index", "3"
    yield "node_not_found", "move", CELL, "--to", T + "/tr[3]"
    yield "path_invalid", "move", "/body/p[0]"
    yield "path_invalid", "move", P, "--before", "/"
    yield "node_not_found", "move", "/body/table[1]/tr[1]"
    yield "node_not_found", "swap", "/body/p[01]", P
    yield "mutation_path_unsupported", "move", T + "/col[1]"
    yield "node_not_found", "remove", T + "/col[1]"
    yield "word_last_cell_paragraph", "remove", PARA
    yield "word_last_table_cell", "remove", NEXT + "/tc[1]"
    yield "word_last_table_row", "remove", U + "/tr[1]"


def exercise(cli, reference):
    binaries = (reference.resolve(strict=True), cli.resolve(strict=True))
    hashes = [sha256_file(binary) for binary in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def check(actual, expected, context):
        if actual != expected:
            raise ValueError((context, str(actual)[:700], str(expected)[:700]))
        totals["checks"] += 1

    def call(binary, *args, reject=False):
        totals["commands"] += 1
        return invoke(binary, *args, reject=reject)

    with TemporaryDirectory(prefix="word 排序 ") as folder:
        seed = Path(folder) / "原始.docx"
        call(reference, "create", seed)
        for name in ("A", "B", "C"):
            call(reference, "add", seed, "/body", "--type", "paragraph", "--text", name)
            if name != "C":
                call(reference, "add", seed, "/body", "--type", "table", "--columns", "2" if name == "A" else "1")
        call(reference, "add", seed, T, "--type", "row", "--columns", "1")
        for target, value in ((CELL, "一"), (ADJACENT, "二"), (NEXT + "/tc[1]", "三")):
            call(reference, "set", seed, target, "--text", value)
        call(reference, "copy", seed, RUN)
        call(reference, "set", seed, LAST, "--text", "Y", "--bold", "true")

        def compare(command, error=None):
            original = seed.read_bytes()
            states = []
            action, *args = command
            for writer in binaries:
                file = Path(folder) / (writer.name + " 结果.docx")
                file.write_bytes(original)
                data = call(writer, action, file, *args, reject=bool(error))
                if error:
                    check(data, "use.office." + error, command)
                    check(file.read_bytes() == original, True, command)
                    continue
                receipt = {key: value for key, value in data.items() if key not in ("outputPath", "revision")}
                with ZipFile(file) as archive:
                    xml = archive.read("word/document.xml")
                body = call(reference, "get", file, "/body", "--depth", "2")["node"]
                check(call(cli, "get", file, "/body", "--depth", "2")["node"], body, command)
                states.append((receipt, xml, body))
            if not error:
                for actual, expected in zip(states[1], states[0]):
                    check(actual, expected, command)
            totals["rejected" if error else "pairedEdits"] += 1

        for command in cases():
            compare(command)
        for error, *command in rejected():
            compare(command, error)
        call(reference, "add", seed, P, "--type", "hyperlink", "--url", "https://example.org", "--display", "Link")
        compare(("copy", P), "word_copy_identity_unsupported")
        call(reference, "add", seed, Q, "--type", "comment", "--author", "Reviewer", "--text", "Comment")
        compare(("copy", Q), "word_copy_identity_unsupported")
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
