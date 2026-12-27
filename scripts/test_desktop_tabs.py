"""Exercise visible file tabs, keyboard navigation and machine-readable per-file state."""
import argparse
import json
from pathlib import Path
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory

from aster_journeys import REDO, SAVE, UNDO, require
from generate_fixtures import make_docx, make_pptx, make_xlsx
from response_schema import matches
from test_pdf_desktop import fixture


def exercise(app, folder):
    def call(*args, code=0):
        proc = subprocess.run([app, *args, "--json"], cwd=folder, capture_output=True, timeout=30)
        require(proc.returncode == code, f"{args} {proc.stdout[:500]} {proc.stderr[:200]}")
        return json.loads(proc.stdout)

    schema = call("schema", "desktop")["data"]
    cases = []
    if sys.platform == "darwin":
        probe = folder / "tab-keys"
        source = Path(__file__).resolve().parent / "native/tab_keys.m"
        subprocess.run(["clang", "-fobjc-arc", "-fmodules", source, "-o", probe], check=True, timeout=120)
        subprocess.run([probe], check=True, timeout=30)
        cases.append("macOS-key-events")
    names = ["计划 A.xlsx", "draft.docx", "slides.pptx", "预览.pdf", "会议记录和下周计划 e\u0301.md"]
    surfaces = ["spreadsheet", "document", "presentation", "pdf", "markdown"]
    make_xlsx(folder / names[0], [["A", "B"]])
    make_docx(folder / names[1], ["Text"])
    make_pptx(folder / names[2], ["Title"])
    (folder / names[3]).write_bytes(fixture())
    (folder / names[4]).write_bytes(b"# Notes\n")
    original = [(folder / name).read_bytes() for name in names]
    opens = [arg for name in names for arg in ("--open", name)]
    steps = folder / "actions.json"
    state = folder / "state.json"

    def run(label, actions, active, *, width=900, indexes=range(5), dpr=None, reason=None):
        steps.write_text(json.dumps(actions), encoding="utf-8")
        args = [*opens, "--script", steps, "--output-state", state, "--width", str(width), "--height", "480"]
        if dpr:
            png = folder / f"{label}.png"
            args.extend(["--dpr", str(dpr), "--headless-capture", png])
        state.unlink(missing_ok=True)
        reply = call(*args, code=1 if reason else 0)
        cases.append(label)
        if reason:
            error = reply["error"]["details"]
            require(matches(schema["scriptErrorSchema"], reply), (label, reply))
            require(error["reason"] == reason and error["stepIndex"] == len(actions)-1, (label, error))
            require(not state.exists(), label)
            return
        data = reply["data"]
        require(matches(schema["stateSchema"], data), (label, data))
        require(data == json.loads(state.read_bytes()), label)
        require(data["activeTab"] == active and data["tabCount"] == len(indexes), (label, data))
        tabs = data["tabs"]
        actual = [(t["index"], t["path"], t["name"], t["surface"]) for t in tabs]
        require(actual == [(i, names[i], names[i], surfaces[i]) for i in indexes], (label, actual))
        current = next(t for t in tabs if t["index"] == active)
        for key in ("dirty", "surface", "path", "undoDepth", "redoDepth"):
            require(current[key] == data[key], (label, key, data))
        if dpr:
            require(struct.unpack_from(">II", png.read_bytes(), 16) == (width*dpr, 480*dpr), label)
        return data

    def click(x):
        return dict(action="input", type="click", x=x, y=464)

    def close(i):
        return dict(action="close_tab", index=i)

    switch = dict(action="switch_tab", index=0)
    next_tab = dict(action="input", type="key", key="Tab", mods=2)
    previous = dict(next_tab, mods=6)
    run("initial", [], 4, dpr=1)
    for i in range(5):
        run(f"click-{i}", [click(i*180+65)], i)
    run("cycle-first", [next_tab], 0)
    run("cycle-last", [switch, previous], 4)
    run("logical-next", [dict(action="shortcut", key="Tab")], 0)
    run("logical-previous", [dict(action="shortcut", key="Tab", mods=3)], 3)
    run("narrow-right", [click(359)], 0, width=375)
    run("narrow-left", [click(16)], 3, width=375)
    run("narrow-active", [dict(action="toggle_theme"), click(90)], 3, width=375, dpr=2)
    run("after-resize", [dict(action="input", type="resize", x=375, y=480), click(91)], 3)
    run("composition", [dict(action="ime_start"), next_tab], None, reason="action_failed")
    run("composition-end", [dict(action="ime_start"), dict(action="ime_cancel"), previous], 3)
    run("unavailable", [close(1), dict(switch, index=1)], None, reason="invalid_tab")
    run("sparse", [close(1), close(3), switch, click(232)], 2, indexes=[0, 2, 4])
    run("sparse-cycle", [close(1), close(3), switch, next_tab], 2, indexes=[0, 2, 4])
    run("close-current", [close(4)], 0, indexes=range(4))
    run("single-left", [close(i) for i in range(4)], 4, indexes=[4], dpr=1)
    run("last-file", [close(i) for i in range(5)], None, reason="last_tab_close_blocked")
    edit = [switch, dict(action="select_cell", row=3, col=2), dict(action="input", type="text", text="42")]
    run("protected", [*edit, close(0)], None, reason="dirty_tab_close_blocked")
    run("protected-inactive", [*edit, next_tab, close(0)], None, reason="dirty_tab_close_blocked")
    run("discard", [*edit, dict(close(0), confirmDiscard=True)], 1, indexes=range(1, 5))
    via_tab = [*edit, click(232)]
    data = run("dirty", via_tab, 1, dpr=2)
    require([t["dirty"] for t in data["tabs"]] == [True, False, False, False, False], data)
    require(data["tabs"][0]["undoDepth"] == 1, data)
    undo = [*via_tab, previous, UNDO, next_tab]
    data = run("undo", undo, 1)
    require(not data["tabs"][0]["dirty"] and data["tabs"][0]["redoDepth"] == 1, data)
    require(all((folder / file).read_bytes() == original[i] for i, file in enumerate(names)), "Unexpected save")
    data = run("save", [*undo, previous, REDO, SAVE, next_tab], 1)
    require(not any(t["dirty"] for t in data["tabs"]), data)
    require((folder / names[0]).read_bytes() != original[0], "Expected changed spreadsheet")
    require(all((folder / names[i]).read_bytes() == original[i] for i in range(1, 5)), "Wrong file written")
    return dict(ok=True, count=len(cases), cases=cases)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    with TemporaryDirectory(prefix="KOffice 多个文件 ") as work:
        print(json.dumps(exercise(parser.parse_args().app.resolve(strict=True), Path(work))))
