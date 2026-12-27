"""Run the same independently checked CLI cases in two disposable workspaces.

The assertions cover specific effects on real packages and Yjs wire bytes.
They do not establish equality of complete CLI response schemas or defaults.
No compatibility installer is called. Only test-generated data is used.
"""
import argparse
from collections import Counter, defaultdict
from hashlib import sha256
import json
import os
from pathlib import Path
import posixpath
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from enterprise_cli import LINES, PART, WORD, make_contract, paragraphs
from gate_ga import canonical, parse, require
from toolchain import ROOT, aster_office_baseline, sha256_file

# Read as a literal by the source-only contract inventory. The executable check
# below verifies that each listed flag was actually exercised on both arms.
SAMPLE_OPTIONS = {
    "add-part": ["--type", "--output"], "dump": ["--output"], "batch": ["--input", "--output"],
    "view": ["--output", "--limit", "--type"], "raw": ["--output"], "raw-set": ["--input", "--output"],
    "move": ["--index", "--to", "--before", "--after", "--output"],
    "copy": ["--name", "--index", "--to", "--before", "--after", "--output"],
    "swap": ["--output"], "remove": ["--output"],
    "insert-columns": ["--count", "--output"], "insert-rows": ["--count", "--output"],
    "delete-columns": ["--count", "--output"], "delete-rows": ["--count", "--output"],
    "rename-sheet": ["--output"], "copy-sheet": ["--output"], "move-sheet": ["--output"],
    "add": ["--author", "--initials", "--x-emu", "--y-emu", "--input", "--alt", "--width", "--height",
            "--index", "--rows", "--columns", "--cols", "--formula", "--fill", "--fill-color", "--text-color", "--bold", "--text",
            "--type", "--name", "--ref", "--range", "--output",
            "--comment", "--volatile", "--refers-to", "--scope",
            "--sqref", "--validation-type", "--operator", "--formula1", "--formula2",
            "--allow-blank", "--show-input", "--show-error", "--in-cell-dropdown",
            "--prompt-title", "--prompt", "--error-title", "--error-message", "--error-style",
            "--url", "--link", "--href", "--display", "--tooltip", "--location",
            "--display-name", "--table-column", "--style", "--table-style", "--header-row", "--totals-row",
            "--show-first-column", "--show-last-column", "--show-column-stripes", "--show-row-stripes", "--filter",
            "--rule-type", "--cf-type", "--stop-if-true", "--rank", "--percent", "--bottom",
            "--above", "--above-average", "--std-dev", "--standard-deviations", "--equal-average",
            "--period", "--color", "--bar-color", "--min", "--max", "--min-length", "--max-length",
            "--midpoint", "--mid-point", "--min-color", "--mid-color", "--max-color", "--show-value",
            "--icon-set", "--icons", "--reverse", "--threshold"],
    "set": ["--regex", "--author", "--initials", "--x-emu", "--y-emu",
            "--width-emu", "--text", "--number", "--formula", "--bold", "--italic", "--underline",
            "--strikethrough", "--double-strikethrough", "--font-family", "--font-size", "--text-color",
            "--highlight", "--language", "--script", "--text-case", "--align", "--vertical-align",
            "--wrap-text", "--indent", "--text-rotation", "--shrink-to-fit", "--reading-order",
            "--number-format", "--fill", "--output",
            "--name", "--ref", "--comment", "--volatile", "--refers-to", "--scope", "--clear-filters",
            "--border", "--border-all", "--border-color", "--border-left",
            "--border-right", "--border-top", "--border-bottom", "--border-diagonal",
            "--border-left-color", "--border-right-color", "--border-top-color", "--border-bottom-color",
            "--border-diagonal-color", "--border-diagonal-up", "--border-diagonal-down", "--merge-cells",
            "--alignment", "--lang", "--fill-color", "--numfmt",
            "--rotation", "--wrap", "--valign", "--cell-direction", "--range",
            "--sqref", "--validation-type", "--operator", "--formula1", "--formula2",
            "--allow-blank", "--show-input", "--show-error", "--in-cell-dropdown",
            "--prompt-title", "--prompt", "--error-title", "--error-message", "--error-style",
            "--url", "--link", "--href", "--display", "--tooltip", "--location",
            "--display-name", "--table-column", "--style", "--table-style", "--header-row", "--totals-row",
            "--show-first-column", "--show-last-column", "--show-column-stripes", "--show-row-stripes", "--filter",
            "--rule-type", "--cf-type", "--stop-if-true", "--rank", "--percent", "--bottom",
            "--above", "--above-average", "--std-dev", "--standard-deviations", "--equal-average",
            "--period", "--color", "--bar-color", "--min", "--max", "--min-length", "--max-length",
            "--midpoint", "--mid-point", "--min-color", "--mid-color", "--max-color", "--show-value",
            "--icon-set", "--icons", "--reverse", "--threshold"], "recalculate": ["--output"],
    "collab create": ["--operation-id", "--artifact-id", "--kind", "--client-id", "--actor-id", "--actor-kind", "--mode", "--namespace"],
    "collab join": ["--operation-id", "--input", "--artifact-id", "--kind", "--client-id", "--actor-id", "--actor-kind", "--mode", "--namespace"],
    "collab inspect": [], "collab diff": ["--output", "--state-vector", "--state-vector-input"], "collab sync-step1": ["--output"],
    "collab encode-update": ["--input", "--output"], "collab handle-message": ["--input", "--output"],
}
BASE = {"A1": "9", "B1": "99", "A2": "2", "B2": "22", "A3": "1", "B3": "11"}
REL = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
DOC = "contract.docx"
BOOK = "report.xlsx"


def same(actual, expected, label):
    require(canonical(actual) == canonical(expected), f"{label}: {actual!r} differs from {expected!r}")


def snapshot(root):
    result = {}
    for path in root.rglob("*"):
        require(not path.is_symlink(), f"unexpected symlink {path.name}")
        key = path.relative_to(root).as_posix()
        if path.is_dir():
            result[key] = "directory"
        else:
            require(path.is_file(), f"unexpected special file {path.name}")
            meta = path.stat()
            result[key] = (sha256_file(path), meta.st_mtime_ns, meta.st_ino)
    return result


def sheets(path):
    """Resolve sheet parts via relationships and read the persisted cell contents."""
    with ZipFile(path) as book:
        require(book.testzip() is None and len(set(book.namelist())) == len(book.namelist()), "bad XLSX ZIP")
        links = ET.fromstring(book.read("xl/_rels/workbook.xml.rels"))
        targets = {r.attrib["Id"]: posixpath.normpath(posixpath.join("xl", r.attrib["Target"])).lstrip("/")
                   for r in links if r.attrib["Type"].endswith("/worksheet")}
        data = []
        parts = set()
        for node in ET.fromstring(book.read("xl/workbook.xml")).findall(".//{*}sheet"):
            part = targets[node.attrib[f"{{{REL}}}id"]]
            require(part not in parts, "sheets share one worksheet part")
            parts.add(part)
            sheet = ET.fromstring(book.read(part))
            values, formulas = {}, {}
            for cell in sheet.findall(".//{*}sheetData/{*}row/{*}c"):
                ref = cell.attrib["r"]
                require(ref not in values, f"duplicate cell {ref}")
                values[ref] = cell.findtext("{*}v", cell.findtext("{*}is/{*}t"))
                formula = cell.findtext("{*}f")
                if formula is not None:
                    formulas[ref] = formula
            data.append([node.attrib["name"], values, formulas])
        return data


