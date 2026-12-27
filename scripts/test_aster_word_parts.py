"""Check Word part allocation and rejection against both native CLI programs."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET
from zipfile import ZipFile

from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file

DOC = "word/document.xml"
RELS = "word/_rels/document.xml.rels"
TYPES = "[Content_Types].xml"
R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
W = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"


def entries(path):
    with ZipFile(path) as archive:
        if archive.testzip() or len(set(archive.namelist())) != len(archive.namelist()):
            raise ValueError("Invalid archive")
        return {key: archive.read(key) for key in archive.namelist()}


def write(path, parts):
    with ZipFile(path, "w") as archive:
        for key, data in parts.items():
            if data is not None:
                archive.writestr(key, data)


def seed(author, file):
    invoke(author, "create", file)
    ids = []
    for kind in ("header", "footer", "header"):
        part = invoke(author, "add-part", file, "/", "--type", kind)["createdPart"]
        ids.append(part["relationshipId"])
    parts = entries(file)
    # The order of sections, IDs and numeric filenames intentionally differ.
    parts[DOC] = f"""<d:document xmlns:d="{W}" xmlns:rel="{R}"><d:body>
      <d:p><d:pPr><d:sectPr><d:headerReference d:type="first" rel:id="{ids[2]}"/>
      <d:titlePg/></d:sectPr></d:pPr><d:r><d:t>甲</d:t></d:r></d:p>
      <d:p><d:r><d:t>乙</d:t></d:r></d:p>
      <d:sectPr><d:headerReference d:type="default" rel:id="{ids[0]}"/>
      <d:footerReference d:type="even" rel:id="{ids[1]}"/></d:sectPr>
    </d:body></d:document>""".encode()
    parts["word/header8.xml"] = parts.pop("word/header1.xml")
    for key in RELS, TYPES:
        parts[key] = parts[key].replace(b"header1.xml", b"header8.xml")
    for key, label in (("word/header8.xml", "默认"), ("word/header2.xml", "首页"), ("word/footer1.xml", "偶数页")):
        parts[key] = parts[key].replace(b"<w:p/>", f"<w:p><w:r><w:t>{label}</w:t></w:r></w:p>".encode())
    parts["word/_rels/header2.xml.rels"] = (
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        f'<Relationship Id="ref" Type="{R}/hyperlink" TargetMode="External" '
        'Target="https://example.invalid/"/></Relationships>').encode()
    return parts, ids


def exercise(cli, reference):
    programs = (reference.resolve(strict=True), cli.resolve(strict=True))
    hashes = [sha256_file(binary) for binary in programs]
    if hashes[0] == hashes[1]:
        raise ValueError("Use independent native binaries")
    count = Counter()
    with TemporaryDirectory(prefix="Word 多节 ") as tmp:
        folder = Path(tmp).resolve()
        file = folder / "原件.docx"
        base, ids = seed(programs[0], file)
        write(file, base)
        original = file.read_bytes()
        for fmt in ("header", "footer"):
            receipts = []
            reads = []
            for n, exe in enumerate(programs):
                out = folder / f"{fmt} 副本 {n}.docx"
                p = subprocess.run([exe, "add-part", file.name, "/", "--type", fmt.upper(), "--output", out.name,
                                    "--json"], cwd=folder, capture_output=True, timeout=15)
                if p.returncode:
                    raise AssertionError(p.stdout or p.stderr)
                receipt = json.loads(p.stdout)["data"]
                part = receipt["createdPart"]
                if receipt["outputPath"] != str(out) or receipt["inPlace"] or original != file.read_bytes():
                    raise AssertionError("Wrong output location or modified original")
                if receipt["revision"] != {"archiveBytes": out.stat().st_size, "sha256": sha256_file(out)}:
                    raise AssertionError("Invalid revision")
                receipts.append(part)
                after = entries(out)
                key = part["part"][1:]
                expected = ("/header[3]", "word/header1.xml") if fmt == "header" else ("/footer[2]", "word/footer2.xml")
                if (part["path"], key) != expected:
                    raise AssertionError(("Incorrect relationship ordinal or filename", part))
                if after.keys() - base.keys() != {key} or any(after[k] != v for k, v in base.items() if k not in (TYPES, RELS)):
                    raise AssertionError("Existing sections, stories or unrelated dependencies were modified")
                for manifest in (RELS, TYPES):
                    old = [(e.tag, e.attrib) for e in ET.fromstring(base[manifest])]
                    new = [(e.tag, e.attrib) for e in ET.fromstring(after[manifest])]
                    if len(new) != len(old) + 1 or new[:-1] != old:
                        raise AssertionError(("Existing OPC entries changed", manifest))
                rel, = [e for e in ET.fromstring(after[RELS]) if e.get("Id") == part["relationshipId"]]
                override, = [e for e in ET.fromstring(after[TYPES]) if e.get("PartName") == part["part"]]
                if rel.get("Type") != f"{R}/{fmt}" or "word/" + rel.get("Target") != key:
                    raise AssertionError("Unexpected relationship")
                if override.get("ContentType") != f"application/vnd.openxmlformats-officedocument.wordprocessingml.{fmt}+xml":
                    raise AssertionError("Unexpected part type")
                reads.append([invoke(exe, "get", out, path, "--depth", "2")
                              for path in ("/header[1]", "/header[2]", "/footer[1]", part["path"])])
                reads[-1].append(invoke(exe, "query", out, "header, footer"))
                count["writes"] += 1
            if receipts[0] != receipts[1] or reads[0] != reads[1]:
                raise AssertionError((fmt, receipts, str(reads)[:650]))
            count["paired_reads"] += len(reads[0])

        def reject(code, patches=None, parent="/", name="失败.docx", output=None):
            path = folder / name
            write(path, {**base, **(patches or {})})
            unchanged = path.read_bytes()
            extra = []
            if output is not None:
                output.write_bytes(b"keep")
                extra = ["--output", output]
            for exe in programs:
                result = invoke(exe, "add-part", path, parent, "--type", "header", *extra, reject=True)
                if result != "use.office." + code:
                    raise AssertionError((exe, result, code))
                if path.read_bytes() != unchanged or (output and output.read_bytes() != b"keep"):
                    raise AssertionError("Rejected command wrote an artifact")
            count["paired_rejections"] += 1

        reject("part_parent_unsupported", parent="/body/sectPr[1]")
        reject("package_kind_mismatch", name="输入.xlsx")
        reject("package_kind_mismatch", output=folder / "已有.xlsx")
        reject("package_part_missing", {TYPES: None})
        reject("xml_namespace_invalid", {DOC: base[DOC].replace(b"xmlns:rel=", b"xmlns:other=")})
        reject("relationship_id_duplicate", {RELS: base[RELS].replace(ids[1].encode(), ids[0].encode())})
        reject("xml_attribute_missing", {RELS: base[RELS].replace(b'Id="', b'Missing="', 1)})
        reject("relationship_target_missing", {RELS: base[RELS].replace(b"header8.xml", b"header1.xml")})
        reject("relationship_target_escape", {RELS: base[RELS].replace(b"header8.xml", b"../../header8.xml")})
        reject("relationships_invalid", {RELS: base[RELS].replace(b"package/2006/relationships", b"other")})
        reject("content_types_invalid", {TYPES: base[TYPES].replace(b"package/2006/content-types", b"other")})
        reject("content_types_duplicate", {TYPES: base[TYPES].replace(
            b"</Types>", b'<Override PartName="/word/header2.xml" ContentType="application/xml"/></Types>')})
        reject("content_type_part_missing", {TYPES: base[TYPES].replace(
            b"</Types>", b'<Override PartName="/word/header1.xml" ContentType="application/xml"/></Types>')})
        reject("relationship_source_missing", {"word/_rels/header42.xml.rels": base["word/_rels/header2.xml.rels"]})
    return dict(hashes=hashes, **count)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
