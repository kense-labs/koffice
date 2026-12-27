"""Reject incompatible Office input and output types before changing files or MCP sessions."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from aster_mcp import server
from test_aster_cell_styles import invoke
from test_aster_preview_contract import rewrite
from toolchain import ROOT, aster_office_baseline, sha256_file


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    counts = Counter()

    def check(label, value, expected):
        if value != expected:
            raise AssertionError((label, str(value)[:400], str(expected)[:400]))
        counts["checks"] += 1

    with TemporaryDirectory(prefix="KOffice 类型 ") as folder:
        root = Path(folder)
        word = root / "报告.DoCx"
        invoke(k, "create", word)
        invoke(k, "add", word, "/body", "--type", "paragraph", "--text", "First")
        counts["koffice"] += 2
        original = word.read_bytes()
        with ZipFile(word) as book:
            main = "word/document.xml"
            xml = book.read(main)
        raw = root / "文档.xml"
        raw.write_bytes(xml)
        batch = root / "计划.json"
        batch.write_text(json.dumps(dict(schemaVersion=1, mutations=[
            dict(operation="add-paragraph", parent="/body", text="New"),
        ])), encoding="utf-8")
        wrong = root / "报告.xlsx"
        wrong.write_bytes(original)
        changes = [
            ("add", "/body", "--type", "paragraph", "--text", "New"),
            ("set", "/body/p[1]", "--text", "New"),
            ("batch", "--input", batch),
            ("raw-set", "/" + main, "--input", raw),
        ]
        defects = [(wrong, "package_kind_mismatch"), (root / "没有文件.docx", "package_open_failed")]
        for name, value, reason in (
            ("absent", {"[Content_Types].xml": None}, "package_part_missing"),
            ("links", {"_rels/.rels": None}, "package_part_missing"),
            ("broken", {main: b"<doc>"}, "xml_invalid"),
            ("unbound", {main: xml.replace(b"<w:body>", b"<w:body><z:bad/>")}, "xml_namespace_invalid"),
            ("wrong-root", {main: xml.replace(b"w:document", b"w:other")}, "word_xml_invalid"),
            ("wrong-uri", {main: xml.replace(b"2006/main", b"2006/custom")}, "word_xml_invalid"),
            ("doctype", {main: b"<!DOCTYPE test>" + xml}, "xml_doctype_forbidden"),
        ):
            damaged = root / (name + ".docx")
            rewrite(word, damaged, value)
            defects.append((damaged, reason))
        strict = root / "严格.docx"
        rewrite(word, strict, {main: xml.replace(b"http://schemas.openxmlformats.org/wordprocessingml/2006/main",
                                                  b"http://purl.oclc.org/ooxml/wordprocessingml/main")})
        for ext, part, tag, issue in (("xlsx", "xl/workbook.xml", b"workbook", "spreadsheet_xml_invalid"),
                                      ("pptx", "ppt/presentation.xml", b"presentation", "presentation_xml_invalid")):
            source = root / ("ok." + ext)
            invoke(k, "create", source)
            counts["koffice"] += 1
            bad = root / ("wrong-root." + ext)
            with ZipFile(source) as book:
                original_xml = book.read(part)
            rewrite(source, bad, {part: original_xml.replace(tag, b"other")})
            defects.append((bad, issue))

        for binary in (aster, k):
            def run(cmd, path, *args, reason=None):
                counts["koffice" if binary == k else "aster"] += 1
                outcome = invoke(binary, cmd, path, *args, reject=reason is not None)
                if reason:
                    check((binary.name, cmd, path.name), outcome, "use.office." + reason)
                return outcome

            run("validate", word)
            run("validate", strict)
            run("create", root / "unsupported.dotx", reason="package_extension_unsupported")
            for cmd, *args in [("get", "/body"), ("query", "p"), ("find", "--find", "First"), ("raw", "/" + main),
                               ("view", "text"), ("dump",), *changes]:
                run(cmd, wrong, *args, reason="package_kind_mismatch")
                check("wrong input unchanged", wrong.read_bytes(), original)
            for cmd, *args in changes:
                for ext in ("pptx", "unknown"):
                    dest = root / ("已有文件." + ext)
                    dest.write_bytes(b"keep")
                    run(cmd, word, *args, "--output", dest, reason="package_kind_mismatch")
                    check((cmd, ext), dest.read_bytes(), b"keep")
            dest = root / "merge.xlsx"
            run("merge", word, dest, "--data", "{}", reason="package_kind_mismatch")
            check("merge did not create destination", dest.exists(), False)
            with server(binary, root) as tool:
                for path, reason in defects:
                    before = path.read_bytes() if path.exists() else None
                    run("validate", path, reason=reason)
                    run("get", path, "/", reason=reason)
                    run("batch", path, "--input", batch, reason=reason)
                    for name, kwargs in (("validate", {}), ("open", {"session": "doc"})):
                        result = tool(name, file=path.name, **kwargs)
                        counts["mcpCalls"] += 1
                        check((name, path.name), result.get("code"), "use.office." + reason)
                    check(path.name, path.read_bytes() if path.exists() else None, before)
                opened = tool("open", file=word.name, session="doc")
                counts["mcpCalls"] += 1
                check("slot is still available", opened.get("session"), "doc")
            check("source unchanged", word.read_bytes(), original)
    return dict(hashes=hashes, **counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
