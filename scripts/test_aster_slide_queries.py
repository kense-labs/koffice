"""Compare presentation node paths, order, visibility, notes and selectors."""
import argparse
from collections import Counter
from copy import deepcopy
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from test_aster_annotations import small_png
from test_aster_cell_styles import invoke
from test_aster_sheet_copy import read
from test_aster_slide_arrange import drawing_fixture, FIRST, PAGE
from toolchain import ROOT, aster_office_baseline, sha256_file

P = "http://schemas.openxmlformats.org/presentationml/2006/main"
A = "http://schemas.openxmlformats.org/drawingml/2006/main"
R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
REL = "http://schemas.openxmlformats.org/package/2006/relationships"
CT = "http://schemas.openxmlformats.org/package/2006/content-types"


def decorate(source, result):
    parts = read(source)
    slide = ET.fromstring(parts[PAGE])
    slide.set("show", "0")
    group = slide.find("./{*}cSld/{*}spTree/{*}grpSp")
    shape = group.find("./{*}sp/{*}nvSpPr/{*}cNvPr")
    ET.SubElement(shape, f"{{{A}}}hlinkClick", action="ppaction://hlinkshowjump?jump=nextslide")
    for tag, number in (("pic", "40"), ("graphicFrame", "41")):
        copy = deepcopy(slide.find("./{*}cSld/{*}spTree/{*}" + tag))
        copy.find(".//{*}cNvPr").set("id", number)
        group.append(copy)
    parts[PAGE] = ET.tostring(slide, encoding="utf-8", xml_declaration=True)
    links = "ppt/slides/_rels/slide1.xml.rels"
    rels = ET.fromstring(parts[links])
    ET.SubElement(rels, f"{{{REL}}}Relationship", Id="rId90", Type=R + "/notesSlide",
                  Target="../notesSlides/notesSlide1.xml")
    parts[links] = ET.tostring(rels, encoding="utf-8", xml_declaration=True)
    notes = "ppt/notesSlides/notesSlide1.xml"
    types = ET.fromstring(parts["[Content_Types].xml"])
    ET.SubElement(types, f"{{{CT}}}Override", PartName="/" + notes,
                  ContentType="application/vnd.openxmlformats-officedocument.presentationml.notesSlide+xml")
    parts["[Content_Types].xml"] = ET.tostring(types, encoding="utf-8", xml_declaration=True)
    parts[notes] = (f'<p:notes xmlns:p="{P}" xmlns:a="{A}"><p:cSld><p:spTree><p:sp><p:txBody>'
                    '<a:p><a:r><a:t>Notes</a:t></a:r></a:p><a:p/><a:p><a:r><a:t>备忘</a:t></a:r></a:p>'
                    '</p:txBody></p:sp></p:spTree></p:cSld></p:notes>').encode("utf-8")
    with ZipFile(result, "w") as package:
        for key, payload in parts.items():
            package.writestr(key, payload)


def descendants(node):
    yield node
    for child in node.get("children", []):
        yield from descendants(child)


