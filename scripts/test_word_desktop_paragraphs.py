"""Verify Word body paragraph targeting in the presence of ignorable extensions."""
import argparse
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET

import aster_journeys as journeys
from aster_journeys import desktop, reopen, require
from test_aster_cell_styles import invoke
from test_aster_paragraph_reset import fixture
from test_aster_word_parts import DOC, RELS, TYPES, entries, write
from test_word_desktop import REDO, SAVE, UNDO, commit, key
from test_word_desktop_namespaces import COMMENT, check_parts
from toolchain import aster_office_baseline

WORD = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
EXTENSION = b"<v:p><v:r><v:t>XYZ</v:t></v:r></v:p>"


def audit(ref, folder):
    seed = fixture(ref, folder)
    invoke(ref, "add", seed, "/body", "--type", "paragraph", "--text", "Last")
    original = entries(seed)
    doc = original[DOC].replace(
        b"<w:document ",
        b'<w:document xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" '
        b'xmlns:v="urn:editor-extension" mc:Ignorable="v" ', 1)
    doc = doc.replace(b"<w:body>", b"<w:body>" + EXTENSION, 1)
    original[DOC] = doc
    path = folder / "带扩展 Word.docx"

    def exercise(actions, comment=False):
        write(path, original)
        state = desktop([path], actions + [SAVE])
        require(state["saveCount"] == 1 and not state["dirty"], "save failed")
        package = entries(path)
        changed = {DOC}
        if comment:
            changed.update((RELS, TYPES, "word/comments.xml", "word/commentsExtended.xml"))
        check_parts(original, package, changed)
        require(EXTENSION in package[DOC], "extension was rewritten")
        body = ET.fromstring(package[DOC]).find(WORD + "body")
        paragraphs = body.findall(WORD + "p")
        require(len(paragraphs) == 2, "unexpected body paragraph count")
        require(doc[doc.index(b"<w:tbl "):doc.index(b"</w:tbl>")] in package[DOC], "changed table")
        return state, paragraphs

    selected = dict(action="select_text", paragraph=2, start=2, end=0)
    bold = key("b", 1)
    state, (first, second) = exercise([key("f", 1), commit("AB"), key("Enter"), bold])
    require(second.find(f"{WORD}r/{WORD}rPr/{WORD}b") is None, "bold moved from search hit to next paragraph")
    require((state["paragraph"], state["anchorByte"], state["caretByte"]) == (1, 0, 2), "search target")
    require(len(first.findall(f"{WORD}r/{WORD}rPr/{WORD}b")) == 2, "searched run was not bolded")
    for history, enabled in (([], True), ([UNDO], False), ([UNDO, REDO], True)):
        state, (first, second) = exercise([selected, bold] + history)
        require(len(first.findall(f"{WORD}r/{WORD}rPr/{WORD}b")) == 1, "changed previous paragraph")
        require(bool(second.findall(f"{WORD}r/{WORD}rPr/{WORD}b")) == enabled, "wrong bold target")
        require((state["paragraph"], state["anchorByte"], state["caretByte"]) == (2, 2, 0), "selection lost")
        # The preserved table remains a writer block while the foreign
        # extension paragraph is excluded from editable Word ordinals.
        require(reopen(path)["docBlocks"] == 3, "extension changed block projection")
        # The pinned Aster reader also enumerates the local-name v:p as a
        # placeholder. Cross-check the actual paragraph by text and its runs.
        matches = invoke(ref, "query", path, "p")["results"]
        nodes = [invoke(ref, "get", path, hit["path"], "--depth", "2")["node"] for hit in matches
                 if hit["path"].startswith("/body/p[") and hit["text"]]
        require([n["text"] for n in nodes] == ["ABCDEFGHI", "Last"], "text drift")
        last = nodes[1]["children"][0]
        require(last["text"] == ("La" if enabled else "Last"), "run split mismatch")
        require((last.get("format", {}).get("bold") == "true") == enabled, "bold readback")
    _, (first, second) = exercise([selected, commit("改")])
    require("".join(first.itertext()) == "ABCDEFGHI" and "".join(second.itertext()) == "改st", "splice target")
    _, (first, second) = exercise([{**COMMENT, "paragraph": 2}], True)
    require(first.find(WORD + "commentRangeStart") is None and second.find(WORD + "commentRangeStart") is not None,
            "comment attached to wrong paragraph")
    require(reopen(path)["comments"] == 1, "comment missing on reopen")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    journeys.APP = args.app.resolve(strict=True)
    with TemporaryDirectory(prefix="word paragraphs ") as tmp:
        audit((args.aster or aster_office_baseline()).resolve(strict=True), Path(tmp))
    print(json.dumps({"ok": True, "roundTrips": 6}))
