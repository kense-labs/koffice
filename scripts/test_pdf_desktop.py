"""Exercise local PDF workspace operations and inspect the resulting classic PDF objects."""
import argparse
import json
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

import aster_journeys as journeys
from aster_journeys import REDO, SAVE, UNDO, desktop, reopen, require


def fixture(protection=""):
    objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 3 /Kids [3 0 R 4 0 R 5 0 R] >>"]
    for i in range(3):
        objects.append(f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {420+i} 595] /Rotate {90*i} "
                       f"/Contents {6+i} 0 R /Resources << /Font << /F1 9 0 R >> >> /Annots [{10+i} 0 R] >>")
    for i in range(3):
        text = f"BT /F1 14 Tf 20 560 Td (Alpha page {i+1}) Tj ET"
        objects.append(f"<< /Length {len(text)} >>\nstream\n{text}\nendstream")
    objects.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    for i in range(3):
        flags = protection if i == 0 and protection else "/F 4"
        objects.append(f"<< /Type /Annot /Subtype /FreeText /P {3+i} 0 R /Rect [100 300 240 340] "
                       f"/DA (/Helv 12 Tf 0 g) /Contents (Page {i+1}) /NM (note-{i+1}) {flags} >>")
    if protection.startswith("/AP "):
        objects.append("<< /Type /XObject /Subtype /Form /BBox [0 0 140 40] /Resources << >> /Length 3 >>\n"
                       "stream\nq Q\nendstream")
    out = bytearray(b"%PDF-1.4\n")
    offsets = []
    for i, obj in enumerate(objects, 1):
        offsets.append(len(out))
        out.extend(f"{i} 0 obj\n{obj}\nendobj\n".encode())
    start = len(out)
    out.extend(f"xref\n0 {len(objects)+1}\n0000000000 65535 f \n".encode())
    for off in offsets:
        out.extend(f"{off:010} 00000 n \n".encode())
    out.extend(f"trailer\n<< /Root 1 0 R /Size {len(objects)+1} >>\nstartxref\n{start}\n%%EOF\n".encode())
    return bytes(out)


def inspect(raw):
    """Follow the latest xref, including older objects retained by incremental saves."""
    start = int(raw.rsplit(b"startxref\n", 1)[1].splitlines()[0])
    lines = raw[start:].splitlines()
    count = int(lines[1].split()[1])
    require(lines[:3] == [b"xref", f"0 {count}".encode(), b"0000000000 65535 f "], "Bad xref")
    objects = {}
    for i in range(1, count):
        offset = int(lines[i+2][:10])
        header = f"{i} 0 obj\n".encode()
        require(raw.startswith(header, offset), f"Bad xref for {i}")
        objects[i] = raw[offset+len(header):raw.index(b"\nendobj", offset)]

    def refs(obj, key):
        items = re.search(key + rb"\s*\[([^]]*)\]", obj)[1]
        return [int(n) for n in re.findall(rb"(\d+) 0 R", items)]

    pages = []
    ids = refs(objects[2], b"/Kids")
    require(len(set(ids)) == len(ids) == int(re.search(rb"/Count (\d+)", objects[2])[1]), "Bad page tree")
    for page_id in ids:
        page = objects[page_id]
        width = int(re.search(rb"/MediaBox \[0 0 (\d+) 595\]", page)[1])
        rotation = int(re.search(rb"/Rotate (\d+)", page)[1])
        n = page_id - 2
        require(f"/Contents {5+n} 0 R".encode() in page and f"(Alpha page {n})".encode() in objects[5+n],
                "Content detached from page")
        notes = []
        for ref in refs(page, b"/Annots"):
            ann = objects[ref]
            require(b"/Subtype /FreeText" in ann and f"/P {page_id} 0 R".encode() in ann, "Annotation detached")
            if ref <= 12:
                require(ref == 9+n and f"/NM (note-{n})".encode() in ann and b"/Rect [100 300 240 340]" in ann,
                        "Existing annotation identity or bounds changed")
            literal, hex_text = re.search(rb"/Contents (?:\(([^)]*)\)|<([A-Fa-f0-9]+)>)", ann).groups()
            notes.append(literal.decode() if literal is not None else bytes.fromhex(hex_text.decode()).decode("utf-16"))
        pages.append((width, rotation, notes))
    return pages


def click(x, y=15):
    return dict(action="input", type="click", x=x, y=y)


def key(name, mods=0):
    return dict(action="shortcut", key=name, mods=mods)


