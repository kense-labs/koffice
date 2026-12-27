"""Exercise local PDF merge, script input protection and history with distinct sources."""
import argparse
import json
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

import aster_journeys as journeys
from aster_journeys import REDO, SAVE, UNDO, desktop, reopen, require
from test_pdf_desktop import click, fixture, text


def verify(data, order):
    # Inspect the independent document, including references rather than just page count.
    require(data.count(b"startxref") == 1 and b"/Prev" not in data, "Leaked previous PDF history")
    offset = int(data.rsplit(b"startxref\n", 1)[1].splitlines()[0])
    xref = data[offset:].splitlines()

    def obj(index):
        start = int(xref[index + 2][:10])
        require(data.startswith(f"{index} 0 obj\n".encode(), start), "Invalid reference")
        return data[start:data.index(b"\nendobj", start)]

    ids = [int(n) for n in re.findall(rb"(\d+) 0 R", re.search(rb"/Kids \[([^]]*)\]", obj(2))[1])]
    require(len(ids) == len(order) == len(set(ids)), "Missing page")
    for page, key in zip(ids, order):
        current = obj(page)
        n = int(key[1])
        typ = "Alpha" if key[0] == "a" else "Bravo"
        width = (419 if key[0] == "a" else 619) + n
        require(f"/MediaBox [0 0 {width} 595]".encode() in current and
                f"/Rotate {(n - 1) * 90}".encode() in current, f"Geometry {key}")
        content = obj(int(re.search(rb"/Contents \[(\d+) 0 R", current)[1]))
        require(f"({typ} page {n})".encode() in content, f"Page content {key}")
        note = obj(int(re.search(rb"/Annots \[(\d+) 0 R", current)[1]))
        label = "Page" if key[0] == "a" else "Note"
        require(f"/P {page} 0 R".encode() in note and f"({label} {n})".encode() in note, f"Annotation {key}")


def exercise(folder):
    src, other, result = (folder / name for name in ("质量 review.pdf", "合并 file.pdf", "output.pdf"))
    original = fixture()
    incoming = fixture().replace(b"Alpha", b"Bravo").replace(b"(Page ", b"(Note ").replace(b"0 0 42", b"0 0 62")
    src.write_bytes(original)
    other.write_bytes(incoming)
    merge = dict(action="merge_pdf", path=str(other))
    export = dict(action="export_pdf", output=str(result))
    cases = []
    schema = subprocess.run([journeys.APP, "schema", "--json"], capture_output=True, timeout=30, check=True)
    variants = json.loads(schema.stdout)["data"]["desktop"]["scriptSchema"]["items"]["oneOf"]
    choices = [v for v in variants if v["properties"]["action"]["const"] == "merge_pdf"]
    require(len(choices) == 1 and set(choices[0]["required"]) == set(merge)
            and not choices[0]["additionalProperties"], "Missing merge schema")
    cases.append("schema")
    a = ["a1", "a2", "a3"]
    b = ["b1", "b2", "b3"]
    for pos in range(1, 4):
        state = desktop([src], [click(1040)] * (pos-1) + [merge, export])
        require(state["dirty"] and state["saveCount"] == 0 and state["pdfPage"] == pos+1
                and state["undoDepth"] == 1 and state["pdfPages"] == 6, "Merge selection")
        verify(result.read_bytes(), a[:pos]+b+a[pos:])
        require(reopen(result)["pdfAnnotations"] == 6, "Missing merged annotations")
        require(src.read_bytes() == original and other.read_bytes() == incoming, "Merge modified a source")
        result.unlink()
        cases.append(f"after-{pos}")
    state = desktop([src], [merge, UNDO, export])
    require(not state["dirty"] and state["redoDepth"] == 1 and result.read_bytes() == original, "Undo")
    result.unlink()
    cases.append("undo")
    state = desktop([src], [merge, SAVE, UNDO, SAVE, REDO, SAVE])
    require(not state["dirty"] and state["saveCount"] == 3 and state["pdfPage"] == 2, "Save redo")
    verify(src.read_bytes(), a[:1]+b+a[1:])
    require(reopen(src)["pdfPages"] == 6, "Save reopen")
    cases.append("save-redo")
    src.write_bytes(original)
    state = desktop([src], [click(434), click(610, 260), text("Draft"), merge, text("Review"), SAVE])
    require(reopen(src)["pdfAnnotations"] == 8 and state["pdfPages"] == 6, "Edit before and after")
    require(other.read_bytes() == incoming, "Input changed")
    cases.append("edit")
    src.write_bytes(original)

    def reject(name, steps, reason, *extra):
        script = folder / "script.json"
        script.write_text(json.dumps(steps), encoding="utf-8")
        before = {p: p.read_bytes() for p in folder.iterdir() if p.is_file()}
        run = subprocess.run([journeys.APP, "--open", src, "--script", script, "--json", *extra],
                             cwd=folder, capture_output=True, timeout=30)
        require(run.returncode == 1 and json.loads(run.stdout)["error"]["details"]["reason"] == reason,
                f"{name} {run.stdout[:280]!r}")
        require(before == {p: p.read_bytes() for p in folder.iterdir() if p.is_file()}, f"{name} wrote output")
        cases.append(name)

    reject("same", [dict(merge, path=str(src)), export], "merge_from_open_file")
    reject("same-alias", [dict(merge, path=f"{folder}/./{src.name}"), export], "merge_from_open_file")
    reject("state", [merge, export], "conflicting_script_output", "--output-state", other)
    reject("capture", [merge, export], "conflicting_script_output", "--headless-capture", other)
    reject("script", [dict(merge, path=str(folder/"script.json")), export], "conflicting_script_output")
    for i, actions in enumerate(([merge, dict(export, output=str(other))], [dict(export, output=str(other)), merge])):
        reject(f"export-conflict-{i}", actions, "conflicting_script_output")
    reject("missing", [dict(merge, path=str(folder/"missing.pdf")), export], "invalid_pdf_input")
    reject("wrong-type", [dict(merge, path=1), export], "invalid_script_action")
    reject("extra", [dict(merge, index=2), export], "invalid_script_action")
    other.write_bytes(fixture("/AP << /N 13 0 R >>"))
    reject("appearance", [merge, export], "unsupported_pdf_merge")
    other.write_bytes(b"not a PDF")
    reject("malformed", [merge, export], "unsupported_pdf_merge")
    return cases


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    journeys.APP = parser.parse_args().app.resolve(strict=True)
    with TemporaryDirectory(prefix="koffice-pdf-") as folder:
        cases = exercise(Path(folder))
    print(json.dumps(dict(ok=True, count=len(cases), cases=cases)))