def exercise(cli, reference):
    binaries = [p.resolve(strict=True) for p in (reference, cli)]
    hashes = [sha256_file(p) for p in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    counts = Counter()

    def call(binary, *args, reject=False):
        counts["commands"] += 1
        return invoke(binary, *args, reject=reject)

    def check(expected, actual, label):
        if expected != actual:
            raise ValueError((label, str(expected)[:370], str(actual)[:370]))
        counts["checks"] += 1

    with TemporaryDirectory(prefix="KOffice 演示查询 ") as directory:
        root = Path(directory)
        deck = root / "演示.pptx"
        author = binaries[0]
        call(author, "create", deck)
        call(author, "add", deck, "/", "--type", "slide", "--text", "First")
        call(author, "add", deck, FIRST, "--type", "shape", "--text", "Body")
        call(author, "add", deck, FIRST, "--type", "table", "--rows", "2", "--cols", "2")
        call(author, "add", deck, "/", "--type", "slide", "--text", "Other ÉTÉ İPEK ΟΣ ΜΈΣΟΣ ΣΣ WORLD ПРИВЕТ")
        call(author, "add", deck, FIRST, "--type", "comment", "--text", "Review", "--author", "Li")
        image = root / "蓝 图.png"
        image.write_bytes(small_png())
        call(author, "add", deck, FIRST, "--type", "picture", "--input", image, "--alt", "Bird")
        call(author, "set", deck, FIRST + "/shape[1]", "--location", "slide[2]")
        call(author, "add-part", deck, FIRST, "--type", "chart")
        grouped = root / "组合.pptx"
        drawing_fixture(deck, grouped)
        doc = root / "测试.pptx"
        decorate(grouped, doc)
        before = doc.read_bytes()

        def node(binary, path, depth):
            return call(binary, "get", doc, path, "--depth", str(depth))["node"]

        trees = [node(b, "/", 12) for b in binaries]
        expected, actual = [list(descendants(tree)) for tree in trees]
        check([n["path"] for n in expected], [n["path"] for n in actual], "node order")
        for left, right in zip(expected, actual):
            path = left["path"]
            shallow = {k: v for k, v in left.items() if k != "children"}
            check(shallow, {k: v for k, v in right.items() if k != "children"}, path)
            for b in binaries:
                check(shallow, node(b, path, 0), (b.name, path))
            counts["nodes"] += 1
        for suffix in ("placeholder[1]", "placeholder[+1]", "placeholder[01]", "placeholder[title]", "placeholder[body]", "group[1]",
                       "group[1]/shape[1]", "table[1]/col[2]", "table[1]/col[+1]", "table[1]/col[01]",
                       "group[1]/table[1]/col[1]"):
            path = FIRST + "/" + suffix
            for depth in (0, 1, 3):
                check(node(author, path, depth), node(binaries[1], path, depth), (path, depth))
        for selector in (
            "presentation", "slide", "slide[1]", "slide[last()]", "slide[visible=0]", "presentation > slide",
            "shape", "textbox", "shape[1]", "shape[last()]", "placeholder", "title", "title > paragraph > run",
            "paragraph", "p", "run", "r", "table > tr > tc", "slide > table > row > cell", "group > table > tr > tc",
            "slide[1] > shape > p > r", "shape > paragraph", "group > shape > paragraph", "shape > hyperlink",
            "presentation > slide[1] > group > shape > paragraph > run", "run[size>=20pt]", "shape[width>10cm]",
            "group > connection", "slide > connector", "chart", "comment", "slide > note-comment", "notes",
            "slide > notes", "img", "slide > picture", "group > image", "picture:no-alt", "shape:has(title)",
            "shape:contains(été)", "shape:contains(i̇pek)", "shape:contains(ος)", "shape:contains(οσ)",
            "shape:contains(σς)", "shape[text~=привет]",
            "slide:contains(First)", "shape[(title and width>72pt) or name=Label]", "shape[not(title)]",
            "shape, title, paragraph, group > shape", "tc[column=1 or row=2]", "p:empty", "p:text",
            "/slide[1]/shape", "slide[1]!shape", "title, table, image, chart, hyperlink, comment, notes",
        ):
            answers = [call(b, "query", doc, selector) for b in binaries]
            for key in ("matches", "results"):
                check(answers[0][key], answers[1][key], (selector, key))
            counts["selectors"] += 1
        for suffix in ("placeholder[title]", "placeholder[1]", "placeholder[99]", "chart[1]", "connector[1]",
                       "group[1]/connector[1]", "table[1]/col[+1]", "comment[1]", "shape[1]/hyperlink[1]"):
            path = FIRST + "/" + suffix
            errors = [call(b, "find", doc, path, "--find", "First", reject=True) for b in binaries]
            check(*errors, ("find", path))
        check(doc.read_bytes() == before, True, "source unchanged")
    return dict(hashes=hashes, **counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
