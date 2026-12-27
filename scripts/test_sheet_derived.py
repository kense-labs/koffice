"""Exercise live XLSX dependencies, automatic save and independent Aster readback."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

from toolchain import aster_office_baseline
from test_sheet_alignment import MAIN, SAVE, SHEET, UNDO, REDO, cells, parts, run, seed, write

BOOK = "xl/workbook.xml"
EDIT = [dict(action="select_cell", row=3, col=2), dict(action="input", type="text", text="2"),
        dict(action="input", type="key", key="Enter")]
OLD = "<v>0.6666666666666666</v>"


def fixture(original, path, *, cache=OLD, expr="SUM(C4:E4)/3", flags="", storage="", named=False):
    data = original.copy()
    names = ('<definedNames><definedName name="PlanInputs">\'Sheet1\'!$C$4:$E$4</definedName></definedNames>'
             if named else "")
    book = data[BOOK]
    head = book.index(b"</sheets>") + len(b"</sheets>")
    data[BOOK] = book[:head] + f"{names}<calcPr {flags}/></workbook>".encode()
    data[SHEET] = (f'<worksheet xmlns="{MAIN}"><sheetData><row r="1"><c r="A1" t="inlineStr">'
                   '<is><t>季度执行计划</t></is></c></row><row r="4"><c r="C4"><v>1</v></c>'
                   '<c r="D4"><v>1</v></c><c r="E4"><v>0</v></c>'
                   f'<c r="F4" s="2"><f{storage}>{expr}</f>{cache}</c>'
                   '<c r="G4"><f>F4*3</f><v>2</v></c></row></sheetData>'
                   '<mergeCells count="1"><mergeCell ref="A1:G1"/></mergeCells></worksheet>').encode()
    write(path, data)
    return data


def verify(path, before, expected):
    data = parts(path)
    assert data.keys() == before.keys()
    assert all(data[k] == before[k] for k in data if k != SHEET)
    assert b'<mergeCell ref="A1:G1"/>' in data[SHEET]
    current = cells(data)
    assert current["F4"].attrib["s"] == "2"
    assert current["F4"].findtext("{*}f") == cells(before)["F4"].findtext("{*}f")
    for addr, value in expected.items():
        assert current[addr].findtext("{*}v") == value, (addr, current[addr].findtext("{*}v"), value)


def aster_results(aster, path):
    values = []
    for address in ("F4", "G4"):
        response = subprocess.run([aster, "get", path, f"/Sheet1/{address}", "--json"],
                                  timeout=30, capture_output=True, check=True)
        values.append(json.loads(response.stdout)["data"]["node"]["text"])
    return values


def reference_caches(data):
    result = {}
    for name in ("xl/worksheets/sheet1.xml", "xl/worksheets/sheet2.xml"):
        for item in cells({SHEET: data[name]}).values():
            formula = item.find("{*}f")
            if formula is not None:
                result[(name, item.get("r"))] = (formula.text, formula.attrib, item.findtext("{*}v"))
    return result


def check_table_dependencies(app, aster, root):
    from test_aster_formulas import cell, invoke, table_calculations

    source = root / "blank.xlsx"
    orders = root / "orders.xlsx"
    expected = root / "recalculated.xlsx"
    spec = root / "orders.json"
    steps = table_calculations()
    steps[-1:-1] = [
        cell("T2", "D2+N2"), cell("U2", "J2*2"),
        dict(cell("C3", "SUM(Prices)"), path="/Q1 Sales/C3"),
        dict(cell("D3", "SUM(Sheet1!Prices)"), path="/Q1 Sales/D3"),
        dict(cell("E3", "B3+C3+D3"), path="/Q1 Sales/E3"),
    ]
    spec.write_text(json.dumps(dict(schemaVersion=1, mutations=steps)), encoding="utf-8")
    invoke(aster, "create", source)
    invoke(aster, "batch", source, "--input", spec, "--output", orders)
    old = parts(orders)
    assert len(reference_caches(old)) == 22
    for variant in ("regular", "empty", "extensions", "manual", "local", "mixed"):
        path = root / f"orders-{variant}.xlsx"
        before = old.copy()
        if variant == "manual":
            before[BOOK] = before[BOOK].replace(b'calcMode="auto"', b'calcMode="manual"')
        elif variant == "empty":
            for (name, address), (_, attrs, value) in reference_caches(old).items():
                if not attrs and value.isnumeric():
                    start = before[name].index(f'<c r="{address}"'.encode())
                    end = before[name].index(b"</c>", start)
                    stub = before[name][start:end].replace(f"<v>{value}</v>".encode(), b"<v/>")
                    assert b"<v/>" in stub
                    before[name] = before[name][:start] + stub + before[name][end:]
        elif variant == "mixed":
            unknown = (b'<c r="V1"><f>IF(B3=20,77,UNKNOWN(Orders[Price]))</f><v>77</v></c>'
                       b'<c r="W1"><f>SUM(V1,B3)</f><v>97</v></c>')
            before[SHEET] = before[SHEET].replace(b"</row>", unknown + b"</row>", 1)
        elif variant == "extensions":
            before[BOOK] = before[BOOK].replace(
                b"<definedNames>", b'<x:definedNames xmlns:x="urn:extension"/><definedNames>').replace(
                b"<calcPr ", b'<x:calcPr xmlns:x="urn:extension" calcMode="manual"/><calcPr ')
        write(path, before)
        local = variant == "local"
        action = (dict(action="set_cell", sheetIndex=1, row=0, col=0, number="250") if local else
                  dict(action="set_cell", sheetIndex=0, row=2, col=1, number="50"))
        state, _ = run(app, path, [action, SAVE])
        assert state["undoDepth"] == 1 and not state["dirty"]
        saved = parts(path)
        assert all(saved[name] == data for name, data in before.items() if not name.startswith("xl/worksheets/sheet"))
        # Full recalculate also expands arrays. Automatic desktop updates keep
        # their existing owners and spill children until an explicit recalculation.
        assert cells(saved)["I3"].findtext("{*}v") == "20"
        write(expected, old)
        if variant != "manual":
            invoke(aster, "set", expected, "/Q1 Sales/A1" if local else "/Sheet1/B3", "--number", action["number"])
            invoke(aster, "recalculate", expected)
        observed = reference_caches(saved)
        if variant == "mixed":
            assert unknown in saved[SHEET]
            for address in ("V1", "W1"):
                del observed[(SHEET, address)]
        assert observed == reference_caches(parts(expected)), variant
        state, _ = run(app, path, [SAVE])
        assert state["undoDepth"] == 0 and not state["dirty"] and parts(path) == saved


def check(app, aster, root):
    original = seed(app, root / "seed.xlsx")
    a = root / "执行计划.xlsx"
    b = root / "manual.xlsx"
    plan = fixture(original, a, expr="SUM(PlanInputs)/3", named=True)
    manual = fixture(original, b, flags='calcMode="manual"')
    actions = [dict(action="switch_tab", index=0)] + EDIT + [dict(action="switch_tab", index=1)] + EDIT + [
        SAVE, dict(action="switch_tab", index=0), UNDO, REDO, SAVE]
    script = root / "tabs.json"
    script.write_text(json.dumps(actions), encoding="utf-8")
    result = subprocess.run([app, "--open", a, "--open", b, "--script", script,
                             "--output-state", root / "state.json"], capture_output=True, timeout=30, check=True)
    state = json.loads(result.stdout)
    assert not state["dirty"] and state["undoDepth"] == 1
    verify(a, plan, {"C4": "2", "F4": "1", "G4": "3"})
    verify(b, manual, {"C4": "2", "F4": "0.6666666666666666", "G4": "2"})
    for path in (a, b):
        saved = path.read_bytes()
        state, _ = run(app, path, [SAVE])
        assert not state["dirty"] and state["undoDepth"] == 0 and path.read_bytes() == saved
    if aster:
        check_table_dependencies(app, aster, root)
        assert aster_results(aster, a) == ["1", "3"]
        assert aster_results(aster, b) == ["0.6666666666666666", "2"]
        other = root / "reference.xlsx"
        reference = plan.copy()
        reference[SHEET] = reference[SHEET].replace(b'C4"><v>1', b'C4"><v>2')
        write(other, reference)
        subprocess.run([aster, "recalculate", other, "--json"], check=True, capture_output=True, timeout=30)
        assert aster_results(aster, a) == aster_results(aster, other)

    for cache in ("", "<v/>", "<v></v>"):
        before = fixture(original, a, cache=cache)
        state, _ = run(app, a, [SAVE])
        assert not state["dirty"] and state["undoDepth"] == 0
        verify(a, before, {"F4": "0.6666666666666666"})
    fixture(original, b, cache="", flags='calcMode="manual"')
    saved = b.read_bytes()
    run(app, b, [SAVE])
    assert b.read_bytes() == saved

    for options in (dict(storage=' t="array" ref="F4"'), dict(storage=' t="shared" si="0" ref="F4:F5"'),
                    dict(expr="IF(C4=1,99,UNSUPPORTED(C4))", cache="<v>99</v>")):
        before = fixture(original, a, **options)
        run(app, a, EDIT + [SAVE])
        verify(a, before, {"C4": "2", "F4": cells(before)["F4"].findtext("{*}v"), "G4": "2"})
        assert before[SHEET].split(b'<c r="F4"')[1] == parts(a)[SHEET].split(b'<c r="F4"')[1]


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="koffice-derived-") as directory:
        check(args.app.resolve(), (args.aster or aster_office_baseline()).resolve(), Path(directory))
    print("XLSX named dependencies, manual caches, tabs, history and reopen passed")
