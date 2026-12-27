"""Exercise worksheet alignment through real headless desktop pointer events."""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
from xml.etree import ElementTree as ET
from zipfile import ZipFile

SHEET = "xl/worksheets/sheet1.xml"
OTHER = "xl/worksheets/archive.xml"
STYLES = "xl/styles.xml"
MAIN = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
REL = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
UNDO = dict(action="shortcut", key="z", mods=1)
REDO = dict(action="shortcut", key="z", mods=3)
SAVE = dict(action="save")


def click(index):
    # Chinese Home ribbon at 1280 logical pixels, independent of DPR.
    return dict(action="input", type="click", x=814 + 32 * index, y=67)


def parts(path):
    with ZipFile(path) as book:
        return {key: book.read(key) for key in book.namelist()}


def write(path, data):
    with ZipFile(path, "w") as book:
        for key, value in data.items():
            book.writestr(key, value)


def seed(app, path):
    subprocess.run([app, "create", path, "--json"], check=True, capture_output=True, timeout=30)
    data = parts(path)
    data["xl/workbook.xml"] = data["xl/workbook.xml"].replace(
        b"</sheets>", b'<sheet name="Archive" sheetId="7" r:id="rId7"/></sheets>')
    data["xl/_rels/workbook.xml.rels"] = data["xl/_rels/workbook.xml.rels"].replace(
        b"</Relationships>", f'<Relationship Id="rId7" Type="{REL}/worksheet" Target="worksheets/archive.xml"/></Relationships>'.encode())
    data["[Content_Types].xml"] = data["[Content_Types].xml"].replace(
        b"</Types>", (f'<Override PartName="/{OTHER}" ContentType="application/vnd.openxmlformats-officedocument.'
                      'spreadsheetml.worksheet+xml"/></Types>').encode())
    data[OTHER] = (f'<worksheet xmlns="{MAIN}"><sheetData><row r="1"><c r="A1" s="1"><v>42</v></c>'
                   '</row></sheetData></worksheet>').encode()
    data[SHEET] = (f'<worksheet xmlns="{MAIN}" xmlns:ext="urn:office-example"><sheetData>'
                   '<row r="1" ht="47" customHeight="1">'
                   '<c r="A1" s="1" t="inlineStr"><is><t>Alpha</t></is></c>'
                   '<c r="B1" s="2" ext:tag="keep"><v>0.125</v></c>'
                   '<c r="C1"><f>B1*8</f><v>1</v></c></row></sheetData></worksheet>').encode()
    target = data[STYLES].index(b"<cellXfs")
    end = data[STYLES].index(b"</cellXfs>", target)
    xfs = (b'<cellXfs count="3"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'
           b'<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1">'
           b'<alignment vertical="top" wrapText="1"/><protection locked="0"/></xf>'
           b'<xf numFmtId="10" applyNumberFormat="1" fontId="0" fillId="0" borderId="0" xfId="0">'
           b'<alignment vertical="center"/></xf>')
    data[STYLES] = data[STYLES][:target] + xfs + data[STYLES][end:]
    write(path, data)
    return data


def run(app, path, actions, *, dpr=1, reject=False):
    script = path.with_suffix(".actions.json")
    script.write_text(json.dumps(actions), encoding="utf-8")
    image = path.with_suffix(".png")
    proc = subprocess.run([app, "--open", path, "--width", "1280", "--height", "468", "--locale", "zh-CN",
                           "--theme", "light", "--dpr", str(dpr), "--script", script, "--headless-capture", image],
                          capture_output=True, timeout=30)
    if reject:
        assert proc.returncode == 1 and b"scripted UI journey execution failed" in proc.stderr, proc
        return
    assert proc.returncode == 0, proc.stderr
    return json.loads(proc.stdout), image.read_bytes()


def cells(data):
    return {e.attrib["r"]: e for e in ET.fromstring(data[SHEET]).iter(f"{{{MAIN}}}c")}


def xfs(data):
    return ET.fromstring(data[STYLES]).find("{*}cellXfs")


def style(data, addr):
    return xfs(data)[int(cells(data)[addr].get("s", "0"))]


