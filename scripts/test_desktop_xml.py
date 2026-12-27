"""Check that editing never writes forbidden XML characters into OOXML files."""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from aster_journeys import SAVE, require
from generate_fixtures import make_docx, make_pptx, make_xlsx


def exercise(app, root):
    make_docx(root / "a.docx", ["Hello"])
    make_xlsx(root / "a.xlsx", [["A"]])
    make_pptx(root / "a.pptx", ["Title"])
    (root / "a.md").write_bytes(b"# A\n")
    script = root / "步骤.json"
    counts = {"rejected": 0, "saved": 0}

    def run(kind, action, rejected):
        path = root / f"a.{kind}"
        before = path.read_bytes()
        script.write_text(json.dumps([action, SAVE], ensure_ascii=False), encoding="utf-8")
        p = subprocess.run([app, "--open", path, "--script", script, "--json"], cwd=root,
                           capture_output=True, timeout=30)
        result = json.loads(p.stdout)
        label = (kind, action, str(result)[:200])
        if rejected:
            require(p.returncode == 1 and result["error"]["code"] == "use.office.script_failed", label)
            details = result["error"]["details"]
            phase = "validation" if "\x01" in action.get("author", "") else "execution"
            step = 1 if action.get("formula") == "=CHAR(1)" else 0
            require(details["phase"] == phase and details["stepIndex"] == step, (label, details))
            require(path.read_bytes() == before, label)
            counts["rejected"] += 1
            return
        require(p.returncode == 0 and result["data"]["saveCount"] == 1, label)
        require(path.read_bytes() != before, label)
        counts["saved"] += 1
        if kind == "md":
            require(action["text"] in path.read_text(encoding="utf-8"), label)
        else:
            with ZipFile(path) as z:
                parts = {key: ET.fromstring(z.read(key)) for key in z.namelist() if key.endswith((".xml", ".rels"))}
            if "formula" in action:
                sheet = parts["xl/worksheets/sheet1.xml"]
                require(sheet.find(".//{*}f").text == action["formula"].lstrip("="), label)
            else:
                texts = [value for elem in parts.values() for value in elem.itertext()]
                require(any(action["text"] in value for value in texts), label)
        path.write_bytes(before)

    for codepoint in ("\x01", "\ufffe", "\uffff"):
        text = "文" + codepoint + "本"
        for kind, action in [
                ("docx", dict(action="type_text", text=text)),
                ("docx", dict(action="add_comment", text=text)),
                ("docx", dict(action="add_comment", text="Note", author=text)),
                ("xlsx", dict(action="set_cell", text=text)),
                ("xlsx", dict(action="set_cell", formula='="' + text + '"')),
                ("xlsx", dict(action="type_text", text=text)),
                ("xlsx", dict(action="ime_commit", text=text)),
                ("xlsx", dict(action="fill_range", rows=1, cols=2, text=text)),
                ("xlsx", dict(action="paste_range", text=text)),
                ("pptx", dict(action="type_text", text=text)),
                ("pptx", dict(action="input", type="text", text=text)),
                ("pptx", dict(action="ime_commit", text=text)),
                ("pptx", dict(action="add_slide", text=text)),
                ("pptx", dict(action="set_notes", text=text))]:
            run(kind, action, True)
        run("md", dict(action="type_text", text=text), False)
    # A valid expression can compute an unrepresentable cached string.
    run("xlsx", dict(action="set_cell", formula="=CHAR(1)"), True)
    for formula in ("=CLEAN(CHAR(1))", "=CHAR(9)", "=CHAR(10)"):
        run("xlsx", dict(action="set_cell", formula=formula), False)
    for kind, action in (("xlsx", "set_cell"), ("pptx", "add_slide"), ("docx", "add_comment")):
        run(kind, dict(action=action, text="中文🙂\tA"), False)
    return dict(ok=True, **counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    with TemporaryDirectory(prefix="文档 XML ") as folder:
        print(json.dumps(exercise(parser.parse_args().app.resolve(), Path(folder))))
