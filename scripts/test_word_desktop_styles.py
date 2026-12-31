"""Round-trip selection styling with alternative Word namespaces and mixed runs."""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET

import aster_journeys as journeys
from aster_journeys import desktop, reopen, require
from test_aster_cell_styles import invoke
from test_aster_paragraph_reset import fixture, P
from test_aster_word_parts import DOC, entries, write
from test_word_desktop import REDO, SAVE, UNDO, key
from test_word_desktop_namespaces import check_parts
from toolchain import aster_office_baseline

NS = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
WORD = "{" + NS + "}"
SELECT = dict(action="select_text", paragraph=1, start=8, end=1)


def audit(ref, folder):
    seed = fixture(ref, folder)
    invoke(ref, "add", seed, "/body", "--type", "paragraph", "--text", "最后一段")
    original = entries(seed)
    path = folder / "样式 Word.docx"
    alias = original[DOC].replace(b"w:", b"d:").replace(b"xmlns:w=", b"xmlns:d=")
    default = alias.replace(b"<d:document ", f'<document xmlns="{NS}" xmlns:w="urn:vendor" '.encode(), 1)
    default = default.replace(b"<d:", b"<").replace(b"</d:", b"</")
    first = b"<d:r><d:t>ABC</d:t></d:r>"
    link = alias.replace(first, b'<d:hyperlink d:anchor="Page">' + first + b"</d:hyperlink>", 1)
    count = 0

    def exercise(doc, actions, selection):
        nonlocal count
        before = {**original, DOC: doc}
        write(path, before)
        state = desktop([path], [selection] + actions + [SAVE])
        require(not state["dirty"] and state["saveCount"] == 1, "save receipt")
        require((state["paragraph"], state["anchorByte"], state["caretByte"]) ==
                (1, selection["start"], selection["end"]), "selection changed")
        after = entries(path)
        check_parts(before, after, {DOC})
        table = next(tag for tag in (b"<d:tbl ", b"<w:tbl ", b"<tbl ") if tag in doc)
        require(after[DOC].endswith(doc[doc.index(table):]), "table or tail")
        # The fixture contains one table block in addition to its two Word
        # paragraphs. Styling must preserve all three projected blocks.
        require(reopen(path)["docBlocks"] == 3, "reopen")
        paragraph = invoke(ref, "get", path, P, "--depth", "3")["node"]
        require(paragraph["text"] == "ABCDEFGHI" and paragraph["style"] == "Title"
                and paragraph["format"]["alignment"] == "right", "paragraph changed")
        count += 1
        return paragraph, after[DOC]

    for doc in (original[DOC], alias, default):
        for letter, prop, value in (("b", "bold", "true"), ("i", "italic", "true"), ("u", "underline", "single")):
            for modifier in (1, 2):
                paragraph, xml = exercise(doc, [key(letter, modifier), UNDO, REDO], SELECT)
                runs = paragraph["children"]
                require([r["text"] for r in runs] == ["A", "BC", "DEF", "GH", "I"], "run allocation")
                for i, run in enumerate(runs):
                    require(run.get("format", {}).get(prop) == (value if i in (1, 2, 3) else None),
                            f"wrong {prop} in {run}")
                require(runs[2]["format"]["bold"] == "true", "existing bold lost")
                body = ET.fromstring(xml).find(WORD + "body")
                nodes = body.find(WORD + "p").findall(f"{WORD}r/{WORD}rPr/{WORD}{letter}")
                require(len(nodes) == 3, "misbound or duplicate properties")
        _, undone = exercise(doc, [key("b", 1), UNDO], SELECT)
        require(undone == doc, "undo left changed bytes")
        middle = {**SELECT, "start": 3, "end": 6}
        paragraph, xml = exercise(doc, [key("b", 1)], middle)
        require(paragraph["children"][1]["format"]["bold"] == "false", "toggle ignored initial bold")
        bold = ET.fromstring(xml).find(WORD + "body").find(f"{WORD}p/{WORD}r/{WORD}rPr/{WORD}b")
        require(bold.attrib[WORD + "val"] == "0", "toggle attribute missing its namespace")

    paragraph, xml = exercise(link, [key("i", 1)], SELECT)
    child = paragraph["children"][0]
    require(child["format"]["target"] == "Page" and child["text"] == "ABC", "hyperlink changed")
    require(child["children"][1]["format"]["italic"] == "true", "linked text not styled")
    require(xml.count(b'<d:hyperlink d:anchor="Page">') == 1, "link duplicated or removed")

    for fragment in (b"<d:drawing/>", b'<v:t xmlns:v="urn:vendor">abc</v:t>', b'<d:fldChar d:fldCharType="begin"/>'):
        invalid = alias.replace(b"<d:t>ABC", fragment + b"<d:t>ABC", 1)
        write(path, {**original, DOC: invalid})
        before = path.read_bytes()
        script = folder / "invalid.json"
        script.write_text(json.dumps([SELECT, key("i", 1), SAVE]), encoding="utf-8")
        run = subprocess.run([journeys.APP, "--open", path, "--script", script], cwd=folder,
                             capture_output=True, timeout=30)
        require(run.returncode == 1 and b"invalid_docx_edit" in run.stderr and path.read_bytes() == before,
                "unsafe format request did not fail atomically")
    return count


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    journeys.APP = args.app.resolve(strict=True)
    with TemporaryDirectory(prefix="word style ") as tmp:
        passed = audit((args.aster or aster_office_baseline()).resolve(strict=True), Path(tmp))
    print(json.dumps({"ok": True, "roundTrips": passed, "rejected": 3}))
