"""Check native desktop receipts against the published KOffice schemas."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

import gate_collaboration as rooms
from aster_journeys import require
from generate_fixtures import make_docx
from response_schema import matches
from test_pdf_desktop import fixture


def exercise(app, folder):
    def call(*args, code=0):
        result = subprocess.run([app, *args], cwd=folder, capture_output=True, timeout=30)
        require(result.returncode == code, f"Unexpected return code {result.returncode}: {result.stderr[:150]}")
        return result.stdout

    topic = json.loads(call("schema", "desktop", "--json"))["data"]
    state, failure = topic["stateSchema"], topic["scriptErrorSchema"]
    require(topic == json.loads(call("schema", "--json"))["data"]["desktop"], "Root desktop schema differs")
    require(topic == json.loads(call("schema", "desktop")), "Bare schema differs")
    for args in [("help", "desktop"), ("--open", "none", "--help")]:
        require(json.loads(call(*args, "--json"))["data"] == topic, f"Different help JSON for {args}")
        help_text = call(*args)
        require(help_text.strip() in call("--help"), "Desktop topic missing in main help")
        require(all(key in help_text for key in (b"stateSchema", b"scriptSchema", b"scriptErrorSchema")), "Help")
    steps = topic["scriptSchema"]["items"]["oneOf"]
    for action, key, lo, hi in (("open_dialog", "kind", 1, 6), ("open_pane", "pane", 1, 3),
                                 ("select_text", "paragraph", 1, 4294967295),
                                 ("select_range", "rows", 1, 1024), ("fill_range", "cols", 1, 1024),
                                 ("shortcut", "mods", 0, 7), ("input", "mods", 0, 15)):
        rule, = [step for step in steps if step["properties"]["action"]["const"] == action and
                 (action != "input" or step["properties"]["type"]["const"] == "key")]
        field = rule["properties"][key]
        require(matches(field, lo) and matches(field, hi), (action, field))
        require(not matches(field, lo-1) and not matches(field, hi+1), (action, field))
        if action == "select_text":
            require(key in rule["required"], "A text selection needs a paragraph")
    cases = ["discovery"]
    fields = set()

    def check(label, data):
        require(matches(state, data), f"Unexpected {label} state {data}")
        require(not matches(state, dict(data, invented=True)), "Unknown property")
        fields.update(data)
        cases.append(label)

    def run(name, file, actions):
        script.write_text(json.dumps(actions), encoding="utf-8")
        args = ("--open", file, "--script", script, "--output-state", receipt)
        data = json.loads(call(*args, "--json"))["data"]
        require(data == json.loads(receipt.read_bytes()), "State file differs from data")
        check(name, data)
        return data

    script = folder / "steps.json"
    receipt = folder / "receipt.json"
    for file in ("draft.docx", "grid.xlsx", "talk.pptx"):
        call("create", file, "--json")
    run("document", "draft.docx", [{"action": "type_text", "text": "Review"}])
    default = run("overlay-defaults", "draft.docx", [{"action": "open_pane"}, {"action": "open_dialog"}])
    require((default["pane"], default["dialog"]) == (2, 1), default)
    explicit = run("overlay-explicit", "draft.docx", [{"action": "open_pane", "pane": 3},
                                                      {"action": "open_dialog", "kind": 6}])
    require((explicit["pane"], explicit["dialog"]) == (3, 6), explicit)
    make_docx(folder / "heading.docx", ["Heading"])
    selected = run("selected-heading", "heading.docx", [{"action": "select_text", "paragraph": 1, "start": 0}])
    require(selected["headingLevel"] == 0, "Expected ordinary paragraph")
    require(not matches(state, dict(selected, headingLevel=4)), "Unexpected heading level")
    proofing = run("proofing", "heading.docx", [
        {"action": "select_text", "paragraph": 1, "start": 1, "end": 5},
        {"action": "input", "type": "click", "x": 1038, "y": 785}])
    require(proofing["dialog"] == 7 and proofing["proofingExpanded"] and proofing["proofingFocus"] == 0,
            "Expected language picker")
    require(not matches(state, dict(selected, proofingFocus=0)), "Inactive proofing leaked focus")
    require(not matches(state, dict(proofing, proofingExpanded=1)), "Invalid menu state")
    grid = run("spreadsheet", "grid.xlsx", [{"action": "select_cell", "row": 4, "col": 2}])
    require((grid["activeRow"], grid["activeCol"]) == (4, 2), "Spreadsheet offsets")
    blank = run("empty-presentation", "talk.pptx", [])
    require(not blank["deckSlides"] and "slideView" not in blank, "No active slide")
    talk = run("presentation", "talk.pptx", [{"action": "add_slide", "text": "Slide"},
                                              {"action": "set_slide_view", "mode": "sorter"}])
    require(talk["slideView"] == "sorter" and type(talk["slideClipboard"]) is bool, "Slide view")
    md = folder / "笔记 text.md"
    md.write_text("# Title\n", encoding="utf-8")
    note = run("markdown", md, [])
    require(note["tabs"][0]["path"] == str(md) and note["tabs"][0]["name"] == md.name, "Tab identity")
    for invalid in ([], [dict(note["tabs"][0], index=-1)], [dict(note["tabs"][0], dirty=0)],
                    [dict(note["tabs"][0], extra="x")], [{"name": md.name}]):
        require(not matches(state, dict(note, tabs=invalid)), "Invalid tab receipt")
    require(json.loads(call("--open", md, "--script", script)) == note, "Plain output differs")
    require(not matches(state, dict(note, headingLevel=0)), "Word heading on Markdown")
    require(not matches(state, dict(note, pdfPage=1)), "PDF fields on Markdown")
    require(not matches(state, {k: v for k, v in talk.items() if k != "slideClipboard"}), "Clipboard missing")
    pdf = folder / "pages.pdf"
    pdf.write_bytes(fixture())
    draft = run("pdf-selection", pdf, [dict(action="input", type="text", text="甲📋B"),
                                       dict(action="input", type="key", key="ArrowLeft", mods=4)])
    positions = ("pdfTextBytes", "pdfAnchorByte", "pdfCaretByte")
    require(tuple(draft[k] for k in positions) == (8, 8, 7) and draft["dirty"], draft)
    for k in positions:
        require(not matches(state, {name: val for name, val in draft.items() if name != k}), k)
        require(not matches(state, dict(draft, **{k: 257})), k)
        require(not matches(state, dict(note, **{k: 0})), k)
    require(not matches(state, dict(draft, pdfEditing=0)), "Inactive annotation exposed a caret")
    require(pdf.read_bytes() == fixture(), "Selection wrote a PDF")
    for action, size in (("extract_pdf_page", 1), ("split_pdf_after_page", 2)):
        data = run(action, pdf, [{"action": action}])
        exports = data["lastPdfExports"]
        require(len(exports) == size and sum(e["bytes"] for e in exports) == data["lastPdfExportBytes"], action)
        for entry in exports:
            raw = (folder / entry["path"]).read_bytes()
            require(len(raw) == entry["bytes"] and sha256(raw).hexdigest() == entry["sha256"], "File receipt")
    for bad in [[], exports * 2, [dict(exports[0], bytes=0)], [dict(exports[0], sha256="G" * 64)]]:
        require(not matches(state, dict(data, lastPdfExports=bad)), "Invalid exports accepted")

    rooms.GUI = app
    room_dir = folder / "room"
    room_dir.mkdir(mode=0o700)
    room = rooms.Room(room_dir, md)
    with room.serving():
        actions = [rooms.submission("md", 1), {"action": "restore_version", "version": 0}]
        connected, _ = room.client("owner", actions, "snapshot")
        check("room", connected)
        require(connected["room"]["versions"][-1]["restoredFrom"] == 0, "Room restore")
    require(fields == state["properties"].keys(), f"State fields not observed {state['properties'].keys() - fields}")

    for phase, src, reason, index in (
        ("validation", "[] trailing", "invalid_script", None),
        ("validation", '[{"action":"save"},{"action":"unknown"}]', "invalid_script_action", 1),
        ("execution", '[{"action":"switch_sheet","index":99}]', "invalid_sheet", 0),
    ):
        script.write_text(src, encoding="utf-8")
        error = json.loads(call("--open", "grid.xlsx", "--script", script, "--json", code=1))
        require(matches(failure, error), f"Unexpected error {error}")
        expected = dict(phase=phase, reason=reason)
        if index is not None:
            expected["stepIndex"] = index
        require(error["error"]["details"] == expected, f"Wrong step {error}")
        require(not matches(failure, dict(error, ok=True)), "Error accepted a success")
        cases.append(reason)
    return dict(ok=True, fields=len(fields), count=len(cases), cases=cases)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path)
    with TemporaryDirectory(prefix="koffice-state-") as work:
        print(json.dumps(exercise(parser.parse_args().app.resolve(strict=True), Path(work))))
