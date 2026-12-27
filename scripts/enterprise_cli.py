"""Run selected CLI journeys on private fixtures. No GA evidence is issued."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import subprocess
import tempfile
from xml.etree import ElementTree as ET
from zipfile import ZipFile, ZipInfo

import gate_ga as ga


# These observations cover specific inputs only. Keep each case partial until
# the remaining parameters, errors and format matrix are independently covered.
GAPS = {
    "cli.create": "非 JSON 输出、路径别名及并发创建",
    "cli.validate": "Markdown、PDF、OOXML 部件与关系损坏",
    "cli.add": "非段落类型、样式、表格、图片、超链接和批注",
    "cli.get": "多层深度、嵌套对象、非文字类型",
    "cli.query": "表格、演示、跨部件选择器和结果上限",
    "cli.find": "跨 run、空匹配、复杂正则和非文字类型",
    "cli.set": "正则替换、样式、数字、布尔、公式和复杂对象",
    "cli.merge": "复杂版式、跨部件占位符和输出路径别名",
    "cli.batch": "全部指令组合、超限、跨工作表和演示对象",
}
DOC = "条款 模板.docx"
PART = "word/document.xml"
LINES = ["草稿 {{party}}", "草稿 第二段"]
KINDS = {"docx": ("word", PART, "document"), "xlsx": ("spreadsheet", "xl/workbook.xml", "workbook"),
         "pptx": ("presentation", "ppt/presentation.xml", "presentation")}
WORD = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
REL = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument"


def make_contract(path):
    # No product writer or read-back API is involved in generating the input.
    body = "".join(f"<w:p><w:r><w:t>{text}</w:t></w:r></w:p>" for text in LINES)
    with ZipFile(path, "w") as package:
        package.writestr(ZipInfo(PART), f'<w:document xmlns:w="{WORD}"><w:body>{body}<w:sectPr/></w:body></w:document>')
        package.writestr(ZipInfo("_rels/.rels"),
                         '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
                         f'<Relationship Id="r1" Type="{REL}" Target="{PART}"/></Relationships>')
        package.writestr(ZipInfo("[Content_Types].xml"),
                         '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
                         '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
                         '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-'
                         'officedocument.wordprocessingml.document.main+xml"/></Types>')


def read_package(path, main):
    with ZipFile(path) as archive:
        names = archive.namelist()
        ga.require(len(set(names)) == len(names) and archive.testzip() is None, "bad ZIP members")
        types = ET.fromstring(archive.read("[Content_Types].xml"))
        links = ET.fromstring(archive.read("_rels/.rels"))
        ga.require(any(t.get("PartName") == "/" + main for t in types), "missing main content type")
        ga.require(any(r.get("Type") == REL and r.get("Target", "").lstrip("/") == main for r in links),
                   "missing main relationship")
        return ET.fromstring(archive.read(main)), len(names)


def paragraphs(path):
    doc, _ = read_package(path, PART)
    return ["".join(t.text or "" for t in p.iter(f"{{{WORD}}}t"))
            for p in doc.findall(f"{{{WORD}}}body/{{{WORD}}}p")]


def snapshot(root):
    files = {}
    for path in root.rglob("*"):
        ga.require(not path.is_symlink(), f"unexpected link in CLI output: {path.name}")
        files[path.relative_to(root).as_posix()] = ga.hash_file(path) if path.is_file() else "directory"
    return files


class Probe:
    def __init__(self, cli, root):
        self.cli = cli
        self.root = root
        self.steps = Counter()
        self.checks = Counter()
        self.differences = []
        self.env = {k: v for k, v in os.environ.items() if k.upper() in ("PATH", "SYSTEMROOT", "WINDIR")}
        self.env.update(HOME=str(root), USERPROFILE=str(root), TMPDIR=str(root), TMP=str(root), TEMP=str(root))

    def compare(self, label, observed, expected):
        self.checks[label] += 1
        if ga.canonical(observed) != ga.canonical(expected):
            self.differences.append(dict(case=label, expected=expected, observed=observed))

    def call(self, command, *args, dest=None, reject=False):
        self.steps["cli." + command] += 1
        before = snapshot(self.root)
        proc = subprocess.run([self.cli, command, *args, "--json"], cwd=self.root, env=self.env,
                              timeout=30, stdin=subprocess.DEVNULL, capture_output=True)
        data = ga.parse(proc.stdout)
        ga.require(proc.returncode in (0, 1) and data["ok"] is (proc.returncode == 0)
                   and data["schemaVersion"] == 1, f"inconsistent response from {command}")
        after = snapshot(self.root)
        changed = sorted(k for k in before.keys() | after.keys() if before.get(k) != after.get(k))
        self.compare(command + ".writes", changed, [dest] if dest is not None else [])
        if reject:
            error = data.get("error", {}).get("code")
            self.compare(command + ".rejected", (not data["ok"] and bool(error)), True)
            if isinstance(reject, str):
                self.compare(command + ".error", error, reject)
            return
        ga.require(data["ok"], f"unexpected {command} failure: {data.get('error')}")
        row = data["data"]
        if dest is not None:
            self.compare(command + ".output", row["outputPath"], dest)
            if command != "create":
                self.compare(command + ".receipt", row["revision"],
                             dict(sha256=after[dest], archiveBytes=(self.root / dest).stat().st_size))
        return row

    def create(self):
        for ext, (kind, main, tag) in KINDS.items():
            path = "空白." + ext
            row = self.call("create", path, dest=path)
            saved = self.root / path
            revision = dict(archiveBytes=saved.stat().st_size, sha256=ga.hash_file(saved))
            self.compare("create." + ext, row, dict(operation="create", created=True, kind=kind,
                                                    outputPath=path, revision=revision))
            root, count = read_package(self.root / path, main)
            self.compare("create." + ext + ".root", root.tag.split("}")[-1], tag)
            actual = self.call("validate", path)
            self.compare("validate." + ext, actual, dict(valid=True, kind=kind, path=path, parts=count,
                                                        contentSha256=ga.hash_file(self.root / path)))
        self.call("create", "unknown.invalid", reject=True)
        (self.root / "broken.docx").write_bytes(b"corrupt")
        self.call("validate", "broken.docx", reject=True)
        self.call("add", "空白.docx", "/body", "--type", "paragraph", "--text", "保留原文", dest="空白.docx")
        self.compare("add.reopen", paragraphs(self.root / "空白.docx"), ["保留原文"])
        self.call("create", "空白.docx", reject="use.office.package_exists")

    def read(self):
        nodes = [dict(path=f"/body/p[{i}]", tag="p", type="paragraph", text=text, childCount=1)
                 for i, text in enumerate(LINES, 1)]
        self.compare("query.paragraphs", self.call("query", DOC, "paragraph"), dict(matches=2, results=nodes))
        self.compare("query.empty", self.call("query", DOC, "table"), dict(matches=0, results=[]))
        self.compare("get.depth-zero", self.call("get", DOC, nodes[0]["path"], "--depth", "0"), dict(node=nodes[0]))
        self.call("get", DOC, "/body/p[99]", reject=True)
        self.call("get", DOC, "/body", "--depth", "65", reject=True)
        for name, argv, count, truncated, mode in (
                ("literal", ["/body", "--find", "草稿"], 2, False, "literal"),
                ("limited", ["/body", "--find", "草稿", "--limit", "1"], 2, True, "literal"),
                ("scoped", ["/body/p[1]", "--find", "草稿"], 1, False, "literal"),
                ("regex", ["--regex", "--find", "草."], 2, False, "regex"),
                ("absent", ["--find", "无此内容"], 0, False, "literal")):
            row = self.call("find", DOC, *argv)
            matches = [dict(occurrence=i+1, text="草稿", part="/" + PART) for i in range(1 if truncated else count)]
            result = row["result"]
            self.compare("find." + name, [row["matches"], row["truncated"], result["mode"],
                                         result["matchCount"], result["matches"]],
                         [count, truncated, mode, count, matches])
        self.call("find", DOC, "--find", "草稿", "--limit", "0", reject=True)
        self.call("find", DOC, "--find", "草稿", "--limit", "201", reject=True)

    def edit(self):
        args = (DOC, "/body", "--find", "草稿", "--replace", "已审")
        self.call("set", *args, "--occurrence", "2", "--output", "one.docx", dest="one.docx")
        self.compare("set.occurrence", paragraphs(self.root / "one.docx"), [LINES[0], "已审 第二段"])
        self.call("set", *args, "--occurrence", "0", reject=True)
        self.call("set", "one.docx", "/body", "--find", "已审", "--replace", "通过", dest="one.docx")
        self.compare("set.in-place", paragraphs(self.root / "one.docx"), [LINES[0], "通过 第二段"])
        self.call("set", *args, "--output", "all.docx", dest="all.docx")
        self.compare("set.all", paragraphs(self.root / "all.docx"), [s.replace("草稿", "已审") for s in LINES])
        template = (DOC, "merged.docx", "--data")
        row = self.call("merge", *template, '{"party":"甲 & <乙>"}', dest="merged.docx")
        self.compare("merge.inline", [row["result"]["replacements"], paragraphs(self.root / "merged.docx")],
                     [1, ["草稿 甲 & <乙>", LINES[1]]])
        self.call("merge", *template, "{}", reject=True)
        self.call("merge", DOC, DOC, "--data", "{}", "--force", reject=True)
        (self.root / "data.json").write_text('{"party":"客户"}', encoding="utf-8")
        self.call("merge", *template, "@data.json", "--force", dest="merged.docx")
        self.compare("merge.file", paragraphs(self.root / "merged.docx"), ["草稿 客户", LINES[1]])
        self.call("merge", DOC, "other.docx", "--data", "@missing.json", reject=True)

    def batch(self):
        ops = [dict(operation="set-text", path="/body/p[1]", text="更新"),
               dict(operation="add-paragraph", text="附加")]
        source = self.root / "batch.json"
        args = ("batch", DOC, "--input", source.name)
        source.write_text(json.dumps(dict(mutations=ops), ensure_ascii=False), encoding="utf-8")
        row = self.call(*args, "--output", "batch.docx", dest="batch.docx")
        self.compare("batch.reopen", [row["atomic"], row["applied"], paragraphs(self.root / "batch.docx")],
                     [True, len(ops), ["更新", LINES[1], "附加"]])
        source.write_text(json.dumps([ops[0], dict(operation="remove", path="/body/p[99]")]), encoding="utf-8")
        self.call(*args, reject="use.office.batch_failed")
        self.call(*args, "--output", "batch.docx", reject="use.office.batch_failed")
        source.write_bytes(b"[")
        self.call(*args, reject=True)
        self.call("batch", DOC, "--input", "missing.json", reject=True)
        self.compare("batch.original-reopen", paragraphs(self.root / DOC), LINES)


def observe(cli):
    cli = cli.resolve(strict=True)
    before = ga.hash_file(cli)
    with tempfile.TemporaryDirectory(prefix="koffice CLI ") as tmp:
        root = Path(tmp)
        make_contract(root / DOC)
        probe = Probe(cli, root)
        probe.create()
        probe.read()
        probe.edit()
        probe.batch()
    ga.require(before == ga.hash_file(cli), "CLI changed during observations")
    ga.require(set(probe.steps) == set(GAPS), "partial test catalog and observations differ")
    return dict(diagnostic_only=True, artifact=before, invocations=probe.steps, assertions=probe.checks,
                differences=probe.differences, uncovered=GAPS)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    binary = "koffice-cli.exe" if os.name == "nt" else "koffice-cli"
    parser.add_argument("--cli", type=Path, default=ga.ROOT / "target/bin" / binary)
    parser.add_argument("--diagnostic", action="store_true", help="Report differences without failing on them")
    args = parser.parse_args()
    report = observe(args.cli)
    print(json.dumps(report, ensure_ascii=False, indent=2))
    if report["differences"] and not args.diagnostic:
        raise SystemExit(1)
