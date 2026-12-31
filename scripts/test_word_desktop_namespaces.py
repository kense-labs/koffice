"""Round-trip alternate Word namespace bindings through desktop selection, append and comments."""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET

import aster_journeys as journeys
from aster_journeys import desktop, reopen, require
from test_aster_cell_styles import invoke
from test_aster_paragraph_reset import fixture, CELL, P
from test_aster_word_parts import DOC, RELS, TYPES, entries, write
from test_word_desktop import REDO, UNDO
from toolchain import aster_office_baseline

SAVE = dict(action="save")
COMMENT = dict(action="add_comment", paragraph=1, author="Reviewer", text="核对 & 确认")
COMMIT = dict(action="input", type="ime_commit", text="新段落 <&>")


def check_parts(before, after, changed):
    for name in before.keys() | after.keys():
        if name not in changed:
            require(before[name] == after[name], f"unexpected change to {name}")
        if name.endswith((".xml", ".rels")):
            ET.fromstring(after[name])


def audit(ref, folder):
    seed = fixture(ref, folder)
    invoke(ref, "add", seed, "/body", "--type", "paragraph", "--text", "Final")
    for kind in ("header", "footer"):
        invoke(ref, "add-part", seed, "/", "--type", kind)
    original = entries(seed)
    for kind in ("header", "footer"):
        name = f"word/{kind}1.xml"
        para = f"<w:p><w:r><w:t>{kind}</w:t></w:r></w:p>"
        original[name] = original[name].replace(b"<w:p/>", para.encode())
    alias = original[DOC].replace(b"w:", b"d:").replace(b"xmlns:w=", b"xmlns:d=")
    path = folder / "另名 Word.docx"

    def get(target):
        return invoke(ref, "get", path, target, "--depth", "3")["node"]

    for document in (alias, alias.replace(b"<d:body>", b'<d:body xmlns:w="urn:vendor">')):
        parts = {**original, DOC: document}
        write(path, parts)
        before = {key: get(key) for key in (P, CELL, "/body/p[2]", "/header[1]", "/footer[1]")}
        require(before[P]["children"][1]["format"]["bold"] == "true", "fixture lost bold span")
        require(before[CELL]["text"] == "ABCDEFGHI", "fixture lost cell")
        state = desktop([path], [COMMIT, COMMIT, SAVE])
        require(not state["dirty"] and state["saveCount"] == 1, "append receipt")
        # The writer projection exposes the existing table as a block. Two
        # appended paragraphs therefore produce three original blocks plus two
        # new blocks after reopening.
        require(reopen(path)["docBlocks"] == 5, "append lost on reopen")
        saved = entries(path)
        check_parts(parts, saved, {DOC})
        require(saved[DOC].endswith(document[document.index(b"<d:sectPr>"):]), "section changed or moved")
        for n in (3, 4):
            require(get(f"/body/p[{n}]")["text"] == COMMIT["text"], "missing appended paragraph")
        state = desktop([path], [COMMENT, SAVE])
        require(not state["dirty"] and state["saveCount"] == 1, "comment receipt")
        require(reopen(path)["comments"] == 1, "comment lost on reopen")
        check_parts(saved, entries(path), {DOC, RELS, TYPES, "word/comments.xml", "word/commentsExtended.xml"})
        note = get("/comments/comment[1]")
        require(note["text"] == COMMENT["text"] and note["format"]["anchoredTo"] == P, "comment anchor")
        for target, node in before.items():
            require(get(target) == node, f"changed pre-existing node {target}")

    # Replace across run boundaries. The same keystrokes on canonical,
    # aliased and locally rebound tags must preserve the original run styles.
    edit = [dict(action="select_text", paragraph=1, start=1, end=8),
            dict(action="input", type="ime_commit", text="文档<&>🌟a")]
    mixed = alias.replace(b"<d:body>", b'<d:body xmlns:w="urn:vendor">').replace(
        b"<d:t>DEF</d:t>",
        b'<txt:t xmlns:txt="http://schemas.openxmlformats.org/wordprocessingml/2006/main">DEF</txt:t>', 1)
    for document in (original[DOC], alias, mixed):
        parts = {**original, DOC: document}
        for history, runs in (([], ["A文档", "<&>", "🌟aI"]), ([UNDO], ["ABC", "DEF", "GHI"]),
                              ([UNDO, REDO], ["A文档", "<&>", "🌟aI"])):
            write(path, parts)
            before = {key: get(key) for key in (CELL, "/body/p[2]", "/header[1]", "/footer[1]")}
            state = desktop([path], edit + history + [SAVE])
            require(not state["dirty"] and state["saveCount"] == 1, "inline receipt")
            require(reopen(path)["docBlocks"] == 3, "inline edit changed paragraph count")
            saved = entries(path)
            check_parts(parts, saved, {DOC})
            expected = document
            for old, value in zip((b"ABC", b"DEF", b"GHI"), runs):
                escaped = value.replace("<&>", "&lt;&amp;&gt;")
                expected = expected.replace(b">" + old + b"<", f">{escaped}<".encode(), 1)
            require(saved[DOC] == expected, "inline edit changed unrelated markup")
            paragraph = get(P)
            require([r["text"] for r in paragraph["children"]] == runs, "incorrect run allocation")
            require(paragraph["children"][1]["format"]["bold"] == "true", "bold run lost")
            require(paragraph["style"] == "Title" and paragraph["format"]["alignment"] == "right",
                    "paragraph style lost")
            for target, node in before.items():
                require(get(target) == node, f"inline edit changed {target}")

    # Section properties are optional. Mixed batches must flush pending
    # paragraphs before a comment, including an anchor on a self-closing p.
    blank = alias.split(b"<d:body>")[0] + b"<d:body><d:p/></d:body></d:document>"
    write(path, {**original, DOC: blank})
    mixed = desktop([path], [COMMIT, COMMENT, COMMIT, SAVE])
    require(mixed["saveCount"] == 1 and reopen(path)["docBlocks"] == 3, "mixed edit lost")
    require(get("/comments/comment[1]")["format"]["anchoredTo"] == P, "empty paragraph anchor")
    for n in (2, 3):
        require(get(f"/body/p[{n}]")["text"] == COMMIT["text"], "mixed append order")

    # Invalid source and invalid target must not overwrite the supplied package.
    foreign = alias.replace(b"<d:t>DEF", b'<d:t xmlns:d="urn:vendor">DEF', 1)
    for source, action in ((alias.replace(b"<d:body>", b"<d:body><bad:p/>"), COMMIT),
                           (foreign, edit),
                           (alias, {**COMMENT, "paragraph": 99})):
        write(path, {**original, DOC: source})
        data = path.read_bytes()
        script = folder / "rejected.json"
        script.write_text(json.dumps((action if isinstance(action, list) else [action]) + [SAVE]), encoding="utf-8")
        failed = subprocess.run([journeys.APP, "--open", path, "--script", script],
                                cwd=folder, capture_output=True, timeout=30)
        require(failed.returncode == 1 and data == path.read_bytes(), "failed edit changed input")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    journeys.APP = args.app.resolve(strict=True)
    with TemporaryDirectory(prefix="word alias ") as tmp:
        audit((args.aster or aster_office_baseline()).resolve(strict=True), Path(tmp))
    print(json.dumps({"ok": True, "roundTrips": 14, "rejected": 3}))