def text(value):
    return dict(action="input", type="ime_commit", text=value)


def exercise(path):
    source = fixture()
    a, b, c = (420, 0, ["Page 1"]), (421, 90, ["Page 2"]), (422, 180, ["Page 3"])
    original = [a, b, c]
    cases = []
    path.write_bytes(source)
    viewer = [journeys.APP, "--pdf-read-only", "--open", path]
    for width in ("375", "1280"):
        state = json.loads(subprocess.check_output([*viewer, "--width", width], cwd=path.parent, timeout=30))
        require(state["pdfReadOnly"] and not state["dirty"] and state["pdfPages"] == 3
                and state["saveCount"] == 0, "incorrect PDF viewer state")
    other = path.with_suffix(".md")
    other.write_text("Alpha")
    script = path.with_suffix(".json")
    script.write_text(json.dumps([dict(action="rotate_pdf", delta=90), SAVE]))
    for cmd in ([*viewer, "--script", script], [*viewer, "--open", other],
                [journeys.APP, "--pdf-read-only", "--open", other]):
        result = subprocess.run(cmd, cwd=path.parent, capture_output=True, timeout=30)
        require(result.returncode != 0 and b"--pdf-read-only" in result.stderr
                and path.read_bytes() == source and other.read_bytes() == b"Alpha", "viewer boundary")
    cases.append("read-only-viewer")


    def check(name, actions, pages, saves, page=1, *, resume=False, same=False):
        if not resume:
            path.write_bytes(source)
        before = path.read_bytes()
        state = desktop([path], actions)
        after = path.read_bytes()
        require(state["saveCount"] == saves and not state["dirty"] and state["pdfPage"] == page, name)
        require(after.startswith(source), f"{name} lost the source revision")
        if same or not saves:
            require(before == after, f"{name} changed the file")
        actual = inspect(after)
        require(actual == pages, f"{name} got {actual!r}")
        for result in [state, reopen(path)]:
            require(result["pdfPages"] == len(pages) and result["pdfRotation0"] == pages[0][1]
                    and result["pdfAnnotations"] == sum(len(item[2]) for item in pages), f"{name} projection")
        cases.append(name)
        return state

    for width in (640, 899, 900, 1280):
        path.write_bytes(source)
        back, forward = (width-120, width-14) if width < 900 else (width-336, width-234)
        for label, xs, page in (("next", [back, forward], 2), ("edge", [forward]*3, 3),
                                ("back", [forward, forward, back], 2)):
            state = desktop([path], [click(x) for x in xs], width=width)
            require(state["pdfPage"] == page and state["undoDepth"] == state["saveCount"] == 0
                    and not state["dirty"] and path.read_bytes() == source, f"PDF {label} at {width}")
            cases.append(f"page-{label}-{width}")

    tool = click(434)
    place = [tool, click(610, 260), text("Reviewed")]

    def modified(value):
        return [(420, 0, ["Page 1", value]), b, c]

    cluster = "👩‍💻"
    middle = place[:2] + [text("甲" + cluster + "B"), key("ArrowLeft"), key("ArrowLeft", 2)]
    state = check("replace-grapheme", middle + [text("乙"), SAVE], modified("甲乙B"), 1)
    require(state["pdfCaretByte"] == state["pdfAnchorByte"] == 6 and state["pdfTextBytes"] == 7, state)
    state = check("undo-range", middle + [text("乙"), UNDO, SAVE], modified("甲" + cluster + "B"), 1)
    require(state["pdfCaretByte"] == 3 and state["pdfAnchorByte"] == 3+len(cluster.encode()), state)
    check("redo-range", middle + [text("乙"), UNDO, REDO, text("!"), SAVE], modified("甲乙!B"), 1)
    check("forward-delete", middle + [key("ArrowLeft"), key("Delete"), SAVE], modified("甲B"), 1)
    check("collapse-right", middle + [key("ArrowRight"), key("Backspace"), SAVE], modified("甲B"), 1)
    check("select-all", place + [key("a", 1), text("合约"), SAVE], modified("合约"), 1)
    check("insert-after-save", place + [key("Home"), key("ArrowRight"), SAVE, text("!"), SAVE],
          modified("R!eviewed"), 2)
    check("combining", place[:2] + [text("e\u0301Z"), key("Home"), key("Delete"), SAVE], modified("Z"), 1)
    check("backspace", place + [key("Backspace"), SAVE], modified("Reviewe"), 1)
    check("typing-redo", place + [UNDO, REDO, SAVE], modified("Reviewed"), 1)
    check("typing-undo", place + [SAVE, click(162), click(91)], modified("Insert text"), 2)
    check("save-continue", place + [key("s", 1), text(" again"), key("s", 1)], modified("Reviewed again"), 2)
    check("resume", [click(617, 270), text("!"), SAVE], modified("Reviewed again!"), 1, resume=True)
    check("direct", [text("中文"), SAVE, text("🙂"), SAVE], modified("中文🙂"), 2)
    search = [key("f", 1), text("Alpha"), key("Enter")]
    for name, commands, result in [("first", [], 1), ("next", [click(847)], 2),
                                   ("wrap", [click(825)], 3), ("clear", [click(800), click(847)], 0)]:
        state = check(name, search + commands, original, 0, max(1, result))
        require(state["pdfResult"] == result and state["pdfMatches"] == (3 if result else 0)
                and state["pdfSearchFocused"] and state["pdfQueryBytes"] == (5 if result else 0), name)
    existing = [(420, 0, ["Page 1!"]), b, c]
    edit_first = [click(654, 431), text("!"), SAVE]
    check("cancel-placement", [tool, click(274)] + edit_first, existing, 1)
    check("search-then-edit", [tool, click(580), text(" Alpha "), key("Enter")] + edit_first, existing, 1)
    check("escape-after-search", [tool] + search + [key("Escape")] + edit_first, existing, 1)
    check("undo-existing-edit", edit_first + [UNDO, SAVE], original, 2, same=True)
    trimmed = check("trim-query", [key("f", 1), text(" Alpha "), key("Enter")], original, 0)
    require(trimmed["pdfMatches"] == 3, "Whitespace changed the result count")
    org, later, earlier, select = click(234), click(641, 141), click(523, 141), click(742, 100)
    remove = click(744, 142)
    delete = [org, select, remove, key("Enter")]
    rotate = [org, click(630, 180)]
    rotated = [(420, 90, ["Page 1"]), b, c]
    check("rotate-undo", rotate + [SAVE, UNDO, SAVE], original, 2, same=True)
    check("rotate-redo", rotate + [SAVE, UNDO, SAVE, REDO, SAVE], rotated, 3)
    check("edit-rotated", [click(770, 400), text("!"), SAVE], [(420, 90, ["Page 1!"]), b, c], 1, resume=True)
    check("move", [org, later, SAVE], [b, a, c], 1, 2)
    check("resave", [SAVE], [b, a, c], 1, resume=True, same=True)
    check("undo-move", [org, select, earlier, SAVE, UNDO, SAVE], [b, a, c], 2, 2, resume=True, same=True)
    check("cancel-delete", [org, select, remove, key("Escape")], original, 0, 2)
    check("delete", delete + [SAVE], [a, c], 1, 2)
    check("undo-delete", delete + [SAVE, UNDO, SAVE], original, 2, 2, same=True)
    check("redo-delete", delete + [UNDO, REDO, SAVE], [a, c], 1, 2)
    check("delete-end", delete + [SAVE], [a], 1, resume=True)
    check("protect-last", [org, remove, key("Enter"), key("Escape")], [a], 0, resume=True)
    script = path.parent / "protected.json"
    script.write_text(json.dumps(edit_first), encoding="utf-8")
    for name, field in [("read-only", "/F 64"), ("locked", "/F 128"), ("locked-contents", "/F 512"),
                        ("rich-text", "/RC (Formatted)"), ("appearance", "/AP << /N 13 0 R >>")]:
        protected = fixture(field)
        path.write_bytes(protected)
        require(reopen(path)["pdfAnnotations"] == 3, name)
        rejected = subprocess.run([journeys.APP, "--open", path, "--script", script, "--width", "1280",
                                   "--height", "900"], cwd=path.parent, capture_output=True, timeout=30)
        require(rejected.returncode == 1 and b"invalid_edit" in rejected.stderr and path.read_bytes() == protected,
                f"{name} did not reject the edit cleanly")
        cases.append(name)
    return cases


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    args = parser.parse_args()
    journeys.APP = args.app.resolve(strict=True)
    with TemporaryDirectory(prefix="koffice-pdf-") as folder:
        cases = exercise(Path(folder) / "PDF 批注.pdf")
    print(json.dumps(dict(ok=True, count=len(cases), cases=cases)))


if __name__ == "__main__":
    main()
