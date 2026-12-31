"""Verify native spreadsheet input, viewport hit tests and persisted target cells."""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET

from toolchain import aster_office_baseline
from test_sheet_alignment import MAIN, SHEET, OTHER, SAVE, UNDO, REDO, parts, run, seed, write


SHIFT = 4
PANE = (b'<sheetViews><sheetView workbookViewId="0"><pane xSplit="1" ySplit="1" '
        b'topLeftCell="B2" activePane="bottomRight" state="frozen"/></sheetView></sheetViews>')
COLUMNS = b'<cols><col min="2" max="2" hidden="1"/><col min="3" max="3" width="18" customWidth="1"/></cols>'


def arrow(direction, mods=0):
    return dict(action="input", type="key", key="Arrow" + direction, mods=mods)


def wheel(delta, mods=0):
    return dict(action="input", type="wheel", deltaY=delta, mods=mods, x=180, y=300)


def click(x, y):
    return dict(action="input", type="click", x=x, y=y)


def main():
    cli = argparse.ArgumentParser()
    cli.add_argument("--app", type=Path, required=True)
    cli.add_argument("--aster", type=Path)
    args = cli.parse_args()
    with TemporaryDirectory(prefix="sheet-scroll-") as directory:
        path = Path(directory) / "导览 试算.xlsx"
        data = seed(args.app, path)
        data[SHEET] = data[SHEET].replace(b"<sheetData>", PANE + COLUMNS + b"<sheetData>").replace(
            b"</sheetData>", b'<row r="2" hidden="1"/><row r="50"><c r="T50"><f>A1</f></c></row></sheetData>')
        write(path, data)
        before = path.read_bytes()

        def check(events, anchor, endpoint=None, dpr=1):
            state, _ = run(args.app, path, events, dpr=dpr)
            assert (state["activeRow"], state["activeCol"]) == anchor, (events, state)
            assert (state["rangeRow"], state["rangeCol"]) == (endpoint or anchor), (events, state)
            assert state["undoDepth"] == 0 and not state["dirty"], state

        forward = [arrow("Right"), arrow("Down")]
        check(forward, (2, 2))
        check(forward + [arrow("Left"), arrow("Up")], (0, 0))
        check([arrow("Right", SHIFT), arrow("Down", SHIFT)], (0, 0), (2, 2))
        hidden = dict(action="select_cell", row=1, col=1)
        check([hidden], (1, 1))
        for direction, destination in (("Up", (0, 2)), ("Down", (2, 2)), ("Left", (2, 0)), ("Right", (2, 2))):
            check([hidden, arrow(direction)], destination)
        check([click(180, 300)], (5, 2))
        check([wheel(-100), click(180, 300)], (9, 2))
        check([wheel(-100), wheel(100), click(180, 300)], (5, 2))
        check([wheel(-97, SHIFT), click(180, 300)], (5, 3))
        far = dict(action="select_cell", row=49, col=19)
        # The current 468px shell reserves the sheet-tab strip through y=404.
        # Keep these hits inside the last visible grid band.
        check([far, click(1200, 400)], (49, 19), dpr=2)
        check([far, click(62, 400)], (49, 0))
        check([far, click(1200, 175)], (0, 19))
        check([far, click(62, 175)], (0, 0))
        change = [dict(action="switch_sheet", index=i) for i in (1, 0)]
        check([far, arrow("Right", SHIFT), *change], (49, 19), (49, 20))
        check([far, *change, click(1200, 421)], (49, 19))
        assert path.read_bytes() == before

        # Hit S50 next to the offscreen formula, then exercise real history and save.
        events = [far, click(1100, 400), dict(action="input", type="ime_commit", text="检查"), UNDO, REDO, SAVE]
        state, _ = run(args.app, path, events)
        assert state["saveCount"] == 1 and not state["dirty"]
        after = parts(path)
        assert after.keys() == data.keys()
        assert [key for key in after if after[key] != data[key]] == [SHEET]
        assert PANE + COLUMNS in after[SHEET] and b'<row r="2" hidden="1"/>' in after[SHEET]
        root = ET.fromstring(after[SHEET])
        assert root.find(f".//{{{MAIN}}}c[@r='T50']/{{{MAIN}}}f").text == "A1"
        check([far, click(1100, 400)], (49, 18))
        for reader in (args.app, args.aster or aster_office_baseline()):
            response = subprocess.run([reader, "get", path, "/Sheet1/S50", "--json"],
                                      capture_output=True, check=True, timeout=30)
            assert json.loads(response.stdout)["data"]["node"]["text"] == "检查"
        # Neither opening nor changing sheets should park the cursor in a hidden band.
        data[SHEET] = data[SHEET].replace(b'<row r="1" ht=', b'<row r="1" hidden="1" ht=')
        data[OTHER] = data[OTHER].replace(b"<sheetData>", b'<cols><col min="1" max="2" hidden="1"/></cols><sheetData>')
        write(path, data)
        check([dict(action="switch_sheet", index=1)], (0, 2))
        check([arrow("Right")], (2, 2))
        check([arrow("Left")], (2, 0))
        data[SHEET] = data[SHEET].replace(COLUMNS, b'<cols><col min="1" max="16384" hidden="1"/></cols>')
        write(path, data)
        before = path.read_bytes()
        for direction in ("Up", "Down", "Left", "Right"):
            run(args.app, path, [arrow(direction), SAVE], reject=True)
            result = subprocess.run([args.app, "--open", path, "--script", path.with_suffix(".actions.json"), "--json"],
                                    capture_output=True, timeout=30)
            assert result.returncode == 1 and not result.stderr, result
            error = json.loads(result.stdout)["error"]
            assert error["code"] == "use.office.script_failed", error
            assert error["details"] == {"phase": "execution", "stepIndex": 0, "reason": "no_visible_cell"}, error
            assert path.read_bytes() == before
    print("OK: grid navigation, hidden bands, frozen panes, scroll, sheet switching and dual reopen")


if __name__ == "__main__":
    main()