def check_inheritance(app, folder, source):
    # The B column supplies a percentage, the third row a wrapped top style.
    # D3 explicitly opts out, and B4 has a direct style despite both defaults.
    data = dict(source)
    data[SHEET] = (f'<worksheet xmlns="{MAIN}"><cols><col min="2" max="2" style="2" width="16"/></cols>'
                   '<sheetData><row r="2"><c r="A2"><v>10</v></c></row>'
                   '<row r="3" s="1" customFormat="1"><c r="D3" s="0"><v>11</v></c></row>'
                   '<row r="4" s="1" customFormat="true"><c r="B4" s="2"><v>0.25</v></c></row>'
                   '</sheetData></worksheet>').encode()
    for desktop in (True, False):
        path = folder / ("inherited desktop.xlsx" if desktop else "inherited cli.xlsx")
        write(path, data)
        for target, row, col, width in (("A2:B2", 1, 0, 2), ("C3:D3", 2, 2, 2), ("B4", 3, 1, 1)):
            if desktop:
                area = dict(action="select_range", row=row, col=col, rows=1, cols=width)
                state, _ = run(app, path, [area, click(2), SAVE])
                assert state["undoDepth"] == 1 and not state["dirty"]
            else:
                subprocess.run([app, "set", path, "/Sheet1/" + target, "--align", "right", "--json"],
                               check=True, capture_output=True, timeout=30)
        saved = parts(path)
        for key, number in (("A2", "0"), ("B2", "10"), ("C3", "0"), ("D3", "0"), ("B4", "10")):
            xf = style(saved, key)
            assert xf.get("numFmtId") == number, (desktop, key, xf.attrib)
            assert xf.find("{*}alignment").get("horizontal") == "right"
        assert style(saved, "C3").find("{*}alignment").get("wrapText") == "1"
        assert style(saved, "D3").find("{*}alignment").get("wrapText") is None
        assert style(saved, "B4").find("{*}alignment").get("wrapText") is None
        assert saved[OTHER] == data[OTHER]
        # The two different defaults meet only at an unstyled B3. Reject the
        # whole selection and leave the file unmodified.
        before = path.read_bytes()
        if desktop:
            area = dict(action="select_range", row=2, col=0, rows=1, cols=2)
            run(app, path, [area, click(1), SAVE], reject=True)
        else:
            proc = subprocess.run([app, "set", path, "/Sheet1/A3:B3", "--align", "center", "--json"],
                                  capture_output=True, timeout=30)
            assert proc.returncode == 1 and not json.loads(proc.stdout or proc.stderr)["ok"]
        assert path.read_bytes() == before


