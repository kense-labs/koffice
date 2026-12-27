"""Clear direct Latin proofing on every forward and backward selection of a mixed paragraph."""
import argparse
from itertools import permutations
from pathlib import Path
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET

from aster_journeys import require
from test_word_desktop_proofing import DOC, SAVE, WORD, click, desktop, entries, fixture, write
from toolchain import aster_office_baseline


def check_paragraph(body, lo, hi):
    letters = []
    for run in body.find(WORD + "p").findall(WORD + "r"):
        lang = run.find(WORD + "rPr/" + WORD + "lang")
        attrs = lang.attrib if lang is not None else {}
        bold = run.find(WORD + "rPr/" + WORD + "b") is not None
        for char in run.findtext(WORD + "t"):
            i = len(letters)
            expected = {}
            if i < 6 and not lo <= i < hi:
                expected[WORD + "val"] = "de-DE" if i < 3 else "en-US"
            if 3 <= i < 6:
                expected.update({WORD + "eastAsia": "zh-CN", WORD + "bidi": "ar-SA"})
            require(attrs == expected and bold == (3 <= i < 6), f"Run changed at {i} for {lo}..{hi}")
            letters.append(char)
    require("".join(letters) == "ABCDEFGHI", "Text changed during inheritance")


def exercise(app, root):
    source = entries(fixture(aster_office_baseline(), root))
    source[DOC] = source[DOC].replace(
        b'<w:r><w:t>ABC', b'<w:r><w:rPr><w:lang w:val="de-DE"/></w:rPr><w:t>ABC', 1).replace(
        b'<w:b/>', b'<w:b/><w:lang w:val="en-US" w:eastAsia="zh-CN" w:bidi="ar-SA"/>', 1)
    original = ET.fromstring(source[DOC]).find(WORD + "body")
    check_paragraph(original, 0, 0)
    table = ET.tostring(original.find(WORD + "tbl"))
    path = root / "ranges.docx"
    for start, end in permutations(range(10), 2):
        lo, hi = sorted((start, end))
        write(path, source)
        selection = dict(action="select_text", paragraph=1, start=start, end=end)
        events = [selection, click(1038, 705), click(780, 186), click(780, 550), SAVE]
        state = desktop(app, path, events)
        require(state["undoDepth"] == int(lo < 6) and not state["dirty"] and state["saveCount"] == 1
                and (state["anchorByte"], state["caretByte"]) == (start, end), f"History or selection {start}->{end}")
        saved = entries(path)
        require(saved.keys() == source.keys() and all(saved[k] == source[k] for k in source if k != DOC),
                "Unrelated package part changed")
        body = ET.fromstring(saved[DOC]).find(WORD + "body")
        require(ET.tostring(body.find(WORD + "tbl")) == table, "Matching text inside table changed")
        check_paragraph(body, lo, hi)
        require(desktop(app, path, [])["undoDepth"] == 0, "History survived reopen")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="koffice-proofing-ranges-") as folder:
        exercise(args.app.resolve(), Path(folder))
    print("Word proofing inheritance passed 90 forward and backward selections")
