"""Exercise Markdown TableKit-equivalent visual navigation through desktop events."""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from test_aster_markdown_interactions import EMPTY, REDO, TABLE, UNDO, VISUAL, click, desktop, key, text

TAB = key("Tab", 0)
BACK = key("Tab", 4)


def units(value):
    return len(value.encode("utf-16-le")) // 2


def run(app, directory):
    path = directory / "表格 navigation.md"
    count = 0

    def check(original, steps, expected, history, selection=None):
        nonlocal count
        path.write_bytes(original.encode())
        state = desktop(app, path, steps + [key("s")])
        if (path.read_bytes() != expected.encode() or state["dirty"] or state["saveCount"] != 1
                or state["mdBytes"] != len(expected.encode())
                or (state["undoDepth"], state["redoDepth"]) != history
                or (selection is not None and (state["mdAnchor"], state["mdHead"]) != selection)):
            raise AssertionError((steps, path.read_bytes(), state))
        fresh = desktop(app, path, [])
        if (fresh["dirty"] or fresh["saveCount"] or fresh["undoDepth"] or fresh["redoDepth"]
                or fresh["mdBytes"] != len(expected.encode()) or path.read_bytes() != expected.encode()):
            raise AssertionError(("reopen", fresh))
        count += 1

    create = [VISUAL, TABLE]
    pair = create + [text("甲"), TAB, text("乙")]
    both = EMPTY.replace("|  |  |", "| 甲 | 乙 |", 1)
    check("", pair, both, (3, 0))
    check("", pair + [BACK], both, (3, 0), (2, 3))
    check("", pair + [BACK, text("🌟")], both.replace("甲", "🌟"), (4, 0))
    check("", pair + [BACK, text("🌟"), UNDO], both, (3, 1), (2, 3))
    spaced = create + [text("A "), text("|"), TAB, text("乙")]
    spaced_source = EMPTY.replace("|  |  |", "| A \\| | 乙 |", 1)
    check("", spaced, spaced_source, (4, 0))
    check("", spaced + [UNDO, UNDO], EMPTY.replace("|  |", "| A  |", 1), (2, 2))
    check("", create + [text(" "), TAB, text("B")], EMPTY.replace("|  |  |", "|   | B |", 1), (3, 0))
    grow = create + [TAB] * 9
    extended = EMPTY + "\n|  |  |  |"
    check("", grow, extended, (2, 0), (len(EMPTY)+3,)*2)
    check("", grow + [UNDO], EMPTY, (1, 1), (len(EMPTY)-2,)*2)
    check("", grow + [UNDO, REDO], extended, (2, 0), (len(EMPTY)+3,)*2)
    edited = grow + [text("新|🌟", "ime_commit")]
    check("", edited, EMPTY + "\n| 新\\|🌟 |  |  |", (3, 0))
    check("", edited + [UNDO, UNDO], EMPTY, (1, 2))

    source = "# 标题🌟\r\n\r\n  | 甲 |  左\\|右🌟  |\r\n  | :--- | ---: |\r\n  |  C  | D |\r\n\r\n尾段"
    start = [VISUAL, click(352, 185)]
    b = units(source.split("左")[0])
    c = units(source.split("C")[0])
    d = units(source.split("D")[0])
    check(source, start + [TAB], source, (0, 0), (b, b+units("左\\|右🌟")))
    check(source, start + [TAB, TAB], source, (0, 0), (c, c+1))
    replace = start + [TAB, TAB, BACK, text("乙|🌟")]
    changed = source.replace("左\\|右🌟", "乙\\|🌟")
    check(source, replace, changed, (1, 0))
    check(source, replace + [UNDO], source, (0, 1), (b, b+units("左\\|右🌟")))
    check(source, replace + [UNDO, REDO], changed, (1, 0))
    append = start + [TAB]*4
    more = source.replace("\r\n\r\n尾段", "\r\n  |  |  |\r\n\r\n尾段")
    check(source, append + [BACK], more, (1, 0), (d, d+1))
    check(source, append + [UNDO], source, (0, 1), (d, d+1))
    check(source, append + [UNDO, REDO], more, (1, 0))

    # The source may omit outer pipes. A multiline text event must not
    # change existing line endings or add an unrequested final newline.
    for line_end, suffix in [("\n", ""), ("\r\n", "\r\n")]:
        table = line_end.join(["A | B", "--- | ---", "C | 末"])
        plain = table + suffix
        focus = [VISUAL, dict(action="select_markdown", start=units(table), end=units(table))]
        multiline = focus + [text(" "), text("|🌟\r\n乙")]
        after = table + " \\|🌟<br>乙" + suffix
        check(plain, multiline, after, (2, 0))
        check(plain, multiline + [UNDO, UNDO], plain, (0, 2))
        check(plain, focus + [text(" "), TAB], table + " " + line_end + "|  |  |" + suffix, (2, 0))
        check(plain, focus + [TAB, UNDO], plain, (0, 1))
        check(plain, focus + [TAB, UNDO, REDO], table + line_end + "|  |  |" + suffix, (1, 0))

    # TableKit returns false on Shift+Tab in the first cell. KOffice's
    # headless driver reports unhandled events as a failed journey.
    for original, steps in [(source, start + [BACK]),
                            ("| A | B |\n| --- | --- |\n| C |", [VISUAL, click(352, 124), TAB])]:
        path.write_bytes(original.encode())
        prefix = desktop(app, path, steps[:-1])
        if prefix["dirty"] or prefix["mdHead"] != units(original.split("甲" if original == source else "A")[0]):
            raise AssertionError(("no initial focus", prefix))
        script = directory / "unhandled.json"
        script.write_text(json.dumps(steps + [key("s")]), encoding="utf-8")
        result = subprocess.run([app, "--open", path, "--script", script, "--width", "1280", "--height", "900"],
                                cwd=directory, capture_output=True, timeout=30)
        if (result.returncode == 0 or b"scripted UI journey execution failed" not in result.stderr
                or path.read_bytes() != original.encode()):
            raise AssertionError((steps, result))
        count += 1
    return count


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    args = parser.parse_args()
    with TemporaryDirectory() as directory:
        print(json.dumps({"checks": run(args.app.resolve(), Path(directory).resolve())}))