class Probe:
    def __init__(self, binary, root):
        self.binary, self.root = binary, root
        self.calls = Counter()
        self.flags = defaultdict(set)
        self.checks = {}
        env = {k: v for k, v in os.environ.items() if k.upper() in {"PATH", "SYSTEMROOT", "WINDIR"}}
        self.env = dict(env, HOME=str(root), USERPROFILE=str(root), TMPDIR=str(root), TEMP=str(root), TMP=str(root),
                        ASTER_OFFLINE="1", ASTER_NO_AUTO_INSTALL="1", KOFFICE_NO_AUTO_INSTALL="1",
                        ASTER_OFFICECLI_EXECUTABLE=str(root / "disabled"))

    def check(self, label, actual, expected):
        require(label not in self.checks, f"duplicate assertion {label}")
        same(actual, expected, label)
        self.checks[label] = actual

    def run(self, command, *args, dest=None, store=None, reject=False):
        before = snapshot(self.root)
        argv = [*command.split(), *args, "--json"]
        process = subprocess.run([self.binary, *argv], cwd=self.root, env=self.env, timeout=30,
                                 stdin=subprocess.DEVNULL, capture_output=True)
        after = snapshot(self.root)
        changed = sorted(key for key in before.keys() | after.keys() if before.get(key) != after.get(key))
        payload = parse(process.stdout)
        require(process.returncode == int(reject) and payload["schemaVersion"] == 1 and payload["ok"] is not reject,
                f"{self.binary.name} {command} unexpected response {process.stdout[:400]!r}")
        self.calls[command] += 1
        label = f"{command}.{self.calls[command]}"
        if store is None:
            self.check(label + ".writes", changed, [] if dest is None else [dest])
        else:
            # The two implementations use different replica storage layouts.
            require(store in changed and all(k == store or k.startswith(store + "/") for k in changed),
                    f"{command} modified unrelated paths {changed}")
            self.check(label + ".writes", sorted({k.split("/")[0] for k in changed}), [store])
        if reject:
            require(bool(payload["error"]["code"]), f"missing {command} error")
            return payload["error"]
        self.flags[command].update(v for v in argv if v.startswith("--"))
        row = payload["data"]
        if dest and dest.endswith((".docx", ".xlsx")):
            path = Path(row["outputPath"])
            self.check(label + ".path", (self.root / path).resolve() == self.root / dest, True)
        return row

    def document(self):
        make_contract(self.root / DOC)
        blocks = [dict(path=f"/body/p[{i}]", text=t) for i, t in enumerate(LINES, 1)]
        text = "\n".join(LINES)
        self.check("view.text", self.run("view", DOC, "text")["result"], dict(kind="word", text=text, blocks=blocks))
        outline = [dict(path="/body", level=0, type="body", text=text)]
        self.check("view.outline", self.run("view", DOC, "outline")["result"],
                   outline + [dict(b, level=1, type="paragraph") for b in blocks])
        self.check("view.issues", self.run("view", DOC, "issues")["result"],
                   dict(kind="word", count=0, returned=0, truncated=False, issues=[]))
        stats = self.run("view", DOC, "stats")["result"]
        self.check("view.stats", [stats["paragraphCount"], stats["characterCount"], stats["wordCount"]],
                   [len(LINES), len(text), len(text.split())])
        with ZipFile(self.root / DOC) as archive:
            original = {p: archive.read(p) for p in archive.namelist()}
        xml = original[PART]
        part = dict(name="/" + PART, byteLength=len(xml), encoding="utf8", sha256=sha256(xml).hexdigest(),
                    root=dict(namespace=WORD, localName="document"))
        revision = dict(archiveBytes=(self.root / DOC).stat().st_size, sha256=sha256_file(self.root / DOC))
        raw = self.run("raw", DOC, PART)
        self.check("raw.xml", raw["xml"], xml.decode())
        self.check("raw.part", raw["part"], part)
        self.check("raw.inline", [raw["operation"], raw["exported"], raw["revision"]], ["raw", False, revision])
        output = "原始 部件.xml"
        exported = self.run("raw", DOC, PART, "--output", output, dest=output)
        self.check("raw.export", exported, dict(operation="raw", exported=True, part=part, outputPath=output,
                                               revision=revision))
        self.check("raw.export.bytes", (self.root / output).read_bytes() == xml, True)
        for label, target in (("exists", output), ("source", DOC)):
            error = self.run("raw", DOC, PART, "--output", target, reject=True)
            self.check("raw.export." + label, error["code"], "use.office.raw_output_exists")
        self.run("raw", DOC, "missing.xml", reject=True)
        replacement = xml.replace("草稿".encode(), b"Reviewed")
        (self.root / "new.xml").write_bytes(replacement)
        self.run("raw-set", DOC, PART, "--input", "new.xml", "--output", "raw.docx", dest="raw.docx")
        with ZipFile(self.root / "raw.docx") as archive:
            self.check("raw-set.members", sorted(archive.namelist()), sorted(original))
            self.check("raw-set.bytes", {p: sha256(archive.read(p)).hexdigest() for p in original},
                       {p: sha256(data).hexdigest() for p, data in {**original, PART: replacement}.items()})
        first, second = (b["path"] for b in blocks)
        for cmd, arguments, expected in (
            ("move", [second, "--index", "0"], LINES[::-1]),
            ("copy", [first, "--index", "1"], [LINES[0], *LINES]),
            ("swap", [first, second], LINES[::-1]),
            ("remove", [first], LINES[1:]),
        ):
            destination = cmd + ".docx"
            row = self.run(cmd, DOC, *arguments, "--output", destination, dest=destination)
            self.check(cmd + ".receipt", [row["operation"], row["changed"]], [cmd, True])
            self.check(cmd + ".paragraphs", paragraphs(self.root / destination), expected)
        self.run("remove", DOC, "/body/p[99]", reject=True)

    def previews(self):
        annotated = self.run("view", DOC, "annotated", "--limit", "1")["result"]
        self.check("annotated.window", [annotated[k] for k in ("limit", "total", "returned", "truncated")],
                   [1, 4, 1, True])
        self.check("annotated.node", annotated["entries"],
                   [dict(path="/body/p[1]", type="paragraph", level=0, text=LINES[0], textTruncated=False)])
        self.check("view.filtered", self.run("view", DOC, "issues", "--type", "content", "--limit", "3")["result"],
                   dict(kind="word", filter="content", count=0, returned=0, truncated=False, issues=[]))
        for mode, flag, value, code in (
                ("annotated", "--limit", "1001", "use.office.annotated_limit_invalid"),
                ("issues", "--limit", "0", "use.office.issue_limit_invalid"),
                ("issues", "--type", "unknown", "use.office.issue_filter_invalid"),
                ("annotated", "--output", "denied.txt", "use.cli.invalid_usage"),
                ("svg", "--type", "content", "use.cli.invalid_usage")):
            err = self.run("view", DOC, mode, flag, value, reject=True)
            self.check("view.reject." + mode + flag, err["code"], code)
        self.render_files()

    def render_files(self):
        sheet, deck = "sparse.xlsx", "slides.pptx"
        for name in (sheet, deck):
            self.run("create", name, dest=name)
        self.run("set", sheet, "/Sheet1/XFD1048576", "--text", "折扣 & <script>", dest=sheet)
        self.run("add", deck, "/", "--type", "slide", "--text", "收入 > 预算", dest=deck)
        for name, kind, expected in ((DOC, "word", LINES[0]), (sheet, "spreadsheet", "折扣 &amp; &lt;script&gt;"),
                                     (deck, "presentation", "收入 &gt; 预算")):
            for mode, mime in (("html", "text/html; charset=utf-8"), ("svg", "image/svg+xml")):
                tag = "render." + kind + "." + mode
                result = self.run("view", name, mode)["result"]
                content = result["content"]
                encoded = content.encode()
                self.check(tag + ".metadata", [result[k] for k in ("kind", "format", "mediaType", "unitCount")],
                           [kind, mode, mime, 1])
                self.check(tag + ".content", expected in content and "<script" not in content, True)
                self.check(tag + ".digest", [result["byteLength"] == len(encoded),
                                             result["sha256"] == sha256(encoded).hexdigest()], [True, True])
                if mode == "html":
                    self.check(tag + ".document", content.startswith("<!doctype html>") and
                               "Content-Security-Policy" in content, True)
                else:
                    self.check(tag + ".svg", ET.fromstring(encoded).get("data-document-kind"), kind)
                if name != DOC:
                    continue
                dest = "合同 preview." + mode
                receipt = self.run("view", name, mode, "--output", dest, dest=dest)["result"]
                self.check(tag + ".output", receipt == {k: v for k, v in {**result, "outputPath": dest}.items()
                                                        if k != "content"}, True)
                self.check(tag + ".bytes", (self.root / dest).read_bytes() == encoded, True)
                err = self.run("view", name, mode, "--output", dest, reject=True)
                self.check(tag + ".exists", err["code"], "use.office.render_output_exists")

    def hyperlinks(self):
        doc = "links.docx"
        first = "/body/p[1]"
        target = first + "/hyperlink[1]"
        site = "https://example.com/report?lang=en&v=1"
        added = self.run("add", DOC, first, "--type", "hyperlink", "--url", site, "--display", "Open & Read",
                         "--tooltip", "查看报告", "--output", doc, dest=doc)
        self.check("link.word.add", [added["operation"], added["path"]], ["set-hyperlink", target])
        node = self.run("get", doc, target)["node"]
        self.check("link.word.node", [node["text"], node["format"]["target"], node["format"]["tooltip"]],
                   ["Open & Read", site, "查看报告"])
        with ZipFile(self.root / doc) as z:
            rels = ET.fromstring(z.read("word/_rels/document.xml.rels"))
            rel, = [r for r in rels if r.get("Id") == node["format"]["relationshipId"]]
            self.check("link.word.target", [rel.get("TargetMode"), rel.get("Target")], ["External", site])
        self.run("set", doc, target, "--location", "chapter_one", "--display", "目录", dest=doc)
        clicked = self.run("query", doc, "hyperlink")["results"]
        self.check("link.word.updated", [c["format"] for c in clicked], [dict(target="chapter_one", targetKind="internal")])
        self.check("link.word.text", self.run("get", doc, first)["node"]["text"], LINES[0] + "目录")
        self.run("remove", doc, target, dest=doc)
        self.check("link.word.cleared", self.run("query", doc, "hyperlink")["matches"], 0)
        self.check("link.word.preserved", self.run("get", doc, first)["node"]["text"], LINES[0])
        self.check("link.word.source", self.run("query", DOC, "hyperlink")["matches"], 0)
        self.sheet_links()
        self.slide_links()

    def sheet_links(self):
        sheet, owner = "links.xlsx", "/Sheet1/A1"
        site = "https://example.org/sales"
        self.run("create", sheet, dest=sheet)
        self.run("set", sheet, owner, "--href", site, "--display", "Sales", "--tooltip", "Report", dest=sheet)
        target = owner + "/hyperlink"
        fmt = self.run("get", sheet, target)["node"]["format"]
        self.check("link.sheet.attrs", [fmt["targetKind"], fmt["target"], fmt["ref"]], ["external", site, "A1"])
        self.run("set", sheet, target, "--location", "Sheet1!C2", "--display", "查看", dest=sheet)
        added = self.run("add", sheet, "/Sheet1/B2:C3", "--type", "hyperlink", "--link", site,
                         "--display", "Product", dest=sheet)
        self.check("link.sheet.range", [added["path"], added["node"]["format"]["ref"]],
                   ["/Sheet1/hyperlink[1]", "B2:C3"])
        queried = self.run("query", sheet, "hyperlink")
        self.check("link.sheet.targets", sorted(c["format"]["target"] for c in queried["results"]),
                   ["Sheet1!C2", site])
        for flag, args, code in (("missing", ["--display", "No target"], "use.cli.invalid_usage"),
                                 ("conflict", ["--url", site, "--location", "Sheet1!A1"], "use.cli.invalid_usage"),
                                 ("duplicate", ["--link", site, "--url", site], "use.cli.invalid_usage"),
                                 ("scheme", ["--url", "javascript:void(0)"], "use.office.hyperlink_uri_invalid")):
            err = self.run("set", sheet, owner, *args, reject=True)
            self.check("link.reject." + flag, err["code"], code)
        self.run("remove", sheet, target, dest=sheet)
        self.run("remove", sheet, added["path"], dest=sheet)
        self.check("link.sheet.empty", self.run("query", sheet, "hyperlink")["matches"], 0)

    def slide_links(self):
        doc = "links.pptx"
        path = "/slide[1]/shape[1]"
        click = path + "/hyperlink"
        site = "https://example.org/slides"
        self.run("create", doc, dest=doc)
        for title in ("引言", "明细"):
            self.run("add", doc, "/", "--type", "slide", "--text", title, dest=doc)
        self.run("set", doc, path, "--url", site, "--tooltip", "Docs", dest=doc)
        self.check("link.slide.external", self.run("get", doc, click)["node"]["format"]["target"], site)
        self.run("set", doc, click, "--location", "slide[2]", "--tooltip", "详情", dest=doc)
        fmt = self.run("query", doc, "hyperlink")["results"][0]["format"]
        self.check("link.slide.internal", [fmt["action"], fmt["target"], fmt["tooltip"]],
                   ["ppaction://hlinksldjump", "/slide[2]", "详情"])
        for suffix, options in (("display_unsupported", ["--url", site, "--display", "title"]),
                                ("location_invalid", ["--location", "slide[3]"])):
            err = self.run("set", doc, path, *options, reject=True)
            self.check("link.slide." + suffix, err["code"], "use.office.hyperlink_" + suffix)
        self.run("set", doc, click, "--link", site, dest=doc)
        self.run("remove", doc, click, dest=doc)
        self.check("link.slide.cleared", self.run("query", doc, "hyperlink")["matches"], 0)
        for flag, value in (("--location", "slide[2]"), ("--href", site)):
            self.run("add", doc, path, "--type", "hyperlink", flag, value, "--tooltip", "打开", dest=doc)
            self.check("link.slide.add." + flag, self.run("get", doc, click)["node"]["format"]["target"],
                       site if flag == "--href" else "/slide[2]")
            self.run("remove", doc, click, dest=doc)
        self.check("link.slide.preserved", self.run("get", doc, path)["node"]["text"], "引言")

    def dump_and_replay(self):
        source = "replay.xlsx"
        self.run("create", source, dest=source)
        blank = self.run("dump", source)["artifact"]
        self.check("dump.blank", [blank["base"], blank["mutations"], blank["baseSha256"] == blank["resultSha256"]],
                   ["blank", [], True])
        self.check("dump.scope", self.run("dump", source, "/Sheet1", reject=True)["code"],
                   "use.office.dump_scope_unsupported")
        for case, parent, args, operations in (
                ("named", "/", ["--type", "named-range", "--name", "Revenue", "--ref", "Sheet1!A1:B3"],
                 ["add-named-range"]),
                ("table", "/Sheet1", ["--type", "table", "--name", "Orders", "--range", "A1:B6",
                                      "--table-column", "Name", "--table-column", "Qty", "--style", "medium:5"],
                 ["set-cell-value", "set-cell-value", "add-spreadsheet-table"]),
                ("filter", "/Sheet1", ["--type", "auto-filter", "--range", "A1:B5", "--filter",
                                       '{"column":0,"criteria":{"type":"blanks"}}'], ["add-spreadsheet-auto-filter"]),
                ("validation", "/Sheet1", ["--type", "data-validation", "--range", "C1:C9",
                                           "--validation-type", "list", "--formula1", '"Open,Closed"'],
                 ["add-data-validation"]),
                ("cf", "/Sheet1", ["--type", "conditional-format", "--range", "E1:E7", "--rule-type", "formula",
                                  "--formula", "A1>0", "--fill", "FF0000"], ["add-conditional-format"])):
            model, dest, applied = "source " + case + ".xlsx", case + ".json", "replayed " + case + ".xlsx"
            tag = "dump." + case
            self.run("add", source, parent, *args, "--output", model, dest=model)
            data = self.run("dump", model, "/")["artifact"]
            self.check(tag + ".contract", [data[k] for k in ("format", "schemaVersion", "documentKind", "scope", "base")],
                       ["aster.office.native-replay", 1, "spreadsheet", "/", "blank"])
            self.check(tag + ".ops", [m["operation"] for m in data["mutations"]], operations)
            self.check(tag + ".hash", [data["baseSha256"] == blank["baseSha256"], len(data["resultSha256"]),
                                       data["resultSha256"] != data["baseSha256"]], [True, 64, True])
            receipt = self.run("dump", model, "--output", dest, dest=dest)
            raw = (self.root / dest).read_bytes()
            self.check(tag + ".file", [json.loads(raw) == data, receipt["bytes"] == len(raw), receipt["outputFile"],
                                       receipt["mutations"]], [True, True, dest, len(operations)])
            self.check(tag + ".exists", self.run("dump", model, "--output", dest, reject=True)["code"],
                       "use.office.dump_output_exists")
            replay = self.run("batch", source, "--input", dest, "--output", applied, dest=applied)
            self.check(tag + ".replay", [replay["atomic"], replay["replay"], replay["inputMutations"],
                                         replay["result"]["applied"]], [True, True, len(operations), len(operations)])
            with ZipFile(self.root / model) as orig, ZipFile(self.root / applied) as copy:
                self.check(tag + ".members", sorted(orig.namelist()) == sorted(copy.namelist()), True)
                self.check(tag + ".bytes", all(orig.read(n) == copy.read(n) for n in orig.namelist()), True)
            stripped = dict(data)
            stripped.pop("format")
            (self.root / "stripped.json").write_bytes(json.dumps(stripped).encode())
            missing = self.run("batch", source, "--input", "stripped.json", reject=True)
            self.check(tag + ".missing_format", missing["code"], "use.office.batch_input_invalid")
            broken = dict(data, resultSha256="0"*64)
            (self.root / "broken.json").write_bytes(json.dumps(broken).encode())
            self.run("batch", source, "--input", "broken.json", reject=True)

    def word_tables(self):
        name = "表格.docx"
        self.run("create", name, dest=name)
        for i, options in enumerate(([], ["--rows", "2", "--columns", "3"], ["--rows", "3", "--cols", "2"]), 1):
            row = self.run("add", name, "/body", "--type", "table", *options, dest=name)
            self.check(f"word.table.{i}", [row["operation"], row["path"], row["node"]["childCount"]],
                       ["add-table", f"/body/tbl[{i}]", i])
        with ZipFile(self.root / name) as z:
            root = ET.fromstring(z.read("word/document.xml"))
            tables = root.findall("{*}body/{*}tbl")
            self.check("word.table.xml", [[len(r.findall("{*}tc")) for r in t.findall("{*}tr")] for t in tables],
                       [[1], [3, 3], [2, 2, 2]])
        for flag, n, suffix in (("--columns", "0", "dimensions_invalid"), ("--columns", "64", "limit")):
            err = self.run("add", name, "/body", "--type", "table", flag, n, reject=True)
            self.check("word.table.reject." + suffix, err["code"], "use.office.word_table_" + suffix)

    def slide_review(self):
        from test_aster_annotations import small_png

        deck, asset, copy = "审核.pptx", "示意.png", "签阅.pptx"
        self.run("create", deck, dest=deck)
        slide = self.run("add", deck, "/", "--type", "slide", "--text", "Q1 Q2", dest=deck)["path"]
        for target, extra, code in (
            (slide, [], "use.office.mutation_path_unsupported"),
            (slide, ["--rows", "3"], "use.cli.invalid_usage"),
            ("/", ["--input", "missing.png"], "use.cli.invalid_usage"),
        ):
            err = self.run("add", deck, target, "--type", "slide", *extra, reject=True)
            self.check("review.bad-slide."+str(len(extra))+"."+target, err["code"], code)
        receipt = self.run("set", deck, slide, "--find", "Q([1-3])", "--replace", "第${1}季", "--regex",
                           "--occurrence", "2", dest=deck)
        self.check("review.replaced", receipt["result"],
                   dict(path=slide, mode="regex", matchCount=1, occurrence=2, changed=True,
                        changedParts=["/ppt/slides/slide1.xml"]))
        self.check("review.title", self.run("get", deck, slide+"/shape[1]")["node"]["text"], "Q1 第2季")
        data = self.run("add", deck, slide, "--type", "comment", "--author", "Li", "--initials", "LL",
                        "--text", "核对指标", "--x-emu", "914400", "--y-emu", "457200", dest=deck)
        keys = ("author", "initials", "xEmu", "yEmu")
        self.check("review.position", [data["node"]["format"][k] for k in keys], ["Li", "LL", "914400", "457200"])
        self.run("set", deck, data["path"], "--author", "Bo", "--initials", "BO", "--x-emu", "85000",
                 "--y-emu", "42000", "--text", "已核对", dest=deck)
        fmt = self.run("get", deck, data["path"])["node"]["format"]
        self.check("review.resolved", [fmt[k] for k in keys], ["Bo", "BO", "85000", "42000"])
        png = small_png()
        (self.root / asset).write_bytes(png)
        picture = self.run("add", deck, slide, "--type", "picture", "--input", asset, "--alt", "图 <1>",
                           "--width", "96", "--height", "48", "--output", copy, dest=copy)
        media = picture["createdImage"]
        self.check("review.pixels", [media["widthPx"], media["heightPx"]], [96, 48])
        node = self.run("get", copy, picture["path"])["node"]
        self.check("review.alt", node["format"]["alt"], "图 <1>")
        with ZipFile(self.root / copy) as z:
            self.check("review.source", z.read(media["part"].lstrip("/")) == png, True)

    def presentation_tables(self):
        file, dest = "演示 表格.pptx", "演示 副本.pptx"
        page = "/slide[1]"
        table = page + "/table[1]"
        r = table + "/tr[1]"
        col = table + "/col"
        self.run("create", file, dest=file)
        self.run("add", file, "/", "--type", "slide", "--text", "Q1", dest=file)
        data = self.run("add", file, page, "--type", "table", "--rows", "2", "--columns", "2", dest=file)
        self.check("ppt.table.add", [data["path"], data["operation"], data["node"]["childCount"]],
                   [table, "add-table", 2])
        for i, label in enumerate(["名称<&>", "价格"], 1):
            path = f"{r}/tc[{i}]"
            data = self.run("set", file, path, "--text", label, dest=file)
            self.check(f"ppt.table.t{i}", [data["node"]["text"], data["operation"]], [label, "set-text"])
        row = self.run("add", file, table, "--type", "row", "--columns", "2", dest=file)
        self.check("ppt.table.row", [row["path"], row["node"]["childCount"]], [table+"/tr[3]", 2])
        add = self.run("add", file, table, "--type", "column", "--index", "1", "--text", "单位", dest=file)
        self.check("ppt.table.col", [add["path"], add["node"]["format"]["widthEmu"]], [col+"[2]", "4114800"])
        resized = self.run("set", file, col+"[2]", "--width-emu", "2000000", "--output", dest, dest=dest)
        self.check("ppt.table.resize", [resized["operation"], resized["node"]["format"]["widthEmu"]],
                   ["set-table-column-width", "2000000"])
        for cmd, arg, anchor, result in [("move", "--index", "0", 1), ("copy", "--after", col+"[3]", 4)]:
            copy = self.run(cmd, dest, col+"[2]", arg, anchor, dest=dest)
            self.check("ppt.table."+cmd, copy["node"]["path"], f"{col}[{result}]")
        swap = self.run("swap", dest, col+"[2]", col+"[3]", dest=dest)
        self.check("ppt.table.swap", swap["result"], {"first": col+"[3]", "second": col+"[2]"})
        self.run("remove", dest, col+"[2]", dest=dest)
        self.run("remove", dest, table+"/tr[2]", dest=dest)
        data = self.run("get", dest, table, "--depth", "2")["node"]
        self.check("ppt.table.text", data["text"], "单位\t名称<&>\t名称<&>\n单位\t\t")
        with ZipFile(self.root / dest) as z:
            frame = ET.fromstring(z.read("ppt/slides/slide1.xml")).find(".//{*}graphicFrame")
            widths = [int(el.attrib["w"]) for el in frame.findall(".//{*}tblGrid/{*}gridCol")]
            self.check("ppt.table.grid", widths, [2000000, 4114800, 4114800])
            ext = frame.find("{*}xfrm/{*}ext").attrib
            self.check("ppt.table.ext", [int(ext["cx"]), int(ext["cy"])], [sum(widths), 741680])
            rows = [["".join(t.text or "" for t in cell.iterfind(".//{*}t"))
                     for cell in row.findall("{*}tc")] for row in frame.findall(".//{*}tbl/{*}tr")]
            self.check("ppt.table.cells", rows, [["单位", "名称<&>", "名称<&>"], ["单位", "", ""]])
        for error, cmd, target, args in [
            ("row_grid_mismatch", "add", table, ("--type", "tr", "--columns", "2")),
            ("cell_grid_full", "add", r, ("--type", "tc", "--text", "不可写入")),
            ("cell_grid_invalid", "remove", r+"/tc[1]", ()),
            ("column_index_invalid", "add", table, ("--type", "col", "--index", "4")),
            ("width_invalid", "set", col+"[1]", ("--width-emu", "9223372036854775807")),
        ]:
            failed = self.run(cmd, dest, target, *args, reject=True)
            self.check("ppt.table.error."+error, failed["code"], "use.office.presentation_table_"+error)
        self.run("remove", dest, r, dest=dest)
        self.check("ppt.table.last", self.run("remove", dest, r, reject=True)["code"],
                   "use.office.presentation_last_table_row")
        self.run("remove", dest, table, dest=dest)
        steps = [dict(operation="add-table", parent=page, rows=2, columns=2),
                 dict(operation="set-text", path=r+"/tc[1]", text="Name"),
                 dict(operation="set-text", path=r+"/tc[2]", text="Value"),
                 dict(operation="add-table-column", parent=table, text="Inserted", index=1),
                 dict(operation="set-table-column-width", path=col+"[2]", widthEmu=2000000)]
        batch = self.root / "幻灯片.json"
        batch.write_bytes(json.dumps(dict(schemaVersion=1, mutations=steps)).encode())
        result = self.run("batch", dest, "--input", batch.name, dest=dest)["result"]
        self.check("ppt.table.batch", [result["applied"], result["paths"][0], result["paths"][3]],
                   [5, table, col+"[2]"])
        invalid = [dict(operation="add-table-row", parent=table),
                   dict(operation="set-text", path=table+"/tr[99]/tc[1]", text="missing")]
        batch.write_bytes(json.dumps(dict(schemaVersion=1, mutations=invalid)).encode())
        failed = self.run("batch", dest, "--input", batch.name, reject=True)
        self.check("ppt.table.batch.failed", failed["code"], "use.office.node_not_found")

    def typed_parts(self):
        for ext, parent in (("docx", "/"), ("xlsx", "/Sheet1"), ("pptx", "/slide[1]")):
            name = "parts." + ext
            self.run("create", name, dest=name)
            if ext == "pptx":
                self.run("add", name, "/", "--type", "slide", "--text", "趋势", dest=name)
            for kind in (("header", "footer", "chart") if ext == "docx" else ("chart",)):
                tag = f"part.{ext}.{kind}"
                dest = "图表 copy." + ext if kind == "chart" else name
                extra = ["--output", dest] if dest != name else []
                receipt = self.run("add-part", name, parent, "--type", kind, *extra, dest=dest)
                added = receipt["createdPart"]
                owner = dict(docx="word/document.xml", xlsx="xl/drawings/drawing1.xml", pptx="ppt/slides/slide1.xml")[ext]
                folder = dict(docx="word", xlsx="xl", pptx="ppt")[ext]
                part = f"{folder}/charts/chart1.xml" if kind == "chart" else f"word/{kind}1.xml"
                path = parent.rstrip("/") + "/" + kind + "[1]"
                self.check(tag + ".receipt", [receipt["operation"], added["type"], added["parent"],
                                             added["path"], added["ownerPart"], added["part"]],
                           ["add-part", kind, parent, path, "/" + owner, "/" + part])
                self.check(tag + ".relid", added["relationshipId"].startswith("rId"), True)
                raw = self.run("raw", dest, "/" + part)["part"]["root"]
                self.check(tag + ".root", raw["localName"], dict(header="hdr", footer="ftr", chart="chartSpace")[kind])
                with ZipFile(self.root / dest) as z:
                    directory, filename = posixpath.split(owner)
                    rels = ET.fromstring(z.read(posixpath.join(directory, "_rels", filename + ".rels")))
                    link, = [r for r in rels if r.get("Id") == added["relationshipId"]]
                    resolved = posixpath.normpath(posixpath.join(directory, link.get("Target"))).lstrip("/")
                    self.check(tag + ".target", [link.get("Type").rsplit("/", 1)[-1], resolved], [kind, part])
                    types = ET.fromstring(z.read("[Content_Types].xml"))
                    self.check(tag + ".type", len([t for t in types if t.get("PartName") == "/" + part]), 1)
                    # A typed part has a package relationship. No visible instance is inserted.
                    self.check(tag + ".visible", any(added["relationshipId"] in n.attrib.values()
                                                    for n in ET.fromstring(z.read(owner)).iter()), False)
            if ext != "docx":
                err = self.run("add-part", name, parent, "--type", "header", reject=True)
                self.check("part.unsupported." + ext, err["code"], "use.office.part_type_unsupported")
                err = self.run("add-part", name, "/bad", "--type", "chart", reject=True)
                self.check("part.missing." + ext, err["code"], "use.office.node_not_found")

    def arrangement(self):
        source = "正文 mixed.docx"
        path = self.root / source
        make_contract(path)
        with ZipFile(path) as archive:
            parts = {key: archive.read(key) for key in archive.namelist()}
        parts[PART] = (
            f'<w:document xmlns:w="{WORD}"><w:body>'
            '<w:p><w:r><w:rPr><w:b/></w:rPr><w:t>A</w:t></w:r><w:r><w:t>B</w:t></w:r></w:p>'
            '<w:tbl><w:tr><w:tc><w:p><w:r><w:t>X</w:t></w:r></w:p></w:tc>'
            '<w:tc><w:p><w:r><w:t>Y</w:t></w:r></w:p></w:tc></w:tr></w:tbl>'
            '<w:p><w:r><w:t>C</w:t></w:r></w:p><w:sectPr/></w:body></w:document>'
        ).encode()
        with ZipFile(path, "w") as archive:
            for name, data in parts.items():
                archive.writestr(name, data)

        first, second, table = "/body/p[1]", "/body/p[2]", "/body/tbl[1]"
        bold, plain = first + "/r[1]", first + "/r[2]"
        for n, (op, src, parent, at, anchor, result, value, order) in enumerate([
            ("move", first, "/body", "after", table, first, "AB", ["X\tY", "AB", "C"]),
            ("move", second, "/", "before", first, first, "C", ["C", "AB", "X\tY"]),
            ("copy", table, "/body", "before", first, table, "X\tY", ["X\tY", "AB", "X\tY", "C"]),
            ("copy", second, "/body", "after", first, second, "C", ["AB", "C", "X\tY", "C"]),
            ("move", bold, first, "after", plain, plain, "A", ["BA", "X\tY", "C"]),
            ("copy", plain, first, "before", bold, bold, "B", ["BAB", "X\tY", "C"]),
            ("move", first, None, None, None, second, "AB", ["X\tY", "C", "AB"]),
            ("copy", first, None, None, None, second, "AB", ["AB", "AB", "X\tY", "C"]),
        ]):
            label = f"arrange.{n}"
            dest = label + ".docx"
            flags = ["--to", parent, "--" + at, anchor] if at else []
            row = self.run(op, source, src, *flags, "--output", dest, dest=dest)
            self.check(label + ".receipt", [row[k] for k in ("path", "to", "position", "resultPath", "inPlace")],
                       [src, parent, dict(kind=at, path=anchor) if at else None, result, False])
            self.check(label + ".node", [row["node"]["path"], row["node"]["text"]], [result, value])
            output = self.root / dest
            data = output.read_bytes()
            # ZIP encoders differ. Validate each revision against its own output bytes.
            self.check(label + ".revision", row["revision"] == dict(
                archiveBytes=len(data), sha256=sha256(data).hexdigest()), True)
            with ZipFile(output) as archive:
                body = ET.fromstring(archive.read(PART)).find(f"{{{WORD}}}body")
            self.check(label + ".elements", [node.tag.split("}")[-1] for node in body],
                       ["tbl" if "\t" in text else "p" for text in order] + ["sectPr"])
            self.check(label + ".xml", ["".join(t.text or "" for t in child.iter(f"{{{WORD}}}t"))
                                       for child in body[:-1]], [s.replace("\t", "") for s in order])
            snapshot = self.run("get", dest, "/body", "--depth", "1")["node"]
            self.check(label + ".order", [child["text"] for child in snapshot["children"]], order)
            readback = self.run("get", dest, result, "--depth", "2")["node"]
            self.check(label + ".readback", readback == row["node"], True)
            bold_text = ["".join(t.text or "" for t in run.iter(f"{{{WORD}}}t"))
                         for run in body.iter(f"{{{WORD}}}r") if run.find(f"{{{WORD}}}rPr/{{{WORD}}}b") is not None]
            self.check(label + ".bold", bold_text, ["A"] * sum("A" in text for text in order))

        for cmd in ("move", "copy"):
            for args in [(first, "--before", second, "--index", "0"), (first, "--index", "99"),
                         (first, "--after", "/body/p[99]"), (first, "--to", table),
                         (bold, "--after", second + "/r[1]"), ("/body/p[0]", "--index", "0")]:
                self.run(cmd, source, *args, reject=True)

    def run_format(self):
        source = "合同 style.docx"
        make_contract(self.root / source)
        with ZipFile(self.root / source) as archive:
            parts = {name: archive.read(name) for name in archive.namelist()}
        parts[PART] = (
            f'<w:document xmlns:w="{WORD}"><w:body><w:p><w:r><w:rPr>'
            '<w:rFonts w:ascii="Test" w:eastAsia="宋体"/><w:b/><w:color w:val="004488"/>'
            '<w:sz w:val="25"/><w:u w:val="single"/><w:lang w:val="zh-CN"/>'
            '</w:rPr><w:t>草稿</w:t></w:r><w:r><w:t>尾</w:t></w:r></w:p>'
            '<w:sectPr/></w:body></w:document>'
        ).encode()
        with ZipFile(self.root / source, "w") as archive:
            for name, data in parts.items():
                archive.writestr(name, data)

        first = "/body/p[1]/r[1]"
        second = "/body/p[1]/r[2]"
        old = {"font": "Test", "font.eastAsia": "宋体", "color": "004488", "size": "12.5pt",
               "language": "zh-CN", "bold": "true", "underline": "single"}
        self.check("format.initial", self.run("get", source, first)["node"]["format"], old)
        text = " 定稿 <A&B> "
        expected = dict(old, bold="false", italic="true", underline="double", strike="true", doubleStrike="false")
        dest = "formatted.docx"
        result = self.run("set", source, first, "--text", text, "--bold", "false", "--italic", "TRUE",
                          "--underline", "DOUBLE", "--strikethrough", "true", "--double-strikethrough", "false",
                          "--output", dest, dest=dest)
        self.check("format.receipt", [result["operation"], result["inPlace"], result["node"]["text"]],
                   ["set-content-and-text-format", False, text])
        self.check("format.style", result["node"]["format"], expected)
        with ZipFile(self.root / dest) as archive:
            runs = ET.fromstring(archive.read(PART)).findall(f"{{{WORD}}}body/{{{WORD}}}p/{{{WORD}}}r")
        self.check("format.xml.text", ["".join(t.text or "" for t in r.iter(f"{{{WORD}}}t")) for r in runs],
                   [text, "尾"])
        props = runs[0].find(f"{{{WORD}}}rPr")
        for tag, val in [("b", "0"), ("bCs", "0"), ("i", "1"), ("iCs", "1"), ("u", "double"),
                         ("strike", "1"), ("dstrike", "0"), ("color", "004488"), ("sz", "25")]:
            self.check("format.xml." + tag, [e.get(f"{{{WORD}}}val") for e in props.findall(f"{{{WORD}}}{tag}")], [val])
        self.check("format.paragraph", self.run("get", dest, "/body/p[1]", "--depth", "1")["node"]["children"][0],
                   result["node"])
        for op in ("move", "copy"):
            output = "format-" + op + ".docx"
            moved = self.run(op, dest, first, "--after", second, "--output", output, dest=output)
            self.check("format." + op, moved["node"]["format"], expected)
            self.check("format." + op + ".readback", self.run("get", output, moved["resultPath"])["node"], moved["node"])
        cleared = self.run("set", dest, first, "--underline", "none", "--strikethrough", "false",
                           "--double-strikethrough", "true", dest=dest)
        self.check("format.cleared", [cleared["operation"], cleared["inPlace"], cleared["node"]["format"]],
                   ["set-text-format", True, dict(expected, underline="none", strike="false", doubleStrike="true")])
        self.check("format.untouched", self.run("get", dest, second)["node"]["text"], "尾")
        for args in [(first, "--bold", "yes"), (first, "--underline", "true"), ("/body/p[1]", "--italic", "true"),
                     (first, "--bold", "true", "--find", "草稿", "--replace", "bad"),
                     ("/body/p[1]/r[9]", "--bold", "true")]:
            self.run("set", source, *args, reject=True)

        family = '宋体 & "Demo"'
        typography = "字体 12.5.docx"
        styled = self.run("set", source, first, "--font-family", family, "--font-size", "18.50Pt",
                          "--text-color", "#12abEf", "--highlight", "dark_grey", "--language", "en-GB",
                          "--script", "superscript", "--text-case", "small-caps", "--output", typography,
                          dest=typography)
        expected_style = {**old, "font": family, "font.eastAsia": family, "font.complexScript": family,
                          "size": "18.5pt", "color": "12ABEF", "highlight": "dark-gray", "language": "en-GB",
                          "script": "superscript", "textCase": "small-caps"}
        self.check("font.receipt", [styled["operation"], styled["inPlace"], styled["node"]["format"]],
                   ["set-text-format", False, expected_style])
        self.check("font.reopen", self.run("get", typography, first)["node"], styled["node"])
        with ZipFile(self.root / typography) as archive:
            runs = ET.fromstring(archive.read(PART)).findall(f"{{{WORD}}}body/{{{WORD}}}p/{{{WORD}}}r")
        self.check("font.xml.text", ["".join(r.itertext()) for r in runs], ["草稿", "尾"])
        props = runs[0].find(f"{{{WORD}}}rPr")
        self.check("font.xml.names", [props.find(f"{{{WORD}}}rFonts").get(f"{{{WORD}}}{key}")
                                      for key in ("ascii", "hAnsi", "eastAsia", "cs")], [family] * 4)
        for tag, val in [("sz", "37"), ("szCs", "37"), ("color", "12ABEF"), ("highlight", "darkGray"),
                         ("lang", "en-GB"), ("vertAlign", "superscript"), ("caps", "0"), ("smallCaps", "1")]:
            self.check("font.xml." + tag, [e.get(f"{{{WORD}}}val") for e in props.findall(f"{{{WORD}}}{tag}")], [val])
        reset = self.run("set", typography, first, "--text-case", "none", "--script", "baseline",
                         "--highlight", "none", "--text", "定稿", dest=typography)
        self.check("font.reset", reset["node"]["format"],
                   dict(expected_style, script="baseline", textCase="none", highlight="none"))
        self.check("font.reset.reopen", self.run("get", typography, first)["node"], reset["node"])
        for flag, invalid in [("--font-family", " Leading"), ("--font-size", "12.25"), ("--font-size", "401"),
                              ("--text-color", "#abc"), ("--highlight", "pink"), ("--language", "en_US"),
                              ("--script", "normal"), ("--text-case", "uppercase")]:
            self.run("set", typography, first, "--text", "discard", flag, invalid, reject=True)

        paragraph = "/body/p[1]"
        aligned = "aligned.docx"
        result = self.run("set", source, paragraph, "--align", "justify", "--output", aligned, dest=aligned)
        self.check("align.receipt", [result["operation"], result["node"]["format"]], ["set-text-format", {"alignment": "both"}])
        self.check("align.query", self.run("query", aligned, "paragraph")["results"], [result["node"]])
        self.check("align.runs", self.run("get", aligned, first)["node"]["format"], old)
        with ZipFile(self.root / aligned) as archive:
            para = ET.fromstring(archive.read(PART)).find(f"{{{WORD}}}body/{{{WORD}}}p")
            self.check("align.xml", [e.get(f"{{{WORD}}}val") for e in para.findall(f"{{{WORD}}}pPr/{{{WORD}}}jc")], ["both"])
            self.check("align.text", [t.text for t in para.iter(f"{{{WORD}}}t")], ["草稿", "尾"])
        for value in ("left", "RIGHT", "center"):
            result = self.run("set", aligned, paragraph, "--align", value, "--text", "甲 & 乙", dest=aligned)
            self.check("align." + value, [result["operation"], result["node"]["format"], result["node"]["text"]],
                       ["set-content-and-text-format", {"alignment": value.lower()}, "甲 & 乙"])
        self.run("set", aligned, paragraph, "--text", "保留", dest=aligned)
        reopened = self.run("get", aligned, paragraph)["node"]
        self.check("align.persist", [reopened["format"], reopened["text"]], [{"alignment": "center"}, "保留"])
        for args in [(first, "--align", "left"), (paragraph, "--align", "both"),
                     (paragraph, "--align", "center", "--bold", "true"), ("/body/p[99]", "--align", "left")]:
            self.run("set", aligned, *args, reject=True)

    def cell_alignment(self):
        src, dest, addr = "blank.xlsx", "单元格 style.xlsx", "/Sheet1/B2"
        self.run("create", src, dest=src)
        result = self.run("set", src, "/Sheet1/b2", "--number", "123", "--align", "RIGHT",
                          "--vertical-align", "center", "--wrap-text", "true", "--text-rotation", "45",
                          "--indent", "2", "--shrink-to-fit", "false", "--reading-order", "rtl",
                          "--output", dest, dest=dest)
        expected = dict(alignment="right", verticalAlignment="center", wrapText="true", textRotation="45",
                        indent="2", shrinkToFit="false", readingOrder="rtl", valueType="Number")
        node = result["node"]
        self.check("cell.receipt", [result["operation"], node["path"], node["text"]],
                   ["set-content-and-text-and-cell-format", addr, "123"])
        self.check("cell.alignment", {key: node["format"][key] for key in expected}, expected)
        self.check("cell.reopen", self.run("get", dest, addr)["node"] == node, True)
        with ZipFile(self.root / dest) as archive:
            sheet = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
            cell = sheet.find(".//{*}c[@r='B2']")
            group = ET.fromstring(archive.read("xl/styles.xml")).find("{*}cellXfs")
            self.check("cell.index", int(cell.get("s")) == int(node["format"]["styleIndex"]), True)
            self.check("cell.count", int(group.get("count")) == len(group), True)
            self.check("cell.base", group[0].find("{*}alignment") is None, True)
            xf = group[int(cell.get("s"))]
            self.check("cell.apply", xf.get("applyAlignment"), "1")
            self.check("cell.xml", xf.find("{*}alignment").attrib,
                       dict(horizontal="right", vertical="center", wrapText="1", textRotation="45",
                            indent="2", shrinkToFit="0", readingOrder="2"))
        self.run("set", dest, addr, "--reading-order", "context", "--wrap-text", "false", dest=dest)
        self.run("set", dest, addr, "--text", "更新", dest=dest)
        node = self.run("get", dest, addr)["node"]
        self.check("cell.reset", [node["text"], node["format"].get("readingOrder"), node["format"]["wrapText"],
                                 node["format"]["alignment"]], ["更新", None, "false", "right"])
        self.run("set", dest, "/Sheet1/C3", "--formula", "1+2", "--text-rotation", "255", dest=dest)
        info = self.run("get", dest, "/Sheet1/C3")["node"]["format"]
        self.check("cell.formula", [info["formula"], info["textRotation"]], ["1+2", "255"])
        for flag, invalid in [("--wrap-text", "1"), ("--text-rotation", "181"), ("--indent", "256"),
                              ("--shrink-to-fit", "yes"), ("--reading-order", "auto"), ("--vertical-align", "left")]:
            self.run("set", dest, addr, "--text", "discard", flag, invalid, reject=True)

    def number_format_and_fill(self):
        source, dest = "blank.xlsx", "金额 fill.xlsx"
        addr = "/Sheet1/B2"
        code = '0.000 "件 & 套"'
        result = self.run("set", source, addr, "--number", "123", "--number-format", code, "--fill", "#1aB2c3",
                          "--wrap-text", "true", "--output", dest, dest=dest)
        node = result["node"]
        info = node["format"]
        self.check("paint.receipt", [result["operation"], node["text"], info["numberFormat"], info["fill"]],
                   ["set-content-and-cell-format", "123", code, "1AB2C3"])
        self.check("paint.reopen", self.run("get", dest, addr)["node"] == node, True)
        self.run("set", dest, "/Sheet1/C3", "--formula", "1+2", "--number-format", code, "--fill", "1AB2C3", dest=dest)
        with ZipFile(self.root / dest) as archive:
            sheet = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
            styles = ET.fromstring(archive.read("xl/styles.xml"))
            fills = styles.find("{*}fills")
            formats = styles.find("{*}numFmts")
            self.check("paint.formats", [f.get("formatCode") for f in formats], [code])
            self.check("paint.solid", [c.get("rgb") for c in fills.findall(".//{*}fgColor")], ["FF1AB2C3"])
            for group in (fills, formats):
                self.check("paint.count." + group.tag.split("}")[-1], int(group.get("count")), len(group))
            for ref in ("B2", "C3"):
                cell = sheet.find(f".//{{*}}c[@r='{ref}']")
                xf = styles.find("{*}cellXfs")[int(cell.get("s"))]
                fill = fills[int(xf.get("fillId"))].find("{*}patternFill")
                self.check("paint.xf." + ref, [xf.get("numFmtId") == formats[0].get("numFmtId"), xf.get("applyNumberFormat"),
                           xf.get("applyFill"), fill.get("patternType"), fill.find("{*}fgColor").get("rgb")],
                           [True, "1", "1", "solid", "FF1AB2C3"])
        self.run("set", dest, addr, "--number-format", "percent", "--fill", "none", dest=dest)
        reset = self.run("get", dest, addr)["node"]["format"]
        self.check("paint.reset", [reset["numberFormat"], reset["numberFormatId"], reset.get("fill"), reset["wrapText"]],
                   ["0.00%", "10", None, "true"])
        other = self.run("get", dest, "/Sheet1/C3")["node"]["format"]
        self.check("paint.other", [other["formula"], other["fill"], other["numberFormat"]], ["1+2", "1AB2C3", code])
        for flag, value in [("--fill", "red"), ("--fill", "#abc"), ("--number-format", ""), ("--number-format", "[Blue"),
                            ("--number-format", '0"'), ("--number-format", "1;2;3;4;5"), ("--number-format", "件"*256)]:
            self.run("set", dest, addr, "--number", "42", flag, value, reject=True)

    def conditional_formats(self):
        dest, path = "conditional 预算.xlsx", "/Sheet1/cf[1]"
        cases = [
            ("cell-is", ["--operator", "between", "--formula1", "2", "--formula2", "8",
                         "--fill", "#fce4d6", "--text-color", "9C0006", "--bold", "true"],
             dict(type="cellIs", operator="between", formula1="2", formula2="8", fill="FCE4D6",
                  fontColor="9C0006", fontBold="true", dxfId="0")),
            ("formula", ["--formula", "B2>1", "--fill-color", "00CC66"],
             dict(type="expression", formula="B2>1", fill="00CC66", dxfId="1")),
            ("contains-text", ["--text", "甲 & 乙"], dict(type="containsText", text="甲 & 乙")),
            ("top", ["--rank", "11", "--bottom", "true", "--percent", "true"],
             dict(type="top10", rank="11", bottom="true", percent="true")),
            ("above-average", ["--above", "false", "--std-dev", "1", "--equal-average", "true"],
             dict(type="aboveAverage", above="false", standardDeviations="1", equal="true")),
            ("time-period", ["--period", "last-7-days"], dict(type="timePeriod", period="last7Days")),
            ("data-bar", ["--color", "1133AA", "--min", "num:0", "--max", "90%", "--min-length", "5",
                          "--max-length", "80", "--show-value", "false"],
             dict(type="dataBar", color="1133AA", min="number:0", max="percent:90", minLength="5",
                  maxLength="80", showValue="false")),
            ("color-scale", ["--min-color", "CC0000", "--mid-color", "EEEEEE", "--max-color", "00AA00",
                             "--midpoint", "percentile:60"],
             dict(type="colorScale", min="min", max="max", mid="percentile:60", minColor="CC0000",
                  midColor="EEEEEE", maxColor="00AA00")),
            ("icon-set", ["--icon-set", "3-arrows", "--threshold", "0", "--threshold", "45%",
                          "--threshold", "percent:90", "--reverse", "true"],
             dict(type="iconSet", iconSet="3Arrows", showValue="true", reverse="true",
                  thresholds="percent:0;percent:45;percent:90")),
        ]
        expected = []
        for index, (kind, args, fields) in enumerate(cases, 1):
            col = chr(64 + index)
            area = f"{col}2:{col}8"
            command = ["--type", "conditional-format", "--rule-type", kind, "--range", f"{col}8:{col}2",
                       "--stop-if-true", "true", *args]
            row = self.run("add", "blank.xlsx" if index == 1 else dest, "/Sheet1", *command,
                           *(["--output", dest] if index == 1 else []), dest=dest)
            expected.append(dict(path=f"/Sheet1/cf[{index}]", tag="conditionalFormatting", type="conditional-formatting",
                                 text=area, preview=f"{fields['type']} ({area})", childCount=0,
                                 format=dict(fields, nativeMutable="true", stopIfTrue="true", priority=str(index), ref=area)))
            self.check("cf.add." + kind, [row["operation"], row["node"]], ["add-conditional-format", expected[-1]])
        self.check("cf.query", self.run("query", dest, "conditionalFormatting")["results"], expected)
        self.check("cf.filtered", self.run("query", dest, "conditionalFormatting[type=iconSet]")["results"], [expected[-1]])
        with ZipFile(self.root / dest) as z:
            sheet = ET.fromstring(z.read("xl/worksheets/sheet1.xml"))
            styles = ET.fromstring(z.read("xl/styles.xml"))
        rules = sheet.findall("{*}conditionalFormatting/{*}cfRule")
        self.check("cf.priorities", [r.get("priority") for r in rules], [str(i) for i in range(1, 10)])
        self.check("cf.predicate", rules[2].find("{*}formula").text, 'NOT(ISERROR(SEARCH("甲 & 乙",C2)))')
        self.check("cf.scale", [(t.get("type"), t.get("val")) for t in rules[7].findall("{*}colorScale/{*}cfvo")],
                   [("min", None), ("percentile", "60"), ("max", None)])
        self.check("cf.fills", [n.get("rgb") for n in styles.findall("{*}dxfs/{*}dxf/{*}fill/{*}patternFill/{*}fgColor")],
                   ["FFFCE4D6", "FF00CC66"])
        first = self.run("set", dest, path, "--operator", "gte", "--formula2", "none", "--stop-if-true", "false",
                         "--range", "B8:B2", "--range", "D1", dest=dest)
        fmt = dict(expected[0]["format"], operator="greaterThanOrEqual", stopIfTrue="false", ref="B2:B8 D1")
        del fmt["formula2"]
        self.check("cf.partial", [first["operation"], first["node"]["format"]], ["set-conditional-format", fmt])
        self.check("cf.reopen", self.run("get", dest, path)["node"], first["node"])
        for index, (kind, args, fields) in enumerate(cases[2:], 3):
            update = self.run("set", dest, path, "--rule-type", kind, *args, dest=dest)
            self.check("cf.change." + kind, update["node"]["format"],
                       dict(fields, nativeMutable="true", stopIfTrue="false", priority="1", ref="B2:B8 D1"))
        for kind, args, field, value in (
            ("above-average", ["--above-average", "false", "--standard-deviations", "2"], "standardDeviations", "2"),
            ("data-bar", ["--bar-color", "113355"], "color", "113355"),
            ("color-scale", ["--mid-point", "49"], "mid", "percentile:49"),
            ("icon-set", ["--icons", "4-rating"], "thresholds", "percent:0;percent:25;percent:50;percent:75"),
        ):
            for action in ("add", "set"):
                prefix = ("/Sheet1", "--type", "conditional-format", "--range", "L2") if action == "add" else (path,)
                row = self.run(action, dest, *prefix, "--cf-type", kind, *args, dest=dest)
                self.check("cf.alias." + action + kind, row["node"]["format"][field], value)
        for kind, args, suffix in (
            ("cell-is", ["--operator", "between", "--formula1", "0"], "formula2_required"),
            ("formula", ["--formula", "=A1>3"], "formula_invalid"),
            ("color-scale", ["--midpoint", "101"], "threshold_invalid"),
            ("data-bar", ["--min-length", "90", "--max-length", "60"], "bar_length_invalid"),
            ("icon-set", ["--threshold", "0", "--threshold", "30"], "icon_threshold_invalid"),
            ("top", ["--rank", "0"], "rank_invalid"),
            ("above-average", ["--std-dev", "4"], "std_dev_invalid"),
        ):
            error = self.run("set", dest, path, "--rule-type", kind, *args, reject=True)
            self.check("cf.reject." + kind, error["code"], "use.office.spreadsheet_conditional_format_" + suffix)
        self.run("remove", dest, path, dest=dest)
        for cmd, bad, code in (("get", "/Sheet1/cf[99]", "node_not_found"),
                               ("query", "conditionalFormatting[]", "selector_invalid")):
            self.check("cf.reject." + cmd, self.run(cmd, dest, bad, reject=True)["code"], "use.office." + code)
        self.check("cf.reindex", self.run("get", dest, path)["node"]["format"]["formula"], "B2>1")

    def data_validation(self):
        dest, path = "validation 状态.xlsx", "/Sheet1/dataValidation[1]"
        added = self.run("add", "blank.xlsx", "/Sheet1", "--type", "data-validation",
                         "--validation-type", "list", "--range", "C4:C1", "--sqref", "A1:A3 E1",
                         "--formula1", "草稿,Review,Approved", "--allow-blank", "false",
                         "--show-input", "true", "--show-error", "true", "--in-cell-dropdown", "false",
                         "--prompt-title", "进度", "--prompt", "A & B", "--error-title", "Oops",
                         "--error-message", "No <other>", "--error-style", "warning", "--output", dest, dest=dest)
        expected = dict(allowBlank="false", error="No <other>", errorStyle="warning", errorTitle="Oops",
                        formula1='"草稿,Review,Approved"', inCellDropdown="false", prompt="A & B", promptTitle="进度",
                        ref="C1:C4 A1:A3 E1", showError="true", showInput="true", type="list")
        node = dict(path=path, tag="dataValidation", type="data-validation", text=expected["ref"],
                    preview="list (C1:C4 A1:A3 E1)", childCount=0, format=expected)
        self.check("validation.add", [added["operation"], added["path"], added["node"]],
                   ["add-data-validation", path, node])
        self.check("validation.read", self.run("get", dest, path)["node"], node)
        self.check("validation.list", self.run("query", dest, "dataValidation[type=list]")["results"], [node])
        cell = self.run("get", dest, "/Sheet1/C2")["node"]["format"]
        self.check("validation.empty", [cell["empty"], cell["dataValidation"], cell["validationType"]],
                   ["true", path, "list"])
        with ZipFile(self.root / dest) as package:
            worksheet = ET.fromstring(package.read("xl/worksheets/sheet1.xml"))
        rule = worksheet.find("{*}dataValidations/{*}dataValidation")
        self.check("validation.dropdown", [rule.get("showDropDown"), rule.get("sqref"), rule.find("{*}formula1").text],
                   ["1", expected["ref"], expected["formula1"]])
        whole = self.run("add", dest, "/Sheet1", "--type", "data-validation", "--range", "F2:F9",
                         "--validation-type", "whole", "--operator", "between", "--formula1", "1", "--formula2", "10",
                         dest=dest)
        self.check("validation.whole", whole["node"]["format"],
                   dict(type="whole", operator="between", formula1="1", formula2="10", ref="F2:F9", allowBlank="true",
                        errorStyle="stop", showInput="true", showError="true", inCellDropdown="true"))
        overlap = self.run("set", dest, path, "--range", "E1:F3", reject=True)
        self.check("validation.overlap", [overlap["code"], overlap["details"]],
                   ["use.office.spreadsheet_validation_overlap", dict(requested="E1:F3", existing="F2:F9")])
        date = self.run("set", dest, path, "--validation-type", "date", "--operator", "between",
                        "--formula1", "2026-01-01", "--formula2", "2026-12-31", "--range", "D3:D1", "--sqref", "B2",
                        "--show-input", "false", "--show-error", "false", "--allow-blank", "true",
                        "--prompt-title", "none", "--prompt", "日期", "--error-title", "Date",
                        "--error-message", "none", "--error-style", "information", "--in-cell-dropdown", "true", dest=dest)
        self.check("validation.date", [date["operation"], date["node"]["format"]],
                   ["set-data-validation", dict(type="date", operator="between", formula1="46023", formula2="46387",
                    ref="D1:D3 B2", allowBlank="true", errorStyle="information", showInput="false", showError="false",
                    inCellDropdown="true", errorTitle="Date", prompt="日期")])
        updated = self.run("set", dest, path, "--validation-type", "time", "--operator", "lt", "--formula1", "12:34:56",
                           dest=dest)["node"]["format"]
        self.check("validation.time", [updated["formula1"], updated["operator"], updated.get("formula2"), updated["prompt"]],
                   ["0.524259259259259", "lessThan", None, "日期"])
        invalid = self.run("set", dest, path, "--formula1", "24:00", reject=True)
        self.check("validation.time.invalid", invalid["code"], "use.office.spreadsheet_validation_time_invalid")
        custom = self.run("set", dest, path, "--validation-type", "custom", "--formula1", "=AND(D1>0,D1<9)",
                          dest=dest)["node"]["format"]
        self.check("validation.custom", [custom["formula1"], custom.get("operator")], ["AND(D1>0,D1<9)", None])
        self.run("remove", dest, path, dest=dest)
        self.check("validation.reindex", self.run("get", dest, "/Sheet1/F2")["node"]["format"]["dataValidation"], path)
        self.run("remove", dest, path, dest=dest)
        with ZipFile(self.root / dest) as package:
            worksheet = ET.fromstring(package.read("xl/worksheets/sheet1.xml"))
        self.check("validation.removed", worksheet.find("{*}dataValidations") is None, True)

    def borders_and_merges(self):
        dest, area = "range 预算.xlsx", "/Sheet1/A1:B2"
        row = self.run("set", "blank.xlsx", "/sheet1/b2:a1", "--text", "001", "--border-all", "thin",
                       "--border-color", "#3858af", "--alignment", "right", "--valign", "center",
                       "--numfmt", "text", "--fill-color", "ABCDEF", "--wrap", "true", "--rotation", "45",
                       "--cell-direction", "rtl", "--output", dest, dest=dest)
        self.check("range.bounds", [row["node"]["path"], row["node"]["format"], row["node"]["childCount"]],
                   ["/Sheet1/B2:A1", {"merge": "false", "normalizedRef": "A1:B2"}, 4])
        values = self.run("get", dest, area, "--depth", "1")["node"]["children"]
        self.check("range.values", [(n["path"], n["text"]) for n in values],
                   [("/Sheet1/" + c, "001") for c in ("A1", "B1", "A2", "B2")])
        self.check("range.format", [values[0]["format"][k] for k in
                   ("alignment", "verticalAlignment", "numberFormat", "fill", "wrapText", "textRotation", "readingOrder")],
                   ["right", "center", "@", "ABCDEF", "true", "45", "rtl"])
        self.check("range.border", [v["format"]["borderLeftColor"] for v in values], ["3858AF"] * 4)
        args = ["--border-left", "medium-dashed", "--border-left-color", "FF0000",
                "--border-right", "double", "--border-right-color", "0000FF",
                "--border-top", "hair", "--border-top-color", "00AA00",
                "--border-bottom", "DASH_DOT", "--border-bottom-color", "00FFFF",
                "--border-diagonal", "slant-dash-dot", "--border-diagonal-color", "000000",
                "--border-diagonal-up", "true", "--border-diagonal-down", "false"]
        painted = self.run("set", dest, "/Sheet1/A1", *args, dest=dest)["node"]
        self.check("range.reopen", self.run("get", dest, "/Sheet1/A1")["node"] == painted, True)
        self.check("range.neighbor", self.run("get", dest, "/Sheet1/B1")["node"]["format"]["borderTop"], "thin")
        with ZipFile(self.root / dest) as archive:
            styles = ET.fromstring(archive.read("xl/styles.xml"))
            sheet = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
            xf = styles.find("{*}cellXfs")[int(sheet.find(".//{*}c[@r='A1']").get("s"))]
            borders = styles.find("{*}borders")
            self.check("range.count", int(borders.get("count")) == len(borders), True)
            self.check("range.apply", xf.get("applyBorder"), "1")
            border = borders[int(xf.get("borderId"))]
            self.check("range.diagonals", [border.get("diagonalUp"), border.get("diagonalDown")], ["1", "0"])
            for name, style, rgb in [("Left", "mediumDashed", "FF0000"), ("Right", "double", "0000FF"),
                                     ("Top", "hair", "00AA00"), ("Bottom", "dashDot", "00FFFF"),
                                     ("Diagonal", "slantDashDot", "000000")]:
                line = border.find("{*}" + name.lower())
                self.check("range.edge." + name, [line.get("style"), line.find("{*}color").get("rgb"),
                           painted["format"]["border" + name], painted["format"]["border" + name + "Color"]],
                           [style, "FF" + rgb, style, rgb])
        cleared = self.run("set", dest, "/Sheet1/A1", "--border", "none", dest=dest)["node"]["format"]
        self.check("range.clear", [cleared.get("borderLeft"), cleared["borderDiagonal"]], [None, "slantDashDot"])
        for args in [("--border-color", "112233"), ("--border-top", "none", "--border-top-color", "111111"),
                     ("--border-all", "thin", "--border-diagonal-color", "111111"), ("--border", "wide")]:
            self.run("set", dest, area, *args, reject=True)
        merged = self.run("set", dest, area, "--merge-cells", "true", dest=dest)
        self.check("merge.result", [merged["operation"], merged["changed"], merged["node"]["format"]["merge"]],
                   ["merge-cells", True, "true"])
        self.check("merge.again", self.run("set", dest, area, "--merge-cells", "true")["changed"], False)
        self.check("merge.list", self.run("query", dest, "mergeCell")["results"],
                   [dict(path="/Sheet1/mergeCell[1]", tag="mergeCell", type="range", text="A1:B2", childCount=0,
                         format={"ref": "A1:B2", "merge": "true"})])
        self.check("merge.anchor", self.run("get", dest, "/Sheet1/A1")["node"]["format"]["mergeAnchor"], "true")
        self.check("merge.covered", self.run("get", dest, "/Sheet1/B2")["node"]["format"]["mergeAnchor"], "false")
        for flag, code in [("true", "overlap"), ("false", "not_exact")]:
            error = self.run("set", dest, "/Sheet1/B2:D3", "--merge-cells", flag, reject=True)
            self.check("merge.conflict." + flag, error["code"], "use.office.spreadsheet_merge_" + code)
        removed = self.run("set", dest, area, "--merge-cells", "false", dest=dest)
        self.check("merge.remove", removed["node"]["format"]["merge"], "false")
        self.check("merge.contents", removed["node"]["text"], merged["node"]["text"])
        lang = self.run("set", "合同 style.docx", "/body/p[1]/r[1]", "--lang", "en-US",
                        "--output", "lang.docx", dest="lang.docx")
        self.check("lang.alias", lang["node"]["format"]["language"], "en-US")

    def workbook(self):
        self.run("create", BOOK, dest=BOOK)
        (self.root / "data.csv").write_bytes(b"9,99\n2,22\n1,11\n")
        self.run("import", BOOK, "/Sheet1", "data.csv", dest=BOOK)
        self.check("seed.cells", sheets(self.root / BOOK), [["Sheet1", BASE, {}]])
        self.run("add", BOOK, "/", "--type", "named-range", "--name", "Revenue", "--ref", "Sheet1!A1:B3",
                 "--output", "named.xlsx", dest="named.xlsx")
        self.run("add", BOOK, "/Sheet1", "--type", "auto-filter", "--range", "A1:B3",
                 "--output", "filter.xlsx", dest="filter.xlsx")
        for output in ("named.xlsx", "filter.xlsx"):
            self.check(output + ".preserved", sheets(self.root / output), [["Sheet1", BASE, {}]])
        with ZipFile(self.root / "named.xlsx") as archive:
            book = ET.fromstring(archive.read("xl/workbook.xml"))
            names = [[node.get("name"), node.text] for node in book.findall("{*}definedNames/{*}definedName")]
            self.check("add.definedName", names, [["Revenue", "Sheet1!A1:B3"]])
        with ZipFile(self.root / "filter.xlsx") as archive:
            parts = [n for n in archive.namelist() if n.startswith("xl/worksheets/") and n.endswith(".xml")]
            require(len(parts) == 1, "unexpected sheet part count")
            sheet = ET.fromstring(archive.read(parts[0]))
            self.check("add.autoFilter", [node.get("ref") for node in sheet.findall("{*}autoFilter")], ["A1:B3"])
        for cmd, arguments, expected in (
            ("insert-rows", ["2", "--count", "2"], {"A1":"9","B1":"99","A4":"2","B4":"22","A5":"1","B5":"11"}),
            ("insert-columns", ["2", "--count", "2"], {"A1":"9","D1":"99","A2":"2","D2":"22","A3":"1","D3":"11"}),
            ("delete-rows", ["1", "--count", "1"], {"A1":"2","B1":"22","A2":"1","B2":"11"}),
            ("delete-columns", ["1", "--count", "1"], {"A1":"99","A2":"22","A3":"11"}),
        ):
            output = cmd + ".xlsx"
            self.run(cmd, BOOK, "/Sheet1", *arguments, "--output", output, dest=output)
            self.check(cmd + ".cells", sheets(self.root / output), [["Sheet1", expected, {}]])
        for cmd, source, tab, value, names in (
            ("rename-sheet", BOOK, "/Sheet1", "Data", ["Data"]),
            ("copy-sheet", BOOK, "/Sheet1", "Data", ["Sheet1", "Data"]),
            ("move-sheet", "copy-sheet.xlsx", "/Data", "1", ["Data", "Sheet1"]),
        ):
            output = cmd + ".xlsx"
            self.run(cmd, source, tab, value, "--output", output, dest=output)
            self.check(cmd + ".sheets", sheets(self.root / output), [[n, BASE, {}] for n in names])
        for flag, value in (("--number", "45"), ("--text", "Demo")):
            output = flag[2:] + ".xlsx"
            self.run("set", BOOK, "/Sheet1/B3", flag, value, "--output", output, dest=output)
            self.check(flag + ".cells", sheets(self.root / output), [["Sheet1", dict(BASE, B3=value), {}]])
            with ZipFile(self.root / output) as archive:
                sheet = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
                cell = sheet.find(".//{*}c[@r='B3']")
                require(cell is not None, "missing B3")
                if flag == "--number":
                    self.check("B3.numeric", cell.get("t", "n"), "n")
                else:
                    self.check("B3.text", cell.get("t") in ("inlineStr", "str"), True)
        self.run("set", BOOK, "/Sheet1/C1", "--formula", "A1*2", "--output", "formula.xlsx", dest="formula.xlsx")
        self.check("set.formula", sheets(self.root / "formula.xlsx")[0][2], {"C1":"A1*2"})
        self.run("recalculate", "formula.xlsx", "--output", "calc.xlsx", dest="calc.xlsx")
        self.check("recalculate.cells", sheets(self.root / "calc.xlsx"), [["Sheet1", dict(BASE, C1="18"), {"C1":"A1*2"}]])

    def worksheet_placement(self):
        book = "tabs 预算.xlsx"
        copied = self.run("copy", BOOK, "/Sheet1", "--to", "/", "--name", "预算", "--index", "0",
                          "--output", book, dest=book)
        self.check("tab.copy", [copied[k] for k in ("name", "resultPath", "kind", "inPlace")],
                   ["预算", "/预算", "spreadsheet", False])
        self.check("tab.cells", sheets(self.root / book), [["预算", BASE, {}], ["Sheet1", BASE, {}]])
        self.run("set", book, "/预算/A1", "--number", "7", dest=book)
        self.run("add", book, "/预算", "--type", "named-range", "--name", "LocalTax",
                 "--ref", "A1", "--scope", "预算", dest=book)
        for index, pos in enumerate((("--before", "/预算"), ("--index", "1"))):
            moved = self.run("move", book, "/Sheet1", *pos, dest=book)
            self.check(f"tab.move.{index}", [moved["resultPath"], moved["node"]["type"]], ["/Sheet1", "worksheet"])
            data = [["Sheet1", BASE, {}], ["预算", dict(BASE, A1="7"), {}]]
            self.check(f"tab.values.{index}", sheets(self.root / book), data if index == 0 else data[::-1])
            with ZipFile(self.root / book) as z:
                wb = ET.fromstring(z.read("xl/workbook.xml"))
                self.check(f"tab.scope.{index}", [(n.get("name"), n.get("localSheetId")) for n
                           in wb.findall("{*}definedNames/{*}definedName")], [("LocalTax", str(1-index))])
        for command, args, code in (("copy", (), "spreadsheet_copy_name_required"),
                                    ("copy", ("--name", "预算"), "spreadsheet_sheet_exists"),
                                    ("move", ("--index", "2"), "position_invalid"),
                                    ("move", ("--before", "/Missing"), "node_not_found")):
            error = self.run(command, book, "/Sheet1", *args, reject=True)
            self.check("tab.reject." + code, error["code"], "use.office." + code)

    def spreadsheet_tables(self):
        book, table = "table 报表.xlsx", "/Sheet1/table[1]"
        self.run("create", book, dest=book)
        criterion = '{"column":0,"criteria":{"type":"contains","value":"West"}}'
        added = self.run("add", book, "/Sheet1", "--type", "table", "--name", "Sales",
                         "--display-name", "Orders", "--range", "A1:C10",
                         "--table-column", "区域", "--table-column", "Qty", "--table-column", "Price",
                         "--header-row", "true", "--totals-row", "true", "--table-style", "medium:4",
                         "--show-first-column", "false", "--show-last-column", "true",
                         "--show-row-stripes", "true", "--show-column-stripes", "false", "--filter", criterion,
                         dest=book)
        self.check("table.add", [added["operation"], added["path"]], ["add-spreadsheet-table", table])
        attrs = dict(name="Sales", displayName="Orders", ref="A1:C10", styleFamily="medium", styleNumber="4",
                     id="1", nativeMutable="true", headerRow="true", totalsRow="true", showFirstColumn="false",
                     showLastColumn="true", showRowStripes="true", showColumnStripes="false")
        self.check("table.attributes", added["node"]["format"], attrs)
        children = added["node"]["children"]
        self.check("table.columns", [c["text"] for c in children], ["区域", "Qty", "Price", "A1:C9"])
        self.check("table.add.filter", children[3]["children"][0]["format"]["criteriaType"], "contains")
        self.check("table.readback", self.run("get", book, table, "--depth", "2")["node"], added["node"])
        self.check("table.query", self.run("query", book, "table[name=Sales]")["results"][0]["format"], attrs)
        self.run("set", book, table, "--totals-row", "false", "--text", "blocked", reject=True)
        self.run("set", book, table, "--range", "A1:C3", "--range", "A1:C4", reject=True)
        err = self.run("set", book, table, "--style", "light:22", reject=True)
        self.check("table.invalid.style", err["code"], "use.office.spreadsheet_table_style_invalid")
        updated = self.run("set", book, table, "--name", "Inventory", "--display-name", "Stock", "--range", "B2:D7",
                           "--table-column", "Area", "--table-column", "Units", "--table-column", "Cost",
                           "--style", "dark:2", "--header-row", "true", "--totals-row", "false",
                           "--show-first-column", "true", "--show-last-column", "false",
                           "--show-column-stripes", "true", "--show-row-stripes", "false", dest=book)
        attrs.update(name="Inventory", displayName="Stock", ref="B2:D7", styleFamily="dark", styleNumber="2",
                     totalsRow="false", showFirstColumn="true", showLastColumn="false",
                     showColumnStripes="true", showRowStripes="false")
        self.check("table.changed", updated["node"]["format"], attrs)
        self.check("table.filter.kept", self.run("get", book, table + "/autofilter")["node"]["childCount"], 1)
        with ZipFile(self.root / book) as z:
            part = ET.fromstring(z.read("xl/tables/table1.xml"))
            self.check("table.saved.range", [part.get("ref"), part.find("{*}autoFilter").get("ref")], ["B2:D7"]*2)
            self.check("table.saved.columns", [c.get("name") for c in part.findall("{*}tableColumns/{*}tableColumn")],
                       ["Area", "Units", "Cost"])
            self.check("table.saved.style", part.find("{*}tableStyleInfo").get("name"), "TableStyleDark2")
        cleared = self.run("set", book, table, "--clear-filters", "--table-style", "none", "--display-name", "none", dest=book)
        fmt = cleared["node"]["format"]
        self.check("table.style.cleared", [fmt["styleFamily"], fmt["displayName"], fmt["showFirstColumn"]],
                   ["none", "Inventory", "false"])
        self.check("table.filter.cleared", self.run("get", book, table + "/autofilter")["node"]["childCount"], 0)
        self.run("remove", book, table, dest=book)
        self.check("table.removed", self.run("query", book, "table")["matches"], 0)
        with ZipFile(self.root / book) as z:
            self.check("table.removed.part", "xl/tables/table1.xml" in z.namelist(), False)
            self.check("table.removed.type", b"/xl/tables/table1.xml" in z.read("[Content_Types].xml"), False)
        self.run("add", book, "/Sheet1", "--type", "table", "--name", "Plain", "--range", "B2:B5",
                 "--table-column", "金额", "--style", "light:21", dest=book)
        self.check("table.readded", self.run("query", book, "table")["results"][0]["format"]["name"], "Plain")

    def worksheet_filters(self):
        book, path = "筛选.xlsx", "/Sheet1/autofilter"
        values = '{"column":0,"criteria":{"type":"values","values":["Open","Closed"],"includeBlanks":true}}'
        limit = '{"column":2,"criteria":{"type":"greater-than","value":"100"}}'
        dynamic = '{"column":1,"criteria":{"type":"dynamic","kind":"this-month"}}'
        error = self.run("add", BOOK, "/Sheet1", "--type", "auto-filter", "--range", "A1:C20",
                         "--clear-filters", reject=True)
        self.check("filter.clear_on_add", error["code"], "use.cli.invalid_usage")
        added = self.run("add", BOOK, "/Sheet1", "--type", "auto-filter", "--range", "A1:C20",
                         "--filter", values, "--filter", limit, "--output", book, dest=book)
        self.check("filter.add", [added["operation"], added["path"]], ["add-spreadsheet-auto-filter", path])
        self.check("filter.readback", self.run("get", book, path, "--depth", "2")["node"], added["node"])
        self.check("filter.values", [c["text"] for c in added["node"]["children"][0]["children"]], ["Open", "Closed"])
        self.check("filter.columns", [c["format"]["column"] for c in added["node"]["children"]], ["0", "2"])
        with ZipFile(self.root / book) as z:
            sheet = ET.fromstring(z.read("xl/worksheets/sheet1.xml"))
            columns = sheet.findall("{*}autoFilter/{*}filterColumn")
            self.check("filter.xml", [columns[0].find("{*}filters").get("blank"),
                                     columns[1].find("{*}customFilters/{*}customFilter").get("val")], ["1", "100"])
        for args in (["--filter", values, "--text", "blocked"], ["--filter", values, "--clear-filters"],
                     ["--filter", "{}"], ["--filter", values, "--filter", values],
                     ["--filter", '{"column":1,"criteria":{"type":"blanks"},"unknown":2}']):
            self.run("set", book, path, *args, reject=True)
        self.run("set", book, path, "--range", "A1:C25", dest=book)
        kept = self.run("get", book, path, "--depth", "2")["node"]
        self.check("filter.kept", kept["children"], added["node"]["children"])
        changed = self.run("set", book, "/Sheet1/auto-filter", "--range", "B2:D30", "--filter", dynamic, dest=book)
        self.check("filter.changed", changed["node"]["format"]["ref"], "B2:D30")
        result = self.run("query", book, "filtercolumn[criteriaType=dynamic]")
        self.check("filter.query", [result["matches"], result["results"][0]["format"]["column"]], [1, "1"])
        cleared = self.run("set", book, path, "--clear-filters", dest=book)
        self.check("filter.cleared", cleared["node"]["childCount"], 0)
        self.run("remove", book, path, dest=book)
        self.check("filter.removed", self.run("query", book, "autofilter")["matches"], 0)
        self.check("filter.cells", sheets(self.root / book), [["Sheet1", BASE, {}]])

    def named_ranges(self):
        dest = "named.xlsx"
        local = self.run("add", dest, "/Sheet1", "--type", "named-range", "--name", "Revenue",
                         "--refers-to", "A1:B2", "--comment", "本季 & 长期", "--volatile", "true",
                         "--scope", "Sheet1", dest=dest)
        local_path = "/namedrange[@name=Revenue][@scope=Sheet1]"
        self.check("names.local", local["path"], local_path)
        self.check("names.format", local["node"]["format"], {
            "name": "Revenue", "ref": "'Sheet1'!A1:B2", "scope": "Sheet1",
            "comment": "本季 & 长期", "volatile": "true"})
        collection = self.run("get", dest, "/namedrange")["node"]
        self.check("names.collection", [collection["tag"], collection["type"], collection["childCount"]],
                   ["namedranges", "named-range-collection", 2])
        self.check("names.paths", [n["path"] for n in collection["children"]],
                   ["/namedrange[@name=Revenue][@scope=workbook]", local_path])
        self.check("names.get", self.run("get", dest, local_path)["node"], local["node"])
        filtered = self.run("query", dest, "namedrange[scope=Sheet1][name=Revenue]")
        self.check("names.filtered", [filtered["matches"], filtered["results"]], [1, [local["node"]]])
        err = self.run("get", dest, "/namedrange[@name=Revenue]", reject=True)
        self.check("names.ambiguous", err["code"], "use.office.spreadsheet_named_range_ambiguous")
        for name, ref, suffix in (("Revenue", "Sheet1!A1", "duplicate"), ("A1", "Sheet1!A1", "name_invalid"),
                                  ("Global", "A1", "ref_invalid")):
            err = self.run("add", dest, "/", "--type", "named-range", "--name", name, "--ref", ref, reject=True)
            self.check("names." + suffix, err["code"], "use.office.spreadsheet_named_range_" + suffix)
        updated = self.run("set", dest, "/namedrange[1]", "--name", "销售额", "--refers-to", "Sheet1!A1",
                           "--comment", "合计", "--volatile", "true", "--scope", "Sheet1", dest=dest)
        self.check("names.renamed", updated["path"], "/namedrange[@name=%E9%94%80%E5%94%AE%E9%A2%9D][@scope=Sheet1]")
        with ZipFile(self.root / dest) as z:
            book = ET.fromstring(z.read("xl/workbook.xml"))
            entries = [[e.get("name"), e.get("localSheetId"), e.get("comment"), e.text]
                       for e in book.findall("{*}definedNames/{*}definedName")]
            self.check("names.xml", entries, [["销售额", "0", "合计", "Sheet1!A1"],
                                               ["Revenue", "0", "本季 & 长期", "'Sheet1'!A1:B2"]])
        cleared = self.run("set", dest, updated["path"], "--scope", "workbook", "--ref", "Sheet1!B2",
                           "--comment", "none", "--volatile", "false", dest=dest)
        self.check("names.cleared", cleared["node"]["format"],
                   {"name": "销售额", "scope": "workbook", "ref": "Sheet1!B2", "volatile": "false"})
        self.check("names.remove", self.run("remove", dest, "/namedrange[2]", dest=dest)["path"], "/namedrange[2]")
        self.check("names.remaining", self.run("query", dest, "namedrange")["results"], [cleared["node"]])
        self.run("remove", dest, cleared["path"], dest=dest)
        self.check("names.empty", self.run("get", dest, "/namedrange")["node"]["childCount"], 0)
        self.check("names.cells", sheets(self.root / dest), [["Sheet1", BASE, {}]])

    def collaboration(self):
        identity = ["--artifact-id", "contract", "--kind", "markdown", "--actor-id", "alice", "--mode", "edit",
                    "--actor-kind", "human", "--namespace", "native.test"]
        for cmd, store, client in (("create", "original", 42), ("join", "joined", 43)):
            flags = ["--input", "update.bin"] if cmd == "join" else []
            result = self.run("collab " + cmd, store, *identity, "--operation-id", cmd + "-1",
                              "--client-id", str(client), *flags, store=store)
            self.check(cmd + ".action", result["action"], "created" if cmd == "create" else "joined")
            inspection = self.run("collab inspect", store)
            manifest = inspection.get("replica", inspection)["manifest"]
            self.check(cmd + ".persisted", [manifest[k] for k in ("artifactId", "kind", "clientId")],
                       ["contract", "markdown", client])
            self.check(cmd + ".identity", [manifest[k] for k in ("actorId", "actorKind", "mode", "namespace")],
                       ["alice", "human", "edit", "native.test"])
            if cmd == "create":
                (self.root / "v1.bin").write_bytes(b"\0")
                for key, value in (("--state-vector", "AA=="), ("--state-vector-input", "v1.bin")):
                    diff = self.run("collab diff", store, key, value)
                    fields = ("updateBase64", "updateBytes", "updateSha256", "stateVectorBase64")
                    self.check("diff."+key, [diff[f] for f in fields],
                               ["AAA=", 2, sha256(b"\0\0").hexdigest(), "AA=="])
                # Empty state vector, empty update, y-sync protocol type and binary payload lengths.
                for action, args, output, wanted in (
                    ("diff", [store], "update.bin", b"\x00\x00"),
                    ("sync-step1", [store], "request.bin", b"\x00\x00\x01\x00"),
                    ("encode-update", ["--input", "update.bin"], "packed.bin", b"\x00\x02\x02\x00\x00"),
                    ("handle-message", [store, "--input", "request.bin"], "reply.bin", b"\x00\x01\x02\x00\x00"),
                ):
                    self.run("collab " + action, *args, "--output", output, dest=output)
                    self.check(action + ".wire", (self.root / output).read_bytes().hex(), wanted.hex())

    def run_all(self):
        self.document()
        self.previews()
        self.hyperlinks()
        self.word_tables()
        self.presentation_tables()
        self.slide_review()
        self.dump_and_replay()
        self.typed_parts()
        self.arrangement()
        self.run_format()
        self.cell_alignment()
        self.number_format_and_fill()
        self.borders_and_merges()
        self.data_validation()
        self.conditional_formats()
        self.workbook()
        self.worksheet_placement()
        self.named_ranges()
        self.spreadsheet_tables()
        self.worksheet_filters()
        self.collaboration()
        for cmd, options in SAMPLE_OPTIONS.items():
            require({"--json", *options} <= self.flags[cmd], f"unexercised CLI sample {cmd}")
        return dict(calls=dict(self.calls), assertions=self.checks)


def observe(binary):
    with tempfile.TemporaryDirectory(prefix="KOffice CLI contract ") as tmp:
        return Probe(Path(binary).resolve(strict=True), Path(tmp).resolve()).run_all()


def exercise(cli, aster=None):
    reference = Path(aster or aster_office_baseline()).resolve(strict=True)
    candidate = Path(cli).resolve(strict=True)
    hashes = [sha256_file(p) for p in (candidate, reference)]
    require(hashes[0] != hashes[1], "candidate and reference must be distinct binaries")
    actual = observe(candidate)
    expected = observe(reference)
    same(actual, expected, "normalized CLI effects")
    return dict(scope="partial", candidate=hashes[0], reference=hashes[1],
                sample_options=SAMPLE_OPTIONS, **actual)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    report = exercise(args.cli, args.aster)
    print(json.dumps(report, ensure_ascii=False, sort_keys=True))
