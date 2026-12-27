"""Check Word selection history and unchanged DOCX parts through the desktop input loop."""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

import aster_journeys as journeys
from aster_journeys import desktop, fixtures, parts, reopen, require, tracked_document, word_summary

BODY = "word/document.xml"


def key(name, mods=0):
    return dict(action="input", type="key", key=name, mods=mods)


def commit(value):
    return dict(action="input", type="ime_commit", text=value)


CLICK = dict(action="input", type="click", x=410, y=230)
SELECT = [CLICK, key("a", 1)]
END = SELECT + [key("ArrowRight")]
UNDO, REDO, SAVE = key("z", 1), key("z", 5), key("s", 1)


def checked_edit(path, actions, expected, saves=1, other=None):
    initial = parts(path)
    state = desktop([path] if other is None else [path, other], actions)
    require(not state["dirty"] and state["saveCount"] == saves, f"Unexpected save state {state}")
    actual = parts(path)
    require(actual == {**initial, BODY: expected}, f"Unexpected DOCX change {actual[BODY]}")
    require(reopen(path)["docBlocks"] == 1, "Inline edit created another paragraph")
    return state


def heading_cases(path):
    fixtures.make_docx(path, ["新项目方案"])
    package = parts(path)
    package[BODY] = package[BODY].replace("<w:p>", '<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr>')
    updated = "Aster 文档 中文🌟"
    cases = []
    for name, history, value in [("heading", [], updated), ("heading-undo", [UNDO], "新项目方案"),
                                 ("heading-redo", [UNDO, REDO], updated)]:
        fixtures.write_zip(path, package)
        actions = SELECT + [commit(updated)] + history + [SAVE]
        checked_edit(path, actions, package[BODY].replace("新项目方案", value))
        cases.append(name)
    return cases


def tracked_cases(path, other):
    tracked_document(path)
    first, second = " Plain edit🌟", " After reopen"
    initial = parts(path)[BODY]
    added = '<w:r><w:t xml:space="preserve">' + first + '</w:t></w:r>'
    one = initial.replace("</w:p>", added + "</w:p>")
    two = one.replace(first, first + second)
    checked_edit(path, END + [commit(first), SAVE], one)
    checked_edit(path, END + [commit(second), SAVE], two)
    require(word_summary(path) == dict(tracking=False, trackingXml="false", insertions=1, revisionText="Reviewed",
                                      revisionAuthors=["Reviewer"], text="OriginalReviewed" + first + second),
            "Existing revision was relabeled or extended")
    tracked_document(path)
    fixtures.make_docx(other, ["Other"])
    untouched = other.read_bytes()

    def switch(index):
        return dict(action="switch_tab", index=index)

    actions = [switch(0)] + END + [commit(first), switch(1), switch(0), commit(second), SAVE]
    checked_edit(path, actions, two, other=other)
    require(other.read_bytes() == untouched, "Inactive document changed")
    return ["tracking-off", "reopen", "switch-tabs"]


def contract_cases(path):
    fixtures.make_docx(path, ["ABC"])
    package = parts(path)
    contract = ('<w:p><w:pPr><w:keepNext/></w:pPr><w:bookmarkStart w:id="7" w:name="price"/>'
                '<w:r><w:t>价</w:t></w:r><w:r w:rsidR="000000AB"><w:rPr><w:b/><w:color w:val="336699"/></w:rPr>'
                '<w:t>100</w:t></w:r><w:bookmarkEnd w:id="7"/><w:r><w:rPr><w:i/></w:rPr>'
                '<w:t>元🌟</w:t></w:r></w:p>')
    original = package[BODY].replace('<w:p><w:r><w:t xml:space="preserve">ABC</w:t></w:r></w:p>', contract)
    package[BODY] = original
    # Create a backwards selection using actual keyboard events, over just the bold amount.
    select = [CLICK, key("End")] + [key("ArrowLeft")] * 2 + [key("ArrowLeft", 4)] * 3
    edit = select + [commit("200")]
    cases = [
        ("replace", edit, "200", (6, 6)),
        ("undo", edit + [UNDO], "100", (6, 3)),
        ("redo", edit + [UNDO, REDO], "200", (6, 6)),
        ("branch", edit + [UNDO, commit("350")], "350", (6, 6)),
        ("resume", edit + [UNDO, REDO, commit("0")], "2000", (7, 7)),
        ("save-undo", edit + [SAVE, UNDO, commit("80")], "80", (5, 5)),
        ("format-undo", select + [key("b", 1), UNDO, commit("410")], "410", (6, 6)),
    ]
    for name, commands, value, positions in cases:
        fixtures.write_zip(path, package)
        expected = original.replace("<w:t>100</w:t>", f"<w:t>{value}</w:t>")
        state = checked_edit(path, commands + [SAVE], expected, 1 + commands.count(SAVE))
        require((state["paragraph"], state["anchorByte"], state["caretByte"]) == (1, *positions), name)
    fixtures.write_zip(path, package)
    commands = [CLICK, key("End"), key("Backspace"), UNDO, commit("!"), SAVE]
    checked_edit(path, commands, original.replace("元🌟", "元🌟!"))
    return [case[0] for case in cases] + ["grapheme-backspace-undo"]


def rejected_cases(path):
    script = path.parent / "protected.json"
    cases = []
    for name, start, end in [("inside", 12, 12), ("crossing", 7, 9), ("tracking-on", 16, 16)]:
        tracked_document(path)
        if name == "tracking-on":
            package = parts(path)
            package["word/settings.xml"] = package["word/settings.xml"].replace('"false"', '"true"')
            fixtures.write_zip(path, package)
        before = path.read_bytes()
        commands = [dict(action="select_text", paragraph=1, start=start, end=end), commit("!"), SAVE]
        script.write_text(json.dumps(commands), encoding="utf-8")
        result = subprocess.run([journeys.APP, "--open", path, "--script", script], cwd=path.parent,
                                capture_output=True, timeout=30)
        require(result.returncode == 1 and b"invalid_docx_edit" in result.stderr and before == path.read_bytes(), name)
        cases.append(name)
    return cases


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    journeys.APP = parser.parse_args().app.resolve(strict=True)
    with TemporaryDirectory(prefix="koffice-word-") as tmp:
        path = Path(tmp) / "项目 合同.docx"
        cases = heading_cases(path)
        cases.extend(tracked_cases(path, Path(tmp) / "B.docx"))
        cases.extend(contract_cases(path))
        cases.extend(rejected_cases(path))
    print(json.dumps(dict(ok=True, count=len(cases), cases=cases)))


if __name__ == "__main__":
    main()
