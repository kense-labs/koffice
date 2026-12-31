"""Apply the desktop style gallery and shortcuts, then reopen through Aster."""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET

import aster_journeys as journeys
from aster_journeys import desktop, fixtures, reopen, require
from test_aster_cell_styles import invoke
from test_aster_paragraph_reset import P, fixture
from test_aster_word_parts import DOC, entries, write
from test_word_desktop import REDO, SAVE, UNDO, commit, key
from test_word_desktop_namespaces import check_parts
from test_word_desktop_styles import NS, SELECT, WORD
from toolchain import aster_office_baseline


STYLES = "word/styles.xml"
TITLE = b'<w:pStyle w:val="Title"/>'


def button(level):
    return dict(action="input", type="click", x=885 + level * 66, y=62)


def audit(ref, root):
    seed = fixture(ref, root)
    invoke(ref, "add", seed, "/body", "--type", "paragraph", "--text", "尾段")
    original = entries(seed)
    plain = original[DOC].replace(TITLE, b"", 1)
    base = {**original, DOC: plain}
    alias = plain.replace(b"w:", b"d:").replace(b"xmlns:w=", b"xmlns:d=")
    default = alias.replace(b"<d:document ", f'<document xmlns="{NS}" xmlns:w="urn:vendor" '.encode(), 1)
    default = default.replace(b"<d:", b"<").replace(b"</d:", b"</")
    first = b"<d:r><d:t>ABC</d:t></d:r>"
    link = alias.replace(first, b'<d:hyperlink d:anchor="Page">' + first + b"</d:hyperlink>", 1)
    path = root / "标题 headings.docx"
    checks = 0

    def check(before, actions, level, history, *, other=None, expected=None, width=1280):
        nonlocal checks
        write(path, before)
        prefix = [dict(action="switch_tab", index=0)] if other else []
        state = desktop([path, other] if other else [path], prefix + [SELECT] + actions + [SAVE], width=width)
        require(not state["dirty"] and state["saveCount"] == 1, "save did not complete")
        require((state["paragraph"], state["anchorByte"], state["caretByte"]) == (1, 8, 1), "selection changed")
        require((state["undoDepth"], state["redoDepth"]) == history, "bad history")
        after = entries(path)
        check_parts(before, after, {DOC, STYLES})
        if expected:
            require(expected == after, "unexpected package difference")
        table = next(t for t in (b"<d:tbl ", b"<w:tbl ", b"<tbl ") if t in before[DOC])
        require(after[DOC].endswith(before[DOC][before[DOC].index(table):]), "table or tail changed")
        # The imported fixture includes a table block in addition to its two
        # Word paragraphs.
        require(reopen(path)["docBlocks"] == 3, "reopen")
        node = invoke(ref, "get", path, P, "--depth", "3")["node"]
        require(node["text"] == "ABCDEFGHI" and node["format"]["alignment"] == "right", "text/alignment")
        require(node["children"][1]["format"]["bold"] == "true", "bold run changed")
        if level:
            style_id = f"Heading{level}"
            require(node["style"] == style_id and node["format"]["styleName"] == f"Heading {level}", "style")
            styles = ET.fromstring(after[STYLES])
            defs = styles.findall(f"{WORD}style[@{WORD}styleId='{style_id}']")
            require(len(defs) == 1 and defs[0].get(WORD+"type") == "paragraph", "style count or type")
        else:
            require("style" not in node, "heading persisted")
        if before[DOC] == link:
            require(node["children"][0]["format"]["target"] == "Page", "link changed")
        checks += 1
        return after

    for level in (1, 2, 3):
        styled = check(base, [button(level)], level, (1, 0))
        if level == 2:
            for width in (320, 375, 420):
                # Page past the right edge. The disabled arrow must consume
                # clicks without editing the document or moving the selection.
                right = dict(action="input", type="click", x=width-17, y=72)
                left = dict(right, x=17)
                end = [left] + [right]*6
                check(base, end + [dict(button(2), x=width-218)], 2, (1, 0),
                      width=width, expected=styled)
                write(path, base)
                state = desktop([path], end + [dict(right, x=width-88)], width=width)
                require(state["dialog"] == 1 and not state["dirty"], f"Find at {width}px")
                # Return to the left edge and compare each target with
                # the package produced by the corresponding shortcut.
                for x, letter, mods in ((176, "b", 1), (204, "i", 1), (232, "u", 1), (260, "x", 5)):
                    write(path, base)
                    actions = [SELECT] + end + [left]*6 + [dict(right, x=x, y=80), SAVE]
                    state = desktop([path], actions, width=width)
                    require(state["dialog"] == 0 and state["undoDepth"] == 1, f"{letter} at {width}px")
                    result = entries(path)
                    write(path, base)
                    desktop([path], [SELECT, key(letter, mods), SAVE])
                    require(result == entries(path) and result[DOC] != plain, f"wrong {letter} at {width}px")
        check(base, [key(str(level), 9)], level, (1, 0), expected=styled)
        check(base, [key(str(level), 10), UNDO], 0, (0, 1), expected=base)
        check(base, [key(str(level), 10), UNDO, REDO], level, (1, 0), expected=styled)
        check(styled, [button(level)], level, (0, 0), expected=styled)
        reset = check(styled, [button(0)], 0, (1, 0))
        require(reset[DOC] == plain and reset[STYLES] == styled[STYLES], "normal changed unrelated bytes")
        check(styled, [key("N", 5)], 0, (1, 0), expected=reset)
        check(styled, [key("n", 6), UNDO], level, (0, 1), expected=styled)

    for fragment in (alias, default, link):
        check({**base, DOC: fragment}, [button(1), key("3", 9), UNDO, REDO], 3, (2, 0))
    other = root / "other.docx"
    fixtures.make_docx(other, ["其他"])
    untouched = other.read_bytes()
    check(base, [button(2), dict(action="switch_tab", index=1), dict(action="switch_tab", index=0),
                 UNDO, REDO], 2, (1, 0), other=other)
    require(other.read_bytes() == untouched, "inactive tab changed")

    # The pinned journey's minimal DOCX has no styles part or owner relationships.
    fixtures.make_docx(path, ["新项目方案"])
    minimal = entries(path)
    cursor = dict(action="select_text", paragraph=1, start=0, end=0)
    desktop([path], [cursor, button(1), SAVE])
    after = entries(path)
    rels = "word/_rels/document.xml.rels"
    check_parts(minimal, after, {DOC, STYLES, rels, "[Content_Types].xml"})
    require(set(after) == set(minimal) | {STYLES, rels}, "unexpected generated part")
    require(reopen(path)["docBlocks"] == 1, "minimal reopen")
    node = invoke(ref, "get", path, P)["node"]
    require(node["text"] == "新项目方案" and node["style"] == "Heading1", "minimal readback")
    checks += 1

    # Replay the original journey on a saved K heading, including the
    # ribbon undo/redo clicks. Aster get verifies the exported style.
    rows, _ = journeys.reference()
    journey = next(row for row in rows if row["name"] == "document-edit-history-docx")
    replacement = journeys.value(journey, "replace-document")
    undo = dict(action="input", type="click", x=18, y=18)
    redo = dict(action="input", type="click", x=45, y=18)
    focus = dict(action="input", type="click", x=410, y=230)
    for events, expected in [([], replacement), ([undo], "新项目方案"), ([undo, redo], replacement)]:
        write(path, after)
        desktop([path], [focus, key("a", 1), commit(replacement)] + events + [SAVE])
        check_parts(after, entries(path), {DOC})
        require(reopen(path)["docBlocks"] == 1, "heading edited into multiple paragraphs")
        saved = invoke(ref, "get", path, P)["node"]
        require(saved["text"] == expected and saved["style"] == "Heading1", "heading lost during edit")
        checks += 1

    numbered = base[STYLES].replace(b"</w:styles>", b'<w:style w:type="paragraph" w:styleId="Heading2">'
                                    b'<w:pPr><w:numPr/></w:pPr></w:style></w:styles>')
    foreign = original[DOC].replace(b'w:val="Title"', b'w:val="Heading1" xmlns:v="urn:vendor" v:val="extra"', 1)
    invalid = [original, {**base, STYLES: numbered}, {**base, DOC: foreign},
               {**base, DOC: plain.replace(b"<w:pPr>", b"<w:pPr><w:numPr/>", 1)},
               {**base, DOC: plain.replace(b"<w:pPr>", b'<w:pPr><w:outlineLvl w:val="0"/>', 1)}]
    for package in invalid:
        write(path, package)
        before = path.read_bytes()
        script = root / "bad.json"
        script.write_text(json.dumps([SELECT, button(2), SAVE]), encoding="utf-8")
        result = subprocess.run([journeys.APP, "--open", path, "--script", script], cwd=root,
                                capture_output=True, timeout=30)
        require(result.returncode == 1 and b"invalid_docx_edit" in result.stderr
                and path.read_bytes() == before, "unsafe heading changed package")
    return dict(roundTrips=checks, rejected=len(invalid))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    journeys.APP = args.app.resolve(strict=True)
    with TemporaryDirectory(prefix="word headings ") as folder:
        print(json.dumps(audit((args.aster or aster_office_baseline()).resolve(strict=True), Path(folder).resolve())))
