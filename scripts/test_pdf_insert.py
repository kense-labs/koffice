"""Check local blank-page insertion through the PDF organizer and workspace script."""
import argparse
import json
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

import aster_journeys as journeys
from aster_journeys import REDO, SAVE, UNDO, desktop, reopen, require
from test_pdf_desktop import click, fixture, text


def inspect_pages(data):
    # Resolve live objects after incremental saves. Older revisions remain in the file.
    pos = int(data.rsplit(b"startxref\n", 1)[1].splitlines()[0])
    index = data[pos:].splitlines()
    require(index[0] == b"xref", "Missing final cross-reference table")

    def obj(ref):
        offset = int(index[ref + 2][:10])
        require(data.startswith(f"{ref} 0 obj\n".encode(), offset), f"Invalid object {ref}")
        return data[offset:data.index(b"\nendobj", offset)]

    def refs(raw, key):
        items = re.search(key + rb"\s*\[([^]]*)\]", raw)[1]
        return [int(n) for n in re.findall(rb"(\d+) 0 R", items)]

    kids = refs(obj(2), b"/Kids")
    require(len(kids) == len(set(kids)) == int(re.search(rb"/Count (\d+)", obj(2))[1]), "Page count")
    result = []
    for page_id in kids:
        page = obj(page_id)
        if page_id in (3, 4, 5):
            n = page_id - 3
            require(f"/MediaBox [0 0 {420+n} 595]".encode() in page and f"/Rotate {n*90}".encode() in page,
                    "Original page geometry")
            require(f"/Contents {6+n} 0 R".encode() in page and f"(Alpha page {n+1})".encode() in obj(6+n),
                    "Original page content")
            require(refs(page, b"/Annots") == [10+n], "Existing annotation")
        else:
            require(b"/MediaBox [0 0 595.28 841.89]" in page and b"/Rotate 0" in page and
                    b"/Parent 2 0 R" in page and b"/Contents" not in page, "Blank page geometry or content")
        notes = refs(page, b"/Annots")
        for note in notes:
            require(f"/P {page_id} 0 R".encode() in obj(note), "Detached annotation")
        result.append(page_id if page_id <= 5 else ("annotated" if notes else "blank"))
    return result


def exercise(path):
    source = fixture()
    insert = {"action": "insert_blank_page"}
    org = click(234)
    pressed = [org, click(640, 222)]
    cases = []

    def check(name, actions, pages, selected, saves, *, resume=False):
        if not resume:
            path.write_bytes(source)
        state = desktop([path], actions)
        require(not state["dirty"] and not state["pdfOrganizer"] and state["pdfPage"] == selected
                and state["saveCount"] == saves, name)
        saved = path.read_bytes()
        require(saved.startswith(source) and inspect_pages(saved) == pages, name)
        fresh = reopen(path)
        require(fresh["pdfPages"] == len(pages) and fresh["pdfAnnotations"] == 3 + pages.count("annotated"), name)
        cases.append(name)

    check("button", pressed + [SAVE], [3, "blank", 4, 5], 2, 1)
    check("undo", pressed + [SAVE, UNDO, SAVE], [3, 4, 5], 1, 2)
    require(path.read_bytes() == source, "Undo must restore the original bytes")
    check("redo", [insert, UNDO, REDO, SAVE], [3, "blank", 4, 5], 2, 1)
    check("after-rotated", [org, click(742, 100), click(640, 222), SAVE], [3, 4, "blank", 5], 3, 1)
    check("append", [org, click(742, 100), click(742, 100), insert, SAVE], [3, 4, 5, "blank"], 4, 1)
    check("annotate", [insert, text("校对"), SAVE, insert, SAVE], [3, "annotated", "blank", 4, 5], 3, 2)
    check("reopen", [insert, SAVE], [3, "blank", "annotated", "blank", 4, 5], 2, 1, resume=True)
    invalid = path.parent / "invalid.json"
    invalid.write_text(json.dumps([dict(insert, page=2), SAVE]), encoding="utf-8")
    before = path.read_bytes()
    result = subprocess.run([journeys.APP, "--open", path, "--script", invalid],
                            cwd=path.parent, capture_output=True, timeout=30)
    require(result.returncode == 1 and path.read_bytes() == before, "Unexpected arguments changed file")
    return cases + ["reject-arguments"]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    journeys.APP = parser.parse_args().app.resolve(strict=True)
    with TemporaryDirectory(prefix="koffice-pdf-") as folder:
        cases = exercise(Path(folder) / "PDF 空白页.pdf")
    print(json.dumps(dict(ok=True, count=len(cases), cases=cases)))
