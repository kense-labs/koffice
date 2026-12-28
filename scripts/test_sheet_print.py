"""Exercise large local XLSX edits across print ranges and manual page breaks."""
from pathlib import Path
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET
from zipfile import ZipFile
import json
import subprocess
import time

from generate_fixtures import XL_NS, make_xlsx, write_zip
from toolchain import ROOT

BOOK = "xl/workbook.xml"
SHEET = "xl/worksheets/sheet1.xml"
NS = "{" + XL_NS + "}"
ROWS = 10000
COLUMNS = "ABCDEFGHIJ"
AREA = "'季度 预算'!$B$2:$J$10000"
TITLES = "'季度 预算'!$1:$1,'季度 预算'!$A:$A"
NAMES = (f'<definedNames><definedName name="_xlnm.Print_Area" localSheetId="0">{AREA}</definedName>'
         f'<definedName name="_xlnm.Print_Titles" localSheetId="0">{TITLES}</definedName></definedNames>')
PRINT = ('<printOptions horizontalCentered="1" gridLines="1"/>'
         '<pageMargins left="0.5" right="0.5" top="0.75" bottom="0.75" header="0.3" footer="0.3"/>'
         '<pageSetup paperSize="9" orientation="landscape" scale="85" pageOrder="overThenDown"/>'
         '<headerFooter><oddFooter>Page &amp;P / &amp;N</oddFooter></headerFooter>'
         '<rowBreaks count="2" manualBreakCount="2"><brk id="41" min="0" max="16383" man="1"/>'
         '<brk id="9960" min="0" max="16383" man="1"/></rowBreaks>'
         '<colBreaks count="1" manualBreakCount="1"><brk id="5" min="0" max="1048575" man="1"/></colBreaks>')


def require(condition, message):
    if not condition:
        raise ValueError(message)


def seed(path):
    make_xlsx(path, [], sheet_name="季度 预算")
    with ZipFile(path) as archive:
        data = {name: archive.read(name) for name in archive.namelist()}
    data[BOOK] = data[BOOK].replace(b"<calcPr", NAMES.encode()+b"<calcPr")
    rows = []
    for i in range(1, ROWS+1):
        values = "".join(f'<c r="{col}{i}"><v>{i+j}</v></c>' for j, col in enumerate(COLUMNS[:-1]))
        rows.append(f'<row r="{i}">{values}<c r="J{i}"><f>B{i}*2+1</f><v>{2*i+3}</v></c></row>')
    data[SHEET] = data[SHEET].replace(b"</sheetData>", ("".join(rows)+"</sheetData>"+PRINT).encode())
    write_zip(path, data)
    return {k: v for k, v in data.items() if k != SHEET}


def verify(path, unchanged, changes):
    with ZipFile(path) as archive:
        require(sorted(archive.namelist()) == sorted([*unchanged, SHEET]), "Changed package parts")
        for name, data in unchanged.items():
            require(archive.read(name) == data, f"Unexpected workbook change: {name}")
        sheet = archive.read(SHEET)
        require(NAMES.encode() in archive.read(BOOK), "Lost print area or repeating titles")
    require(sheet.count(PRINT.encode()) == 1, "Changed page setup, headers or manual breaks")
    xml = ET.fromstring(sheet)
    require([node.tag for node in xml] == [NS+tag for tag in
            ("sheetData", "printOptions", "pageMargins", "pageSetup", "headerFooter", "rowBreaks", "colBreaks")],
            "Unexpected worksheet layout or duplicate print elements")
    data = xml.find(NS+"sheetData")
    require(len(data) == ROWS, "Wrong worksheet height")
    cells = formulas = 0
    for i, row in enumerate(data, 1):
        require(row.get("r") == str(i) and len(row) == 10, f"Wrong row shape at {i}")
        for j, cell in enumerate(row):
            addr = f"{COLUMNS[j]}{i}"
            require(cell.get("r") == addr, f"Moved cell {addr}")
            cells += 1
            require([child.tag for child in cell] == ([NS+"f", NS+"v"] if j == 9 else [NS+"v"]),
                    f"Wrong cell contents at {addr}")
            expected = changes.get(addr, i+j)
            if j == 9:
                formulas += 1
                expected = changes.get(f"B{i}", i+1)*2+1
                require(cell.findtext(NS+"f") == f"B{i}*2+1", f"Formula changed at {addr}")
            else:
                require(cell.find(NS+"f") is None, f"Unexpected formula at {addr}")
            require(cell.get("t", "n") == "n" and float(cell.findtext(NS+"v")) == expected,
                    f"Incorrect value or cache at {addr}")

    names = ET.fromstring(unchanged[BOOK]).find(NS+"definedNames")
    return dict(cells=cells, formulas=formulas, printArea=names[0].text, printTitles=names[1].text,
                rowBreaks=[int(b.attrib["id"]) for b in xml.find(NS+"rowBreaks")],
                columnBreaks=[int(b.attrib["id"]) for b in xml.find(NS+"colBreaks")])


def drive(app, path, actions):
    script = path.with_suffix(".json")
    script.write_text(json.dumps(actions))
    start = time.monotonic_ns()
    proc = subprocess.run([app, "--open", path, "--script", script], capture_output=True, timeout=120)
    elapsed = (time.monotonic_ns()-start)//1_000_000
    require(proc.returncode == 0, f"Desktop workbook command failed: {proc.stderr[-500:]!r}")
    state = json.loads(proc.stdout)
    require(state["ok"] is True and state["path"] == str(path) and state["surface"] == "spreadsheet"
            and not state["dirty"], "Unexpected desktop save state")
    return state, elapsed


def exercise(app, folder):
    path = folder / "季度 预算.xlsx"
    unchanged = seed(path)
    verify(path, unchanged, {})
    changes = {"A1": 85, "B42": 617, "B10000": 9900}
    actions = [dict(action="set_cell", row=int(k[1:])-1, col=COLUMNS.index(k[0]), number=str(v))
               for k, v in changes.items()]
    actions += [dict(action="shortcut", key="z", mods=1), dict(action="shortcut", key="z", mods=3),
                dict(action="save")]
    state, ms = drive(app, path, actions)
    require(state["saveCount"] == 1 and state["undoDepth"] == 3 and state["redoDepth"] == 0
            and state["savedGen"] == 5, "Incomplete sheet history")
    observed = verify(path, unchanged, changes)
    raw = path.read_bytes()
    reopened, reopen_ms = drive(app, path, [dict(action="select_cell", row=9999, col=9)])
    require(reopened["undoDepth"] == reopened["saveCount"] == 0 and path.read_bytes() == raw,
            "Reopen changed the workbook or retained history")
    require([reopened[k] for k in ("activeRow", "rangeRow", "activeCol", "rangeCol")] == [9999, 9999, 9, 9],
            "Could not select J10000 on reopen")
    return dict(observed, editSaveMs=ms, reopenMs=reopen_ms)


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        print(json.dumps(exercise(ROOT / "target/bin/koffice", Path(tmp)), ensure_ascii=False))
