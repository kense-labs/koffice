"""Check XML character handling through file commands, versioned batches and MCP."""
import argparse
from collections import Counter
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from aster_mcp import server
from generate_fixtures import make_docx, make_pptx, make_xlsx
from test_aster_cell_styles import invoke


def cases(text):
    yield ("pptx", "slide", ["add", "/", "--type", "slide", "--text", text],
           dict(operation="add-slide", parent="/", title=text), "use.office.text_invalid",
           "ppt/slides/slide2.xml", "t", text)
    for kind, code in (("formula", "use.office.spreadsheet_formula_invalid"), ("text", "use.cli.invalid_usage")):
        # A quoted formula still forbids tabs, unlike XML text and comment bodies.
        value = '"' + text.replace("\t", " ") + '"' if kind == "formula" else text
        field = "expression" if kind == "formula" else "value"
        yield ("xlsx", kind, ["set", "/Sheet1/A1", "--" + kind, value],
               dict(operation="set-cell-value", path="/Sheet1/A1", value={"type": kind, field: value}), code,
               "xl/worksheets/sheet1.xml", "f" if kind == "formula" else "t", value)
    for field in ("text", "author"):
        comment = dict(author="Lin", text="Review")
        comment[field] = text.replace("\t", " ") if field == "author" else text
        yield ("docx", "comment-" + field,
               ["add", "/body/p[1]", "--type", "comment", "--text", comment["text"], "--author", comment["author"]],
               dict(operation="add-comment", parent="/body/p[1]", comment=comment),
               "use.office.comment_" + field + "_invalid", "word/comments.xml",
               "comment" if field == "author" else "t", comment[field])


def check(actual, expected, label):
    if actual != expected:
        raise AssertionError((label, str(actual)[:250], str(expected)[:250]))


def verify(file, part, tag, value):
    with ZipFile(file) as archive:
        for name in archive.namelist():
            if name.endswith((".xml", ".rels")):
                ET.fromstring(archive.read(name))
        nodes = ET.fromstring(archive.read(part)).findall(".//{*}" + tag)
        author = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}author"
        values = [node.get(author) if tag == "comment" else node.text for node in nodes]
        check(values, [value], (file.name, part, tag))


def exercise(app):
    counts = Counter()
    with TemporaryDirectory(prefix="KOffice XML 检查 ") as folder:
        root = Path(folder)
        plan = root / "操作.json"
        sources = {ext: root / ("原 件." + ext) for ext in ("docx", "xlsx", "pptx")}
        make_docx(sources["docx"], ["First"])
        make_xlsx(sources["xlsx"], [["A"]])
        make_pptx(sources["pptx"], ["Title"])
        prefix = dict(docx=dict(operation="add-paragraph", parent="/body", text="Prefix"),
                      xlsx=dict(operation="set-cell-value", path="/Sheet1/B1", value=dict(type="text", value="Prefix")),
                      pptx=dict(operation="add-slide", parent="/", title="Prefix"))
        with server(app, root) as tool:
            for char in ("\t", "\x01", "\ufffe", "\uffff"):
                reject = char != "\t"
                for ext, name, cmd, op, code, part, tag, value in cases("中文" + char + "😀"):
                    label = (name, hex(ord(char)))
                    src = sources[ext]
                    original = src.read_bytes()
                    steps = [prefix[ext], op] if reject else [op]
                    plan.write_text(json.dumps(dict(schemaVersion=1, mutations=steps)), encoding="utf-8")
                    for mode in ("direct", "batch", "mcp"):
                        dest = root / (f"{mode}-{name}-{ord(char)}." + ext)
                        if mode == "mcp":
                            initial = tool("open", session="xml", file=src.name)
                            check(initial["dirty"], False, label)
                            reply = tool("apply_batch", session="xml", mutations=steps)
                            if reject:
                                check(reply["code"], code, label)
                                check(reply["details"]["index"], 1, label)
                                check(tool("open", session="xml", file=src.name), initial, label)
                            else:
                                check(reply["document"]["dirty"], True, label)
                                check(tool("save", session="xml", output=dest.name)["saved"], True, label)
                            tool("close", session="xml")
                        else:
                            args = [cmd[0], src, *cmd[1:]] if mode == "direct" else ["batch", src, "--input", plan]
                            if not (reject and mode == "direct"):
                                args.extend(["--output", dest])
                            result = invoke(app, *args, reject=reject)
                            if reject:
                                check(result, code, label)
                        check(src.read_bytes(), original, (mode, label, "source"))
                        check(dest.exists(), not reject, (mode, label, "output"))
                        if not reject:
                            verify(dest, part, tag, value)
                        counts[mode + ("Rejected" if reject else "Saved")] += 1
    return dict(ok=True, cases=sum(counts.values()), counts=counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    print(json.dumps(exercise(parser.parse_args().app.resolve(strict=True))))
