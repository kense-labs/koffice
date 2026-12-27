"""Verify presentation page order and top-level object edits across both native CLIs."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import posixpath
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from test_aster_annotations import small_png
from test_aster_cell_styles import invoke
from test_aster_sheet_copy import read
from toolchain import ROOT, aster_office_baseline, sha256_file

FIRST = "/slide[1]"
SECOND = "/slide[2]"
TOP = FIRST + "/shape[1]"
BODY = FIRST + "/shape[2]"
TABLE = FIRST + "/table[1]"
PEER = SECOND + "/shape[1]"
PAGE = "ppt/slides/slide1.xml"


def drawing_fixture(related, output):
    parts = read(related)
    rels = ET.fromstring(parts["ppt/slides/_rels/slide1.xml.rels"])
    chart_id, = (r.get("Id") for r in rels if r.get("Type").endswith("/chart"))
    p = "{http://schemas.openxmlformats.org/presentationml/2006/main}"
    a = "{http://schemas.openxmlformats.org/drawingml/2006/main}"
    r = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
    chart_ns = "http://schemas.openxmlformats.org/drawingml/2006/chart"
    slide = ET.fromstring(parts[PAGE])
    tree = slide.find("./{*}cSld/{*}spTree")

    def item(parent, tag, identity, label, number):
        node = ET.SubElement(parent, p + tag)
        meta = ET.SubElement(node, p + "nv" + identity + "Pr")
        ET.SubElement(meta, p + "cNvPr", id=str(number), name=label)
        ET.SubElement(meta, p + "cNv" + identity + "Pr")
        ET.SubElement(meta, p + "nvPr")
        return node

    def transform(parent, ns):
        xfrm = ET.SubElement(parent, ns + "xfrm")
        ET.SubElement(xfrm, a + "off", x="914400", y="1800000")
        ET.SubElement(xfrm, a + "ext", cx="360000", cy="720000")
        return xfrm

    def connector(parent, number):
        wire = item(parent, "cxnSp", "CxnSp", f"Wire {number}", number)
        props = ET.SubElement(wire, p + "spPr")
        transform(props, a)
        ET.SubElement(ET.SubElement(props, a + "prstGeom", prst="line"), a + "avLst")

    frame = item(tree, "graphicFrame", "GraphicFrame", "Sales", 5)
    transform(frame, p)
    data = ET.SubElement(ET.SubElement(frame, a + "graphic"), a + "graphicData", uri=chart_ns)
    ET.SubElement(data, "{" + chart_ns + "}chart", {r + "id": chart_id})
    connector(tree, 6)
    group = item(tree, "grpSp", "GrpSp", "Group A", 7)
    xfrm = transform(ET.SubElement(group, p + "grpSpPr"), a)
    ET.SubElement(xfrm, a + "chOff", x="914400", y="1800000")
    ET.SubElement(xfrm, a + "chExt", cx="360000", cy="720000")
    connector(group, 8)
    text = item(group, "sp", "Sp", "Label", 9)
    ET.SubElement(text, p + "spPr")
    body = ET.SubElement(text, p + "txBody")
    ET.SubElement(body, a + "bodyPr")
    ET.SubElement(ET.SubElement(ET.SubElement(body, a + "p"), a + "r"), a + "t").text = "Grouped"
    parts[PAGE] = ET.tostring(slide, encoding="utf-8", xml_declaration=True)
    with ZipFile(output, "w") as package:
        for key, data in parts.items():
            package.writestr(key, data)


def order(parts):
    rels = ET.fromstring(parts["ppt/_rels/presentation.xml.rels"])
    targets = {r.get("Id"): posixpath.normpath(posixpath.join("ppt", r.get("Target"))).lstrip("/")
               for r in rels if r.get("Type").endswith("/slide")}
    presentation = ET.fromstring(parts["ppt/presentation.xml"])
    records = []
    for node in presentation.findall("./{*}sldIdLst/{*}sldId"):
        rid = next(value for key, value in node.attrib.items() if key.endswith("}id"))
        part = targets[rid]
        tree = ET.fromstring(parts[part]).find("./{*}cSld/{*}spTree")
        objects = []
        for item in tree:
            kind = item.tag.split("}")[-1]
            if kind in ("nvGrpSpPr", "grpSpPr", "extLst"):
                continue
            meta = item.find(".//{*}cNvPr")
            objects.append((kind, meta.get("id"), meta.get("name"),
                            tuple(n.text for n in item.iterfind(".//{*}t"))))
        records.append((node.get("id"), part, objects))
    return records


def receipt(data):
    result = {key: data.get(key) for key in
              ("operation", "changed", "path", "with", "resultPath", "result", "to", "position", "kind", "inPlace")}
    if "node" in data:
        result["node"] = data["node"]["path"]
    if "nodes" in data:
        result["nodes"] = [node["path"] for node in data["nodes"]]
    return result


def exercise(cli, reference):
    binaries = [p.resolve(strict=True) for p in (cli, reference)]
    hashes = [sha256_file(p) for p in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def check(actual, expected):
        if actual != expected:
            raise ValueError((actual, expected))
        totals["checks"] += 1

    def call(program, *args, reject=False):
        result = invoke(program, *args, reject=reject)
        totals["commands"] += 1
        return result

    def compare(source, action, reject=False):
        before = source.read_bytes()
        base = read(source)
        projections = []
        for i, program in enumerate(binaries):
            output = root / f"结果 {i}.pptx"
            output.unlink(missing_ok=True)
            op, *args = action
            result = call(program, op, source, *args, "--output", output, reject=reject)
            check(source.read_bytes() == before, True)
            if reject:
                check(output.exists(), False)
                projections.append(result)
                continue
            parts = read(output)
            for reader in binaries:
                check(call(reader, "validate", output)["valid"], True)
            for entry in ET.fromstring(parts["[Content_Types].xml"]).findall("{*}Override"):
                check(entry.get("PartName").lstrip("/") in parts, True)
            delta = {key for key in parts.keys() | base.keys() if parts.get(key) != base.get(key)}
            projections.append((receipt(result), order(parts), delta))
        check(projections[0], projections[1])
        totals["pairs"] += 1

    with TemporaryDirectory(prefix="KOffice 幻灯片 ") as folder:
        root = Path(folder)
        author = binaries[1]
        deck = root / "占位符.pptx"
        single = root / "单页.pptx"
        call(author, "create", deck)
        call(author, "add", deck, "/", "--type", "slide", "--text", "First")
        single.write_bytes(deck.read_bytes())
        call(author, "add", deck, FIRST, "--type", "shape", "--text", "Body")
        call(author, "add", deck, FIRST, "--type", "table", "--rows", "2", "--cols", "2")
        call(author, "add", deck, "/", "--type", "slide", "--text", "Other")
        plain = root / "图形.pptx"
        # The reference program creates placeholders. Remove the body marker
        # to exercise its supported plain-shape copy and removal paths.
        with ZipFile(plain, "w") as package:
            for key, data in read(deck).items():
                if key == PAGE:
                    slide = ET.fromstring(data)
                    parent = slide.findall("./{*}cSld/{*}spTree/{*}sp")[1].find("./{*}nvSpPr/{*}nvPr")
                    parent.remove(parent.find("{*}ph"))
                    data = ET.tostring(slide, encoding="utf-8", xml_declaration=True)
                package.writestr(key, data)
        for action in (
            ("move", FIRST), ("copy", FIRST), ("copy", SECOND, "--index", "0"),
            ("swap", FIRST, SECOND), ("remove", FIRST), ("move", SECOND, "--before", FIRST),
            ("move", TOP), ("move", BODY), ("move", BODY, "--after", TABLE), ("swap", TOP, BODY), ("swap", TOP, TABLE),
            ("swap", TOP, TOP), ("copy", BODY), ("copy", BODY, "--index", "0"), ("remove", BODY),
        ):
            compare(plain, action)
        compare(single, ("remove", FIRST))
        for action in (
            ("copy", FIRST, "--index", "3"), ("copy", FIRST, "--name", "Other"),
            ("move", BODY, "--to", SECOND), ("swap", TOP, PEER), ("swap", FIRST, TOP),
            ("remove", TOP), ("copy", TOP), ("copy", TABLE), ("remove", "/slide[3]"),
        ):
            compare(deck, action, True)
        jump = root / "链接.pptx"
        call(author, "set", plain, BODY, "--location", "slide[2]", "--output", jump)
        compare(jump, ("copy", FIRST), True)
        compare(jump, ("copy", BODY), True)
        compare(jump, ("remove", SECOND), True)
        compare(jump, ("remove", BODY))
        compare(jump, ("move", SECOND, "--index", "0"))
        noted = root / "批注.pptx"
        call(author, "add", deck, FIRST, "--type", "comment", "--text", "Review", "--author", "Li", "--output", noted)
        compare(noted, ("copy", FIRST), True)
        compare(noted, ("remove", FIRST))
        png = root / "小 图.png"
        png.write_bytes(small_png())
        image = root / "图片.pptx"
        call(author, "add", deck, FIRST, "--type", "picture", "--input", png, "--alt", "Bird", "--output", image)
        picture = FIRST + "/picture[1]"
        compare(image, ("copy", FIRST), True)
        compare(image, ("copy", picture), True)
        compare(image, ("move", picture, "--before", TOP))
        compare(image, ("swap", picture, TOP))
        compare(image, ("remove", FIRST))
        related = root / "图表部件.pptx"
        complex_deck = root / "组合图形.pptx"
        call(author, "add-part", deck, FIRST, "--type", "chart", "--output", related)
        drawing_fixture(related, complex_deck)
        for selector in ("group", "connector", "chart", "connector[1]", "group > connector",
                         "slide > connector", "group > shape", "shape"):
            nodes = [call(reader, "query", complex_deck, selector)["results"] for reader in binaries]
            check(nodes[0], nodes[1])
        for kind in ("chart", "connector", "group"):
            target = FIRST + f"/{kind}[1]"
            nodes = [call(reader, "get", complex_deck, target)["node"] for reader in binaries]
            check(nodes[0], nodes[1])
            compare(complex_deck, ("swap", target, TOP))
            compare(complex_deck, ("move", target, "--before", TOP))
            compare(complex_deck, ("copy", target), True)

        # Slide numbers are sparse after deletion. The remaining slide and
        # its relationships must survive even when the replacement is blank.
        survivors = root / "保留.pptx"
        call(author, "set", deck, PEER, "--url", "https://example.org/keep", "--output", survivors)
        original = read(survivors)
        for i, writer in enumerate(binaries):
            sparse = root / f"补页 {i}.pptx"
            call(writer, "remove", survivors, FIRST, "--output", sparse)
            call(writer, "add", sparse, "/", "--type", "slide")
            after = read(sparse)
            for key in ("ppt/slides/slide2.xml", "ppt/slides/_rels/slide2.xml.rels"):
                check(after[key], original[key])
            pages = order(after)
            check(len(pages), 2)
            check(pages[0][1], "ppt/slides/slide2.xml")
            check(pages[1][2], [])
            for reader in binaries:
                check(call(reader, "validate", sparse)["valid"], True)
                link = call(reader, "get", sparse, TOP + "/hyperlink")
                check(link["node"]["format"]["target"], "https://example.org/keep")
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
