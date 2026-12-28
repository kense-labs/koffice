"""Measure the real Word toolbar, save a reversed selection and reopen with two readers."""
import argparse
from pathlib import Path
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET

from PIL import Image

from test_word_desktop import commit, UNDO, REDO
from test_word_desktop_proofing import (DOC, P, SAVE, WORD, click, desktop, entries, fixture,
                                        invoke, key, text, write)
from toolchain import aster_office_baseline

CHINESE = "Noto Sans S Chinese"
SELECT = dict(action="select_text", paragraph=1, start=8, end=1)


def visible_rows(frame):
    # A one-line "No matches" hint has no selected row. Require actual blue
    # glyph ink as well as the enclosing frame, not just menu height.
    edge = (236, 236, 236)
    if frame.getpixel((203, 68)) != edge:
        return 0
    bottom = 68
    while bottom < 220 and frame.getpixel((203, bottom)) == edge:
        bottom += 1
    rows, extra = divmod(bottom-68-34, 22)
    assert not extra and 1 <= rows <= 5
    assert all(frame.getpixel((x, bottom-1)) == edge for x in (203, 315, 418))
    ink = frame.crop((214, 100, 395, 118))
    return rows if sum(blue-red > 75 for red, _, blue in ink.getdata()) > 12 else 0


def search(app, path, select, query):
    def observe(steps):
        state = desktop(app, path, [select, *steps])
        with Image.open(path.with_suffix(".png")) as frame:
            return state, frame.convert("RGB")

    opening = [click(223, 52)]
    filtered = opening + [commit(query)]
    applied = filtered + [key("Enter")]
    before = path.read_bytes()
    _, blank = observe([])
    _, menu = observe(opening)
    _, empty = observe(opening + [text("not-a-font")])
    _, result = observe(filtered)
    selected, closed = observe(applied)
    repeated, again = observe(applied + [key("Enter")])
    assert visible_rows(menu) == 5 and visible_rows(empty) == 0 and visible_rows(result) == 1
    assert selected["undoDepth"] == repeated["undoDepth"] == 1 and path.read_bytes() == before
    region = (203, 68, 419, 212)
    focused = all(closed.getpixel((x, 42)) == (40, 100, 232) for x in range(203, 329))
    hidden = closed.crop(region).tobytes() == blank.crop(region).tobytes()
    assert focused and hidden and visible_rows(again) == 5
    state = desktop(app, path, [select, *applied, SAVE])
    assert not state["dirty"] and state["saveCount"] == 1
    families = ET.fromstring(entries(path)[DOC]).findall(".//" + WORD + "rFonts")
    assert families and all(f.get(WORD+"ascii") == CHINESE for f in families)
    return {"one-suggestion": visible_rows(result), "picker-closed": hidden, "trigger-focus": focused}


def exercise(app, root):
    aster = aster_office_baseline()
    original = entries(fixture(aster, root))
    theme = b'<w:rFonts w:asciiTheme="majorAscii" w:hint="eastAsia"/>'
    original[DOC] = original[DOC].replace(b"<w:b/>", theme + b"<w:b/>", 1)
    path = root / "fonts.docx"
    write(path, original)
    search(app, path, SELECT, "中文字体")

    def verify(actions, family, width=1280, dpr=1):
        write(path, original)
        state = desktop(app, path, [SELECT, *actions, UNDO, REDO, SAVE], width=width, dpr=dpr)
        assert state["undoDepth"] == 1 and state["redoDepth"] == 0 and not state["dirty"], state
        assert state["anchorByte"] == 8 and state["caretByte"] == 1 and state["saveCount"] == 1
        data = entries(path)
        assert data.keys() == original.keys() and all(data[k] == original[k] for k in data if k != DOC)
        runs = ET.fromstring(data[DOC]).find(WORD+"body").find(WORD+"p").findall(WORD+"r")
        assert [r.findtext(WORD+"t") for r in runs] == ["A", "BC", "DEF", "GH", "I"]
        for i, run in enumerate(runs):
            prop = run.find(WORD+"rPr/"+WORD+"rFonts")
            if i in (0, 4):
                assert prop is None
            else:
                assert all(prop.get(WORD+k) == family for k in ("ascii", "hAnsi", "eastAsia", "cs"))
                assert prop.get(WORD+"asciiTheme") is None
                if i == 2:
                    assert prop.get(WORD+"hint") == "eastAsia"
        for reader in (aster, app):
            para = invoke(reader, "get", path, P, "--depth", "3")["node"]
            fmt = para["children"][2]["format"]
            assert para["text"] == "ABCDEFGHI" and fmt["bold"] == "true"
            assert all(fmt[k] == family for k in ("font", "font.eastAsia", "font.complexScript"))
        saved = path.read_bytes()
        same = desktop(app, path, [SELECT, *actions], width=width, dpr=dpr)
        assert not same["dirty"] and same["undoDepth"] == 0 and path.read_bytes() == saved

    for width in (320, 375, 420, 1280):
        trigger = click(180 if width < 700 else 223, 52)
        verify([trigger, commit("中文字体"), key("Enter")], CHINESE, width)
        verify([trigger, click(min(216, width-90), 128)], CHINESE, width, 2)
    verify([key("f", 5), text("HEBREW"), key("Enter")], "Noto Sans Hebrew")
    verify([key("f", 6), key("ArrowUp"), key("Enter")], "Noto Emoji")
    verify([click(223, 52), text("arabicc"), key("Backspace"), key("Enter")], "Noto Naskh Arabic")
    for cancel in ([key("Escape")], [click(480, 340)], [text("none"), key("Enter"), key("Escape")]):
        write(path, original)
        previous = path.read_bytes()
        state = desktop(app, path, [SELECT, click(223, 52), *cancel])
        assert not state["dirty"] and state["undoDepth"] == state["saveCount"] == 0 and path.read_bytes() == previous


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    with TemporaryDirectory() as tmp:
        exercise(parser.parse_args().app.resolve(), Path(tmp))
    print("Word family search, IME, keyboard, pointer, exact selection, undo/redo and independent reopen passed")
