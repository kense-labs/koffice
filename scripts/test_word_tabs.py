"""Exercise Word ribbon paging and commands through desktop pointer events."""
import argparse
from pathlib import Path
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET

import aster_journeys as journeys
from generate_fixtures import make_docx
from test_aster_word_parts import DOC, entries, write
from test_word_desktop import REDO, SAVE, UNDO
from test_word_desktop_proofing import click, desktop


# Independent logical click positions in the last visible group of tabs.
TARGETS = {
    "zh-CN": [(320, 3, 152, 199), (375, 2, 199, 246), (420, 0, 293, 340)],
    "en-US": [(320, 4, 113, 169), (375, 3, 199, 255), (420, 3, 199, 255)],
}
SLOTS = {320: (56, 157, 258), 375: (66, 185, 304), 420: (72, 204, 336)}


def exercise(app, root):
    path = root / "标题.docx"
    make_docx(path, ["First", *(["body"] * 70), "Last"])
    data = entries(path)
    marker = b'<w:p><w:r><w:t xml:space="preserve">'
    for name in (b"First", b"Last"):
        data[DOC] = data[DOC].replace(marker + name, marker.replace(
            b"<w:p>", b'<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr>') + name)
    write(path, data)
    original = path.read_bytes()
    for locale, cases in TARGETS.items():
        for width, steps, review, view in cases:
            left, middle, right = [click(x, 72) for x in SLOTS[width]]
            end = [click(width - 49, 18)] * (steps + 1 if steps else 0)
            start = [click(width - 76, 18)] * (steps + 1 if steps else 0)
            for dpr in (1, 2):
                def run(actions):
                    s = desktop(app, path, actions, width=width, locale=locale, dpr=dpr)
                    assert s["eventsProcessed"] == len(actions) and not s["dirty"], s
                    assert s["undoDepth"] == s["saveCount"] == 0, s
                    return s

                pane = end + [click(review, 18)]
                zoom = end + [click(view, 18)]
                assert run(pane)["pane"] == 2
                assert run(pane + [left])["pane"] == 0
                assert run(pane + [right])["dialog"] == 0
                assert run(pane + [click(view, 18)])["pane"] == 0
                assert run(zoom + [left])["zoomPct"] == 80
                assert run(zoom + [right])["zoomPct"] == 100
                assert run(zoom + [left, middle, right])["zoomPct"] == 110
                assert run(zoom + start + [click(152, 18), middle])["pane"] == 2
    assert path.read_bytes() == original

    def act(*actions):
        return desktop(app, path, list(actions), width=420)

    left, middle, right = [click(x, 72) for x in SLOTS[420]]
    layout, references = click(200, 18), click(246, 18)
    assert act(layout, left)["zoomPct"] == 49
    assert act(layout, middle)["zoomPct"] == 47
    assert act(layout, right, middle)["zoomPct"] < 47
    assert act(layout, right, right, middle)["zoomPct"] == 47
    assert act(references, middle)["paragraph"] == 1
    assert act(references, middle, middle, middle)["paragraph"] == 72
    assert act(references, middle, middle, left, left)["paragraph"] == 1
    assert act(references, right)["dialog"] == 1
    selection = dict(action="select_text", paragraph=2, start=1, end=3)
    assert act(selection, click(293, 18), right)["dialog"] != 0
    assert path.read_bytes() == original

    other = root / "other.docx"
    make_docx(other, ["other"])
    journeys.APP = app
    paths = [other, path]
    active = journeys.desktop(paths, [], width=420)["activeTab"]
    for x in (75, 245, 340, 377):
        assert journeys.desktop(paths, [click(x, 18)], width=420)["activeTab"] == active

    split = [dict(selection, end=1), click(152, 18), left]
    assert act(*split, UNDO)["docBlocks"] == 72
    s = act(*split, UNDO, REDO, SAVE)
    assert not s["dirty"] and s["saveCount"] == 1 and s["docBlocks"] == 73, s
    after = entries(path)
    assert {k: v for k, v in after.items() if k != DOC} == {k: v for k, v in data.items() if k != DOC}
    paragraphs = ET.fromstring(after[DOC]).findall(".//{*}p")
    assert ["".join(p.itertext()) for p in paragraphs] == ["First", "b", "ody", *(["body"] * 69), "Last"]
    assert act()["docBlocks"] == 73


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    with TemporaryDirectory(prefix="koffice-word-tabs-") as folder:
        exercise(parser.parse_args().app.resolve(), Path(folder))
    print("Word ribbon passed at 320/375/420px, zh-CN/en-US, 1x/2x, including navigation and DOCX reopen")
