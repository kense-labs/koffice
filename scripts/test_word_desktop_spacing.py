"""Click imported Word paragraphs, type, and verify spacing and text on disk."""
import argparse
from pathlib import Path
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET

import aster_journeys as journeys
from test_aster_cell_styles import invoke
from test_aster_word_parts import DOC, entries, write
from test_word_desktop import SAVE, UNDO, REDO, commit
from test_word_desktop_styles import WORD
from toolchain import aster_office_baseline


def exercise(app, aster, folder):
    journeys.APP = app
    seed = folder / "original.docx"
    invoke(aster, "create", seed)
    words = ["Heading", "A", "B", "C", "D", "E"]
    for word in words:
        invoke(aster, "add", seed, "/body", "--type", "paragraph", "--text", word)
    seed_parts = entries(seed)
    # The page begins below the ribbon and sheet inset. Use the source
    # margin and click inside line six at the editor's default 90% zoom.
    margins = ET.fromstring(seed_parts[DOC]).find(".//" + WORD + "pgMar")
    top = int(margins.get(WORD + "top")) // 15
    spacing = b'<w:pPr><w:spacing w:after="480" w:line="315" w:lineRule="exact"/></w:pPr>'
    for suffix, extra, after in [("normal", b"", 8), ("spaced", spacing, 32)]:
        y = 139 + (top + 5 * 21 + 4 * 8 + after) * 90 // 100 + 8
        path = folder / f"正文 {suffix}.docx"
        xml = seed_parts[DOC].replace(b"<w:p><w:r><w:t>A</w:t>", b"<w:p>" + extra + b"<w:r><w:t>A</w:t>")
        if extra:
            assert xml.count(extra) == 1
        before = {**seed_parts, DOC: xml}
        write(path, before)
        click = dict(action="input", type="click", x=410, y=y)
        state = journeys.desktop([path], [click, commit("！"), UNDO, REDO, SAVE])
        assert state["paragraph"] == 6 and state["undoDepth"] == 1 and not state["dirty"], state
        after = entries(path)
        assert after.keys() == before.keys() and all(after[k] == before[k] for k in before if k != DOC)
        if extra:
            assert after[DOC].count(extra) == 1
        paras = ET.fromstring(after[DOC]).find(WORD + "body").findall(WORD + "p")
        assert ["".join(t.text or "" for t in p.iter(WORD + "t")) for p in paras] == words[:-1] + ["E！"]
        assert journeys.desktop([path], [click])["paragraph"] == 6
        for reader in (app, aster):
            assert invoke(reader, "get", path, "/body/p[6]")["node"]["text"] == "E！"


if __name__ == "__main__":
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("--app", type=Path, required=True)
    args.add_argument("--aster", type=Path)
    options = args.parse_args()
    with TemporaryDirectory(prefix="word spacing ") as folder:
        exercise(options.app.resolve(), (options.aster or aster_office_baseline()).resolve(), Path(folder))
    print("Word default and explicit paragraph click, input, history and reopen passed")
