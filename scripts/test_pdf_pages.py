"""Check page selections without depending on the window size, language, or pointer coordinates."""
import argparse
from hashlib import sha256
from itertools import permutations
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

import aster_journeys as journeys
from aster_journeys import REDO, SAVE, UNDO, desktop, reopen, require
from test_pdf_desktop import fixture, inspect


def exercise(folder):
    raw = fixture()
    source = folder / "归档 原件.pdf"
    source.write_bytes(raw)
    second = dict(action="select_pdf_page", index=1)
    order = dict(action="reorder_pdf_pages", pageOrder=[2, 0, 1])
    delete = dict(action="delete_pdf_pages", pageIndexes=[1, 0])
    rotate = dict(action="rotate_pdf_pages", pageIndexes=[2, 0], degrees=90)
    extract = dict(action="extract_pdf_pages", pageIndexes=[2, 0])
    a, b, c = inspect(raw)
    cases = []

    def check(name, steps, expected, page, depth):
        source.write_bytes(raw)
        state = desktop([source], steps)
        require(state["pdfPage"] == page and state["pdfPages"] == len(expected), f"{name} selection")
        require(state["undoDepth"] == depth and not state["dirty"], f"{name} history")
        require(inspect(source.read_bytes()) == expected, f"{name} detached content")
        reopened = reopen(source)
        require(reopened["pdfPages"] == reopened["pdfAnnotations"] == len(expected), f"{name} reopen")
        cases.append(name)
        return state

    check("selection", [second], [a, b, c], 2, 0)
    require(source.read_bytes() == raw, "Selection changed PDF")
    state = check("navigate-save-reopen", [second, SAVE], [a, b, c], 2, 0)
    require(state["saveCount"] == 1 and source.read_bytes() == raw, "Navigation rewrote PDF bytes")
    for pages in permutations(range(3)):
        state = check(f"order-{pages}", [second, dict(order, pageOrder=list(pages)), SAVE],
                      [[a, b, c][i] for i in pages], pages.index(1) + 1, int(pages != (0, 1, 2)))
        if pages == (0, 1, 2):
            require(source.read_bytes() == raw and state["saveCount"] == 1 and state["contentGen"] == state["savedGen"], "Identity reorder changed file")
    check("undo", [second, order, SAVE, UNDO, SAVE], [a, b, c], 2, 0)
    require(source.read_bytes() == raw, "Undo failed to restore exact PDF")
    check("delete-undo", [second, delete, UNDO, SAVE], [a, b, c], 2, 0)
    check("delete-redo", [second, delete, SAVE, UNDO, REDO, SAVE], [c], 1, 1)
    check("rotate", [second, rotate, SAVE, UNDO, REDO, SAVE],
          [(420, 90, ["Page 1"]), b, (422, 270, ["Page 3"])], 2, 1)
    check("after-move", [second, order, dict(delete, pageIndexes=[1]), SAVE], [c, b], 2, 2)
    other = folder / "另一个.pdf"
    other.write_bytes(raw)
    source.write_bytes(raw)
    switch = dict(action="switch_tab", index=0)
    state = desktop([source, other], [switch, second, order, dict(switch, index=1), delete, SAVE, switch, SAVE])
    require(state["pdfPage"] == 3 and inspect(source.read_bytes()) == [c, a, b]
            and inspect(other.read_bytes()) == [c], "PDF sessions shared page order")
    cases.append("two-tabs")
    source.write_bytes(raw)
    out = folder / "归档 原件-extracted.pdf"
    state = desktop([source], [rotate, extract])
    data = out.read_bytes()
    require(source.read_bytes() == raw and state["undoDepth"] == 1 and state["dirty"], "Extraction changed history")
    require(state["lastPdfExports"] == [{"path": str(out), "bytes": len(data), "sha256": sha256(data).hexdigest()}],
            "Extraction receipt")
    opened = reopen(out)
    require(opened["pdfPages"] == 2 and opened["pdfAnnotations"] == 2 and opened["pdfRotation0"] == 270
            and b"(Alpha page 2)" not in data and b"(note-2)" not in data
            and data.index(b"(note-3)") < data.index(b"(note-1)") and data.count(b"startxref") == 1,
            "Extraction order, content, and rotations")
    out.unlink()
    cases.append("extract-selected")

    def refuse(step, reason, validation=False):
        source.write_bytes(raw)
        file = folder / "操作.json"
        steps = [rotate, SAVE, step] if validation else [step]
        file.write_text(json.dumps(steps), encoding="utf-8")
        p = subprocess.run([journeys.APP, "--open", source, "--script", file, "--json"],
                           cwd=folder, capture_output=True, timeout=30)
        expected = dict(reason=reason, phase="validation" if validation else "execution", stepIndex=len(steps)-1)
        require(p.returncode == 1 and json.loads(p.stdout)["error"]["details"] == expected,
                f"Unexpected result {p.stdout[:380]!r} for {step}")
        require(source.read_bytes() == raw and not out.exists(), "Rejected step changed files")
        cases.append(f"reject-{step['action']}")

    for step in [dict(second, index=-1), dict(second, index=4096), dict(order, pageOrder=[1, 1, 0]),
                 dict(delete, pageIndexes=[]), dict(rotate, degrees=-90), dict(rotate, degrees=0),
                 dict(rotate, degrees=45), dict(extract, pageIndexes=[0.5]), dict(extract, pageIndexes=["1"]),
                 dict(extract, pageIndexes=[True]), dict(extract, pageIndexes=[0, 0]), dict(extract, pageIndexes=3)]:
        refuse(step, "invalid_script_action", True)
    for step in [dict(second, index=3), dict(delete, pageIndexes=[0, 3]), dict(order, pageOrder=[1, 2, 3]),
                 dict(rotate, pageIndexes=[0, 3]), dict(extract, pageIndexes=[1, 3])]:
        refuse(step, "invalid_page_range")
    refuse(dict(order, pageOrder=[0, 2]), "invalid_page_order")
    refuse(dict(delete, pageIndexes=[0, 2, 1]), "last_pdf_page")

    data = subprocess.run([journeys.APP, "schema", "desktop", "--json"],
                          capture_output=True, timeout=30, check=True).stdout
    variants = json.loads(data)["data"]["scriptSchema"]["items"]["oneOf"]
    for step in [second, order, delete, rotate, extract]:
        schemas = [s for s in variants if s["properties"]["action"]["const"] == step["action"]]
        require(len(schemas) == 1 and set(schemas[0]["required"]) == set(step)
                and not schemas[0]["additionalProperties"], "Missing PDF action")
        for key in ("pageIndexes", "pageOrder"):
            if key in step:
                rule = schemas[0]["properties"][key]
                require(rule["maxItems"] == 4096 and rule["uniqueItems"] and rule["items"]["maximum"] == 4095,
                        "Missing page array constraints")
    cases.append("schema")
    return cases


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    journeys.APP = parser.parse_args().app.resolve(strict=True)
    with TemporaryDirectory(prefix="koffice-pdf-") as directory:
        cases = exercise(Path(directory))
    print(json.dumps(dict(ok=True, count=len(cases), cases=cases)))
