"""Check discovery, validation and saved style for a selected desktop DOCX paragraph."""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

import aster_journeys as journeys
from aster_journeys import desktop, fixtures, require
from test_aster_cell_styles import invoke
from test_aster_paragraph_reset import P, fixture
from test_aster_word_parts import DOC, entries, write
from test_word_desktop import REDO, UNDO
from test_word_desktop_headings import SELECT, TITLE, button
from toolchain import aster_office_baseline


SAVE = {"action": "save"}


def heading(level):
    return {"action": "set_heading", "level": level}


def run(app, root):
    ref = aster_office_baseline()
    raw = subprocess.check_output([app, "schema", "--json"], cwd=root, timeout=30)
    variants = json.loads(raw)["data"]["desktop"]["scriptSchema"]["items"]["oneOf"]
    variant, = (v for v in variants if v["properties"]["action"]["const"] == "set_heading")
    require(not variant["additionalProperties"] and set(variant["required"]) == {"action", "level"}
            and variant["properties"]["level"] == {"type": "integer", "minimum": 0, "maximum": 3},
            "set_heading action schema")
    path = root / "标题 action.docx"
    original = entries(fixture(ref, root))
    base = {**original, DOC: original[DOC].replace(TITLE, b"", 1)}
    write(path, base)
    require("headingLevel" not in desktop([path], []), "reported a style with no selection")
    require(desktop([path], [SELECT])["headingLevel"] == 0, "ordinary paragraph")
    rounds = 0
    for events, level, undo, redo in [
        ([heading(1)], 1, 1, 0),
        ([heading(2), heading(2)], 2, 1, 0),
        ([heading(3), UNDO], 0, 0, 1),
        ([button(1), heading(3), UNDO], 1, 1, 1),
        ([button(2), heading(3), UNDO, REDO], 3, 2, 0),
        ([heading(1), heading(0)], 0, 2, 0),
    ]:
        write(path, base)
        state = desktop([path], [SELECT, *events, SAVE])
        require((state["headingLevel"], state["undoDepth"], state["redoDepth"]) == (level, undo, redo),
                "selection history")
        require((state["anchorByte"], state["caretByte"]) == (SELECT["start"], SELECT["end"]),
                "selection moved")
        require(desktop([path], [SELECT])["headingLevel"] == level, "reopened style")
        node = invoke(ref, "get", path, P)["node"]
        require(node["text"] == "ABCDEFGHI" and node.get("style") == (f"Heading{level}" if level else None),
                "Aster readback")
        rounds += 1

    failures = 0

    def reject(steps, phase, reason, index):
        nonlocal failures
        before = path.read_bytes()
        script = root / "steps.json"
        script.write_text(json.dumps(steps), encoding="utf-8")
        result = subprocess.run([app, "--open", path, "--script", script, "--json"], cwd=root,
                                capture_output=True, timeout=30)
        require(result.returncode == 1 and path.read_bytes() == before, "rejected action wrote a file")
        error = json.loads(result.stdout)["error"]
        require(error["code"] == "use.office.script_failed" and error["details"] ==
                dict(phase=phase, reason=reason, stepIndex=index), str(error))
        failures += 1

    # A malformed later action must fail before the preceding save runs.
    write(path, base)
    for invalid in [heading(-1), heading(4), heading(1.5), heading("1"), heading(True), heading(None),
                    {"action": "set_heading"}, {**heading(1), "paragraph": 2}]:
        reject([SELECT, heading(3), SAVE, invalid], "validation", "invalid_script_action", 3)
    reject([heading(1), SAVE], "execution", "invalid_heading_selection", 0)
    reject([SELECT, {"action": "ime_start"}, heading(2), SAVE], "execution", "invalid_heading_selection", 2)
    for doc in (original[DOC], original[DOC].replace(TITLE, b"<w:numPr/>", 1),
                original[DOC].replace(TITLE, b'<w:outlineLvl w:val="1"/>', 1)):
        write(path, {**base, DOC: doc})
        require("headingLevel" not in desktop([path], [SELECT]), "unsupported style reported as normal")
        reject([SELECT, heading(2), SAVE], "execution", "invalid_docx_edit", 1)

    styles = base["word/styles.xml"].replace(b'w:styleId="Normal"', b'w:styleId="Custom"', 1)
    require(styles != base["word/styles.xml"], "missing default style")
    write(path, {**base, "word/styles.xml": styles})
    append = dict(action="type_text", text="A new paragraph")
    added = dict(action="select_text", paragraph=2, start=0)
    for steps in [[SELECT], [append, added], [append, UNDO, REDO, added, SAVE], [added]]:
        require("headingLevel" not in desktop([path], steps), "custom default reported as normal")

    other = root / "other.docx"
    fixtures.make_docx(other, ["Other"])
    write(path, base)
    switch = {"action": "switch_tab", "index": 0}
    select_other = dict(action="select_text", paragraph=1, start=1)
    first = [select_other, heading(1), switch, SELECT, heading(2)]
    require(desktop([path, other], first)["headingLevel"] == 2, "active document heading")
    require(desktop([path, other], first + [{**switch, "index": 1}])["headingLevel"] == 1, "other document heading")
    return dict(roundTrips=rounds, rejected=failures, tabStates=2, customStyleStates=4)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    args = parser.parse_args()
    journeys.APP = args.app.resolve(strict=True)
    with TemporaryDirectory(prefix="heading action ") as folder:
        print(json.dumps(run(journeys.APP, Path(folder).resolve())))
