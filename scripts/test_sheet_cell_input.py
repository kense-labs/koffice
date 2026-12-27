"""Exercise individual keyboard fragments and actual XLSX save/reopen in a desktop tab."""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

from toolchain import aster_office_baseline
from test_sheet_alignment import SHEET, UNDO, REDO, SAVE, cells, parts, run, seed, write


def key(name, mods=0):
    return dict(action="input", type="key", key=name, mods=mods)


def type_fragments(text):
    return [dict(action="input", type="text", text=ch) for ch in text]


def select(row=0, col=1):
    return dict(action="select_cell", row=row, col=col)


def get(reader, path, address):
    response = subprocess.run([reader, "get", path, f"/Sheet1/{address}", "--json"],
                              capture_output=True, check=True, timeout=30)
    return json.loads(response.stdout)["data"]["node"]


def check_files(app, aster, root):
    source = root / "原件.xlsx"
    data = seed(app, source)
    data[SHEET] = data[SHEET].replace(b'<c r="A1" s="1" t="inlineStr"><is><t>Alpha</t></is></c>',
                                      b'<c r="A1" s="1"><v>42</v></c>')
    write(source, data)
    original = source.read_bytes()
    path = root / "输入 试算.xlsx"

    def attempt(events, *, reject=False):
        shutil.copyfile(source, path)
        return run(app, path, [select(), *events], reject=reject)

    bar = dict(action="input", type="click", x=350, y=125)
    for mod in (1, 2):
        select_all = [bar, key("a", mod)]
        for erase in ("Delete", "Backspace"):
            state, _ = attempt([*select_all, key(erase), key("Enter"), SAVE])
            cleared = cells(parts(path))
            assert state["undoDepth"] == 1 and not list(cleared["B1"]) and cleared["B1"].get("s") == "2"
            assert cleared["C1"].findtext("{*}f") == "B1*8"
            reopened, _ = run(app, path, [select(), key("Enter"), key("Escape")])
            assert reopened["undoDepth"] == 0 and not reopened["dirty"]
        state, _ = attempt([*select_all, *type_fragments("A👩‍💻B"), key("ArrowLeft"),
                            key("ArrowLeft", 4), dict(action="input", type="ime_commit", text="合同"),
                            key("Enter"), SAVE])
        assert state["undoDepth"] == 1 and not state["dirty"]
        for reader in (app, aster):
            assert get(reader, path, "B1")["text"] == "A合同B"
        state, _ = attempt([*select_all, key("Backspace"), key("Escape")])
        assert not state["dirty"] and path.read_bytes() == original
        # A script must never touch the OS clipboard while editing a cell.
        for shortcut in "cxv":
            attempt([*select_all, key(shortcut, mod)], reject=True)
            assert path.read_bytes() == original
    for direction, expected in (("ArrowLeft", "Xabc"), ("ArrowRight", "abcX")):
        attempt([*type_fragments("abc"), key("Home"), key("End", 4), key(direction),
                 *type_fragments("X"), SAVE])
        assert get(app, path, "B1")["text"] == expected
    attempt([*type_fragments("abc"), key("Home"), key("ArrowRight", 4),
             key("ArrowRight", 4), key("Delete"), SAVE])
    assert get(app, path, "B1")["text"] == "c"
    attempt([*type_fragments("abc"), dict(bar, x=130), *type_fragments("X"), SAVE])
    assert get(app, path, "B1")["text"] == "Xabc"
    attempt([select(0, 2), bar, key("a", 1), *type_fragments("=A1+2"), key("Enter"), UNDO, REDO, SAVE])
    for reader in (app, aster):
        assert get(reader, path, "C1")["format"]["formula"] == "A1+2"
    letters = type_fragments("abc")
    formula = type_fragments("=A1+1")
    state, preview = attempt(letters)
    assert state["dirty"] and not state["saveCount"] and path.read_bytes() == original
    state, clean = attempt([*letters, key("Escape")])
    assert not state["dirty"] and not state["undoDepth"] and path.read_bytes() == original
    assert preview != clean
    attempt([*type_fragments("=A1+"), SAVE], reject=True)
    assert path.read_bytes() == original
    attempt([*type_fragments("=1/0"), SAVE])
    for reader in (app, aster):
        failed_result = get(reader, path, "B1")
        assert failed_result["text"] == "#DIV/0!" and failed_result["format"]["formula"] == "1/0"
    state, _ = attempt([*letters, key("Enter"), SAVE])
    assert (state["activeRow"], state["activeCol"], state["undoDepth"]) == (1, 1, 1)
    assert get(app, path, "B1")["text"] == "abc"
    state, _ = attempt([*type_fragments("123.4"), key("Tab"), SAVE])
    assert (state["activeRow"], state["activeCol"], state["undoDepth"]) == (0, 2, 1)
    assert cells(parts(path))["B1"].findtext("{*}v") == "123.4"
    state, _ = attempt([*formula, key("Tab", 4), UNDO, REDO, SAVE])
    assert (state["activeRow"], state["activeCol"], state["undoDepth"]) == (0, 0, 1)
    result = parts(path)
    assert [part for part in data if data[part] != result[part]] == [SHEET]
    parsed = cells(result)
    assert parsed["B1"].get("s") == "2" and parsed["B1"].get("{urn:office-example}tag") == "keep"
    assert parsed["C1"].findtext("{*}v") == "344"
    for reader in (app, aster):
        b1 = get(reader, path, "B1")
        assert b1["format"]["formula"] == "A1+1" and b1["text"] == "43", b1
    attempt([select(0, 2), *letters, key("Backspace"), key("Home"), key("Delete"),
             dict(action="input", type="ime_commit", text="中"), SAVE])
    assert get(app, path, "C1")["text"] == "中b"
    attempt([select(0, 2), key("Enter"), key("Backspace"), *type_fragments("4"), key("Enter"), SAVE])
    assert get(app, path, "C1")["format"]["formula"] == "B1*4"
    attempt([*type_fragments("X👩‍💻"), key("Backspace"), SAVE])
    assert get(app, path, "B1")["text"] == "X"
    state, _ = attempt([*letters, UNDO, SAVE])
    assert state["redoDepth"] == 1 and cells(parts(path))["B1"].findtext("{*}v") == "0.125"
    for erase in ("Delete", "Backspace"):
        state, _ = attempt([dict(action="select_range", row=0, col=1, rows=1, cols=2), key(erase), SAVE])
        parsed = cells(parts(path))
        assert state["undoDepth"] == 1 and parsed["B1"].get("s") == "2"
        for address in ("B1", "C1"):
            assert not list(parsed[address])
    attempt([select(49, 19), *formula, SAVE])
    for reader in (app, aster):
        assert get(reader, path, "T50")["format"]["formula"] == "A1+1"
    state, _ = run(app, path, [select(49, 19)])
    assert not state["dirty"] and (state["activeRow"], state["activeCol"]) == (49, 19)
    # Switch with an uncommitted value, change a different file, then undo
    # and redo the first tab's entire edit without affecting the other one.
    left = root / "左.xlsx"
    right = root / "右.xlsx"
    for target in (left, right):
        shutil.copyfile(source, target)
    actions = [select(), *letters, dict(action="switch_tab", index=0), select(),
               *formula, SAVE, dict(action="switch_tab", index=1), UNDO, REDO, SAVE]
    script = root / "tabs.json"
    script.write_text(json.dumps(actions), encoding="utf-8")
    result = subprocess.run([app, "--open", left, "--open", right, "--script", script,
                             "--output-state", root / "state.json"], capture_output=True, timeout=30, check=True)
    state = json.loads(result.stdout)
    assert state["activeTab"] == 1 and state["undoDepth"] == 1 and not state["dirty"]
    assert get(aster, left, "B1")["format"]["formula"] == "A1+1"
    assert get(aster, right, "B1")["text"] == "abc"
    assert source.read_bytes() == original


def main():
    cli = argparse.ArgumentParser()
    cli.add_argument("--app", type=Path, required=True)
    cli.add_argument("--aster", type=Path)
    args = cli.parse_args()
    with TemporaryDirectory(prefix="sheet-cell-") as directory:
        check_files(args.app, args.aster or aster_office_baseline(), Path(directory))
    print("OK: cell text, number, formula, cancel, enter, tab, range clear, undo/redo and dual reopen")


if __name__ == "__main__":
    main()
