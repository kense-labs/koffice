"""Compare ordinary Word paragraph replacement, saved run paths and MCP rollback.

KOffice deliberately preserves single-run formatting, bookmarks and comment
anchors and refuses destructive edits of links or drawings. Those cases are
covered by the K tests, outside the ordinary text replacement comparison.
"""
import argparse
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET
from zipfile import ZipFile

from aster_mcp import server
from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file

P = "/body/p[1]"
CELL = "/body/tbl[1]/tr[1]/tc[1]"
MAIN = "word/document.xml"
MISSING = "use.office.node_not_found"


def check(actual, expected):
    if actual != expected:
        raise AssertionError((actual, expected))


def fixture(reference, root):
    source = root / "original.docx"
    invoke(reference, "create", source)
    invoke(reference, "add", source, "/body", "--type", "paragraph", "--text", "split")
    invoke(reference, "add", source, "/body", "--type", "table", "--columns", "2")
    invoke(reference, "set", source, CELL, "--text", "split")
    split = (b'<w:pPr><w:pStyle w:val="Title"/><w:jc w:val="right"/></w:pPr>'
             b'<w:r><w:t>ABC</w:t></w:r><w:r><w:rPr><w:b/></w:rPr><w:t>DEF</w:t></w:r>'
             b'<w:r><w:t>GHI</w:t></w:r>')
    original = b"<w:r><w:t>split</w:t></w:r>"
    seed = root / "三段 runs.docx"
    with ZipFile(source) as src, ZipFile(seed, "w") as dst:
        for name in src.namelist():
            data = src.read(name)
            if name == MAIN:
                check(data.count(original), 2)
                data = data.replace(original, split)
            dst.writestr(name, data)
    return seed


def styled_alias(binaries, seed):
    alias = seed.with_name("嵌套样式.docx")
    nested = (b'<w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w="3600"/></w:tblGrid>'
              b'<w:tr><w:tc><w:p><w:pPr><w:pStyle w:val="Normal"/></w:pPr>'
              b'<w:r><w:t>inner</w:t></w:r></w:p></w:tc></w:tr></w:tbl>')
    with ZipFile(seed) as src, ZipFile(alias, "w") as dst:
        for name in src.namelist():
            data = src.read(name)
            if name == MAIN:
                end = data.index(b"</w:tcPr>") + len(b"</w:tcPr>")
                data = (data[:end] + nested + data[end:]).replace(b"w:", b"d:").replace(b"xmlns:w=", b"xmlns:d=")
            dst.writestr(name, data)
    paths = [P, CELL + "/p[1]", CELL + "/tbl[1]/tr[1]/tc[1]/p[1]"]
    results = []
    for binary in binaries:
        with server(binary, alias.parent, accept_rpc_errors=True) as tool:
            tool("open", file=alias.name, session="s")
            for path in paths:
                node = invoke(binary, "get", alias, path, "--depth", "0")["node"]
                check(tool("get", session="s", path=path, depth=0)["node"], node)
                results.append(node)
                if path == paths[-1]:
                    check(node["style"], "Normal")
                    check(node["format"]["styleName"], "Normal")
                else:
                    check(node["style"], "Title")
                    check(node["format"]["alignment"], "right")
    check(results[:len(paths)], results[len(paths):])
    return len(paths)


def saved(binaries, seed, target, text, extra):
    path = target if target == P else CELL + "/p[1]"
    results = []
    for i, writer in enumerate(binaries):
        output = seed.with_name(f"saved{i}.docx")
        output.unlink(missing_ok=True)
        invoke(writer, "set", seed, target, "--text", text, *extra, "--output", output)
        with ZipFile(output) as archive:
            doc = ET.fromstring(archive.read(MAIN))
            p = doc.find("{*}body/{*}p" if target == P else "{*}body/{*}tbl/{*}tr/{*}tc/{*}p")
            check(len(p.findall("{*}r")), 1)
            check(p.find("{*}pPr/{*}pStyle") is not None, True)
        reads = [invoke(binary, "get", output, path, "--depth", "2")["node"] for binary in binaries]
        check(reads[1], reads[0])
        check(reads[0]["childCount"], 1)
        check(reads[0]["text"], text.replace("\r\n", "\n"))
        results.append((ET.tostring(p), reads[0]))
        digest = sha256_file(output)
        check(invoke(writer, "set", output, path + "/r[2]", "--text", "wrong", reject=True), MISSING)
        check(sha256_file(output), digest)
    check(results[1], results[0])


def session(binary, seed, *, koffice):
    reset = dict(operation="set-text", path=P, text="PQR")
    stale = dict(operation="set-text", path=P + "/r[2]", text="wrong")
    with server(binary, seed.parent, accept_rpc_errors=True) as tool:
        def get():
            return tool("get", session="s", path=P, depth=2)["node"]

        def apply(*changes):
            return tool("apply_batch", session="s", mutations=list(changes))

        tool("open", file=seed.name, session="s")
        original = get()
        check(original["childCount"], 3)
        check(original["text"], "ABCDEFGHI")
        failure = apply(reset, stale)
        # The KOffice multi-action error envelope identifies the failed step.
        if koffice:
            check(failure["code"], "use.office.batch_failed")
            check(failure["details"]["index"], 1)
            check(failure["details"]["causeCode"], MISSING)
        else:
            check(failure["code"], MISSING)
        check(get(), original)
        check(apply(reset)["result"]["applied"], 1)
        updated = get()
        check(updated["childCount"], 1)
        check(updated["text"], "PQR")
        check(apply(stale)["code"], MISSING)
        check(get(), updated)
        return updated


def exercise(cli, reference):
    binaries = (reference.resolve(strict=True), cli.resolve(strict=True))
    hashes = list(map(sha256_file, binaries))
    check(len(set(hashes)), 2)
    with TemporaryDirectory(prefix="word runs ") as folder:
        seed = fixture(binaries[0], Path(folder))
        before = sha256_file(seed)
        styles = styled_alias(binaries, seed)
        sessions = [session(binary, seed, koffice=i == 1) for i, binary in enumerate(binaries)]
        check(sessions[1], sessions[0])
        cases = [(P, "PQR", []), (P, " 甲\r\n乙 ", []), (P, "", []),
                 (P, "正文", ["--align", "center"]), (CELL, "单元格", [])]
        for case in cases:
            saved(binaries, seed, *case)
        check(sha256_file(seed), before)
    return dict(hashes=hashes, pairedEdits=len(cases), pairedStylePaths=styles, mcpSessions=len(sessions))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
