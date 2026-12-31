"""Word paragraph splits and joins through native keys, history and Aster readback."""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET

import aster_journeys as journeys
from aster_journeys import desktop, reopen, require
from test_aster_cell_styles import invoke
from test_aster_paragraph_reset import fixture
from test_aster_word_parts import DOC, RELS, entries, write
from test_word_desktop import REDO, SAVE, UNDO, commit, key
from test_word_desktop_namespaces import check_parts
from toolchain import aster_office_baseline

ENTER, BACK, DELETE = key("Enter"), key("Backspace"), key("Delete")
NS = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
WORD = "{" + NS + "}"


def select(row, start, end=None):
    return dict(action="select_text", paragraph=row, start=start, end=start if end is None else end)


def audit(ref, folder):
    seed = fixture(ref, folder)
    invoke(ref, "add", seed, "/body", "--type", "paragraph", "--text", "Last")
    original = entries(seed)
    plain = original[DOC].replace(b"</w:p>", b"</w:p><w:p><w:r><w:t>Second</w:t></w:r></w:p>", 1)
    alias = plain.replace(b"w:", b"d:").replace(b"xmlns:w=", b"xmlns:d=")
    default = alias.replace(b"<d:document ", f'<document xmlns="{NS}" '.encode(), 1)
    default = default.replace(b"<d:", b"<").replace(b"</d:", b"</")
    path = folder / "拆段 合并.docx"
    passed = 0

    def exercise(doc, actions, expected, caret, history=None):
        nonlocal passed
        before = {**original, DOC: doc}
        write(path, before)
        state = desktop([path], actions + [SAVE])
        require(not state["dirty"] and state["saveCount"] == 1 + actions.count(SAVE), "save receipt")
        if history is not None:
            require((state["undoDepth"], state["redoDepth"]) == history, "unexpected history")
        actual = (state["paragraph"], state["anchorByte"], state["caretByte"])
        require(actual == caret, f"selection {actual} expected {caret}")
        after = entries(path)
        check_parts(before, after, {DOC})
        xml = after[DOC]
        table = next(tag for tag in (b"<d:tbl ", b"<w:tbl ", b"<tbl ") if tag in doc)
        require(xml.endswith(doc[doc.index(table):]), "table, trailing paragraph or section changed")
        nodes = ET.fromstring(xml).find(WORD + "body").findall(WORD + "p")
        require(["".join(n.itertext()) for n in nodes] == expected, "paragraph text mismatch")
        # The fixture carries one table block alongside its Word paragraphs.
        require(reopen(path)["docBlocks"] == len(expected) + 1, "desktop reopen mismatch")
        rows = [invoke(ref, "get", path, f"/body/p[{i+1}]", "--depth", "3")["node"]
                for i in range(len(expected))]
        require([r.get("text", "") for r in rows] == expected, "Aster text mismatch")
        passed += 1
        return rows, xml

    for doc in (plain, alias, default):
        split = [select(1, 4), ENTER]
        chunks = ["ABCD", "EFGHI", "Second", "Last"]
        rows, saved = exercise(doc, split, chunks, (2, 0, 0))
        for paragraph in rows[:2]:
            require(paragraph["style"] == "Title" and paragraph["format"]["alignment"] == "right", "lost style")
        require(rows[0]["children"][-1]["format"]["bold"] == "true", "left bold lost")
        require(rows[1]["children"][0]["format"]["bold"] == "true", "right bold lost")
        exercise(saved, [select(2, 0), BACK], ["ABCDEFGHI", "Second", "Last"], (1, 4, 4))
        exercise(doc, split + [UNDO, REDO], chunks, (2, 0, 0))
        _, restored = exercise(doc, [select(1, 7, 2), ENTER, SAVE, UNDO], ["ABCDEFGHI", "Second", "Last"], (1, 7, 2))
        require(restored == doc, "undo changed original XML")
        exercise(doc, [select(1, 7, 2), ENTER, commit("新")], ["AB", "新HI", "Second", "Last"], (2, 3, 3))
        exercise(doc, [select(2, 0), BACK, UNDO, REDO, commit("!")], ["ABCDEFGHI!Second", "Last"], (1, 10, 10))
        exercise(doc, [select(1, 9), DELETE], ["ABCDEFGHISecond", "Last"], (1, 9, 9))
    exercise(plain, [select(1, 0), ENTER], ["", "ABCDEFGHI", "Second", "Last"], (2, 0, 0))
    exercise(plain, [select(1, 9), ENTER, ENTER, commit("尾")],
             ["ABCDEFGHI", "", "尾", "Second", "Last"], (3, 3, 3))
    first = b"<d:r><d:t>ABC</d:t></d:r>"
    linked = alias.replace(first, b'<d:hyperlink d:anchor="Page">' + first + b"</d:hyperlink>", 1)
    rows, _ = exercise(linked, [select(1, 2), ENTER], ["AB", "CDEFGHI", "Second", "Last"], (2, 0, 0))
    require(all(r["children"][0]["format"]["target"] == "Page" for r in rows[:2]), "lost hyperlink")

    unchanged = ["ABCDEFGHI", "Second", "Last"]
    for row, offset, event in ((1, 0, BACK), (3, 4, DELETE)):
        _, saved = exercise(plain, [select(row, offset), event], unchanged, (row, offset, offset), (0, 0))
        require(saved == plain, "boundary key changed XML")
    second = b"<w:p><w:r><w:t>Second</w:t></w:r></w:p>"
    empty = plain.replace(second, b"<w:p/>")
    exercise(empty, [select(2, 0), BACK, commit("!")], ["ABCDEFGHI!", "Last"], (1, 10, 10))
    exercise(empty, [select(2, 0), ENTER, commit("新")], ["ABCDEFGHI", "", "新", "Last"], (3, 3, 3))
    exercise(plain.replace(second, b"<w:p/>" + second), [select(2, 0), DELETE, commit("新")],
             ["ABCDEFGHI", "新Second", "Last"], (2, 3, 3))
    rel_ns = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    outer = f'<d:hyperlink xmlns:rel="{rel_ns}" rel:id="external">'.encode()
    external = alias.replace(first, outer + first + b"</d:hyperlink>", 1)
    url = "https://example.org/word"
    rel = f'<Relationship Id="external" Type="{rel_ns}/hyperlink" Target="{url}" TargetMode="External"/>'
    original[RELS] = original[RELS].replace(b"</Relationships>", rel.encode() + b"</Relationships>")
    rows, _ = exercise(external, [select(1, 1), ENTER], ["A", "BCDEFGHI", "Second", "Last"], (2, 0, 0))
    require(all(r["children"][0]["format"]["target"] == url for r in rows[:2]), "external link lost")

    denied = [(plain, [select(3, 0), BACK]), (plain, [select(2, 6), DELETE])]
    for marker in (b'<w:bookmarkStart w:id="4" w:name="Anchor"/>', b'<w:r><w:fldChar w:fldCharType="begin"/></w:r>',
                   b"<w:r><w:drawing/></w:r>", b'<w:commentRangeStart w:id="4"/>'):
        denied.append((plain.replace(b"</w:pPr>", b"</w:pPr>" + marker, 1), [select(1, 2), ENTER]))
    denied.append((plain.replace(b"</w:pPr>", b"<w:sectPr/></w:pPr>", 1), [select(1, 2), ENTER]))
    denied.extend([
        (external.replace(b'rel:id="external"', b'rel:id="missing"'), [select(1, 1), ENTER]),
        (linked.replace(b"<d:t>ABC</d:t>", b"<d:t/>", 1), [select(1, 1), ENTER]),
        (plain.replace(second, second.replace(b"<w:p>", b'<w:p xml:lang="ja">')), [select(2, 0), BACK]),
    ])
    for doc, actions in denied:
        write(path, {**original, DOC: doc})
        before = path.read_bytes()
        script = folder / "reject.json"
        script.write_text(json.dumps(actions + [SAVE]), encoding="utf-8")
        run = subprocess.run([journeys.APP, "--open", path, "--script", script], cwd=folder,
                             capture_output=True, timeout=30)
        require(run.returncode == 1 and b"invalid_docx_edit" in run.stderr and path.read_bytes() == before,
                f"failed to protect original {actions} {run.stderr[:150]}")
    return dict(ok=True, roundTrips=passed, rejected=len(denied))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    journeys.APP = args.app.resolve(strict=True)
    with TemporaryDirectory(prefix="word paragraph breaks ") as tmp:
        print(json.dumps(audit((args.aster or aster_office_baseline()).resolve(strict=True), Path(tmp))))
