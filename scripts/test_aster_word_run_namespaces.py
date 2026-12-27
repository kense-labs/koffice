"""Compare run formatting in DOCX files with different XML namespace bindings."""
import argparse
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from aster_mcp import server
from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file

WORD = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
STRICT = "http://purl.oclc.org/ooxml/wordprocessingml/main"
PARAGRAPH = "/body/p[1]"


def document(seed, path, prefix, uri, custom=None):
    name = prefix.removesuffix(":")
    binding = "xmlns:" + name if name else "xmlns"
    payload = (f'<{prefix}b/><{prefix}lang d:val="pt-BR" d:eastAsia="zh-CN" d:bidi="ar-SA"/>'
               f'<{prefix}rFonts d:ascii="A&amp;B" d:eastAsia="黑体" d:cs="Complex"/>'
               f'<{prefix}sz d:val="23"/><{prefix}u d:val="double"/><{prefix}smallCaps/>')
    if custom is not None:
        payload = custom
    xml = f"""<{prefix}document {binding}="{uri}" xmlns:d="{uri}" xmlns:w="urn:vendor">
      <{prefix}body><{prefix}p>
        <{prefix}r><{prefix}rPr>{payload}</{prefix}rPr><{prefix}t>DEF</{prefix}t></{prefix}r>
        <{prefix}r><{prefix}rPr><w:lang xmlns:w="{uri}" w:val="fr-CA"/></{prefix}rPr><{prefix}t>GH</{prefix}t></{prefix}r>
      </{prefix}p></{prefix}body></{prefix}document>"""
    with ZipFile(seed) as source, ZipFile(path, "w") as output:
        for file in source.namelist():
            output.writestr(file, xml.encode() if file == "word/document.xml" else source.read(file))


def check(label, actual, expected):
    if actual != expected:
        raise AssertionError((label, actual, expected))


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    expected = {"bold": "true", "language": "pt-BR", "language.eastAsia": "zh-CN", "language.complexScript": "ar-SA",
                "font": "A&B", "font.eastAsia": "黑体", "font.complexScript": "Complex", "size": "11.5pt",
                "underline": "double", "textCase": "small-caps"}
    with TemporaryDirectory(prefix="Word 运行 ") as tmp:
        root = Path(tmp)
        seed = root / "seed.docx"
        invoke(aster, "create", seed)
        for key, prefix, uri in (("alias", "a:", WORD), ("default", "", WORD), ("strict", "s:", STRICT)):
            path = root / f"{key} 合同.docx"
            document(seed, path, prefix, uri)
            digest = sha256_file(path)
            nodes = []
            for binary in (aster, k):
                node = invoke(binary, "get", path, PARAGRAPH, "--depth", "2")["node"]
                nodes.append(node)
                formats = [child["format"] for child in node["children"]]
                check(key, formats, [expected, {"language": "fr-CA"}])
                check("query", invoke(binary, "query", path, "run")["results"], node["children"])
                entries = invoke(binary, "view", path, "annotated")["result"]["entries"]
                check("annotated", [e["format"] for e in entries if e["type"] == "run"], formats)
                with server(binary, root) as tool:
                    tool("open", session="s", file=path.name)
                    run = tool("get", session="s", path=PARAGRAPH + "/r[1]", depth=0)["node"]
                    check("MCP", run, node["children"][0])
            check("paragraph", nodes[0], nodes[1])
            check("source", sha256_file(path), digest)
        # Default namespaces apply only to elements. Aster also accepts unqualified values.
        path = root / "foreign.docx"
        document(seed, path, "", WORD,
                 '<w:b/><w:lang d:val="vendor"/><lang val="plain" w:bidi="vendor"/><i d:val="0"/>')
        run = invoke(k, "get", path, PARAGRAPH + "/r[1]", "--depth", "0")["node"]
        check("ignore extensions", run["format"], {"italic": "false"})
        document(seed, path, "", WORD, '<missing:lang d:val="de"/>')
        digest = sha256_file(path)
        for binary in (aster, k):
            check("unbound prefix", invoke(binary, "get", path, PARAGRAPH, "--depth", "2", reject=True),
                  "use.office.xml_namespace_invalid")
        check("invalid source", sha256_file(path), digest)
    return dict(hashes=hashes, documents=3, mcpReads=6, foreignAttributes=1, rejected=2)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