def check_format_dialog(app, initial, work, data):
    def press(key, mods=0):
        return dict(action="input", type="key", key=key, mods=mods)

    def point(x, y):
        return dict(action="input", type="click", x=x, y=y)

    show, close = point(970, 96), point(790, 163)
    area = dict(action="select_range", row=0, col=0, rows=2, cols=3)
    for dpr in (1, 2):
        shutil.copyfile(initial, work)
        for start in (show, press("1", 1), press("1", 2)):
            state, _ = run(app, work, [start], dpr=dpr)
            assert state["dialog"] == 5 and not state["dirty"]
        for stop in (close, press("Escape"), (press("Tab", 4), press("Enter"))):
            steps = list(stop) if isinstance(stop, tuple) else [stop]
            state, _ = run(app, work, [show, point(210, 190), press("s", 1),
                                       *steps, press("Enter")], dpr=dpr)
            assert state["dialog"] == 5 and state["saveCount"] == state["undoDepth"] == 0, state
        run(app, work, [show, SAVE], reject=True)
        assert work.read_bytes() == initial.read_bytes()
    for i, value in enumerate(("left", "center", "right", "top", "center", "bottom")):
        shutil.copyfile(initial, work)
        # Compare the dialog with the independent six quick actions, including
        # cells whose inherited styles differ and blank cells in the selection.
        quick = [area, click(i), SAVE]
        run(app, work, quick)
        expected = parts(work)
        for steps in ([show, point(514 + 124*(i%3), 220 + 72*(i//3))],
                      [press("1", 1), *([press("Tab")] * i), press("Enter")]):
            shutil.copyfile(initial, work)
            state, _ = run(app, work, [area, *steps, UNDO, REDO, SAVE])
            assert state["dialog"] == 0 and state["saveCount"] == state["undoDepth"] == 1, state
            actual = parts(work)
            assert actual == expected and actual[OTHER] == data[OTHER]
            for cell in ("A1", "B1", "C1", "A2", "B2", "C2"):
                alignment = style(actual, cell).find("{*}alignment")
                assert alignment.get("horizontal" if i < 3 else "vertical") == value
            reopened, _ = run(app, work, [])
            assert reopened["dialog"] == 0 and not reopened["dirty"]


def check(app, folder):
    initial = folder / "原件 1.xlsx"
    data = seed(app, initial)
    old = initial.read_bytes()
    check_inheritance(app, folder, data)
    work = folder / "对齐 2.xlsx"
    shutil.copyfile(initial, work)
    check_format_dialog(app, initial, work, data)
    shutil.copyfile(initial, work)
    original = run(app, work, [])[1]
    for i, value in enumerate(("left", "center", "right", "top", "center", "bottom")):
        shutil.copyfile(initial, work)
        actions = [click(5)] if i == 3 else []
        state, painted = run(app, work, [*actions, click(i), click(i), SAVE], dpr=2)
        assert state["undoDepth"] == 1+len(actions) and not state["dirty"], (i, state)
        assert run(app, work, [], dpr=2)[1] == painted
        saved = parts(work)
        assert saved[OTHER] == data[OTHER]
        alignment = style(saved, "A1").find("{*}alignment")
        assert alignment.get("horizontal" if i < 3 else "vertical") == value
        assert alignment.get("wrapText") == "1" and style(saved, "A1").find("{*}protection").get("locked") == "0"
    shutil.copyfile(initial, work)
    state, restored = run(app, work, [click(2), UNDO])
    assert not state["dirty"] and state["redoDepth"] == 1 and restored == original
    assert work.read_bytes() == old
    # Include both populated and empty cells. Value edits must retain the
    # format in either order, and the formula cache must follow the edit.
    selection = dict(action="select_range", row=0, col=0, rows=2, cols=3)
    first = dict(action="set_cell", row=0, col=1, number="0.5")
    last = dict(action="set_cell", row=1, col=1, text="New")
    state, _ = run(app, work, [first, selection, click(1), UNDO, REDO, SAVE])
    assert state["undoDepth"] == 2 and state["rangeRow"] == 1 and state["rangeCol"] == 2
    middle = parts(work)
    assert style(middle, "A1").find("{*}alignment").get("vertical") == "top"
    assert style(middle, "B1").find("{*}alignment").get("vertical") == "center"
    for cell in ("A1", "B1", "C1", "A2", "B2", "C2"):
        assert style(middle, cell).find("{*}alignment").get("horizontal") == "center", cell
    state, _ = run(app, work, [selection, click(5), last, SAVE, UNDO, UNDO, REDO, REDO])
    assert state["undoDepth"] == 2 and not state["dirty"]
    final = parts(work)
    assert set(final) == set(data)
    for key in data:
        if key not in (SHEET, STYLES):
            assert final[key] == data[key], key
    assert [ET.tostring(x) for x in xfs(final)[:3]] == [ET.tostring(x) for x in xfs(data)]
    assert style(final, "B1").get("numFmtId") == "10"
    assert cells(final)["B1"].get("{urn:office-example}tag") == "keep"
    assert cells(final)["C1"].findtext("{*}f") == "B1*8"
    assert float(cells(final)["C1"].findtext("{*}v")) == 4.0
    assert cells(final)["B2"].findtext("{*}is/{*}t") == "New"
    for cell in ("A1", "B1", "C1", "A2", "B2", "C2"):
        alignment = style(final, cell).find("{*}alignment")
        assert alignment.get("horizontal") == "center" and alignment.get("vertical") == "bottom"
    state, _ = run(app, work, [selection, click(1), click(5)])
    assert state["undoDepth"] == 0 and not state["dirty"]
    state, _ = run(app, work, [dict(action="switch_sheet", index=1), click(2), SAVE])
    assert state["activeSheet"] == 1 and parts(work)[SHEET] == final[SHEET]
    assert initial.read_bytes() == old
    protected = dict(data)
    protected[SHEET] = data[SHEET].replace(b"</worksheet>", b'<sheetProtection sheet="1"/></worksheet>')
    write(work, protected)
    previous = work.read_bytes()
    run(app, work, [click(2), SAVE], reject=True)
    assert work.read_bytes() == previous
    csv = work.with_suffix(".csv")
    csv.write_bytes(b"1,2\n")
    run(app, csv, [click(2), SAVE], reject=True)
    assert csv.read_bytes() == b"1,2\n"


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True, type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="koffice-alignment-") as folder:
        check(args.app.resolve(), Path(folder))
    print("XLSX desktop alignment, history, protected sheets and package checks passed")
