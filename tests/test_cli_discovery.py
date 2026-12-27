"""Exercise agent discovery and routing through the two shipped executables."""
import codecs
from hashlib import sha256
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from zipfile import ZipFile

BIN = Path(__file__).resolve().parents[1] / "target/bin"
CLI = (BIN / "koffice-cli",)
DESKTOP = (BIN / "koffice",)


class Discovery(unittest.TestCase):
    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.root = Path(home.name)
        self.env = dict(PATH="/usr/bin:/bin", HOME=home.name, USERPROFILE=home.name, TMPDIR=home.name,
                        TEMP=home.name, TMP=home.name)

    def call(self, *args, entry=CLI, invalid=False):
        p = subprocess.run([*entry, *args], capture_output=True, cwd=self.root, env=self.env,
                           timeout=15, encoding="utf-8", input="")
        self.assertEqual(p.returncode, int(invalid), (args, p.stderr, p.stdout[:200]))
        return p.stdout

    def data(self, *args, entry=CLI):
        envelope = json.loads(self.call(*args, "--json", entry=entry))
        self.assertEqual(envelope["schemaVersion"], 1)
        self.assertIs(envelope["ok"], True)
        return envelope["data"]

    def test_command_tree_matches_help_and_both_entrypoints(self):
        catalog = self.data("schema")
        self.assertEqual(self.data("schema", entry=DESKTOP), catalog)
        self.assertEqual(catalog["kcliApiVersion"], 1)
        commands = {c["name"]: c for c in catalog["commands"]}
        self.assertEqual(len(commands), len(catalog["commands"]))
        self.assertEqual(sum(c["effect"] != "group" for c in commands.values()), 61)
        for name, cmd in commands.items():
            with self.subTest(name=name):
                self.assertIn(cmd, self.data("help", *name.split())["commands"])
                self.assertEqual(cmd["inPlaceByDefault"], cmd["effect"] == "edit")
                if cmd["inPlaceByDefault"]:
                    self.assertIn("--output", [f["name"] for f in cmd["options"]])
        self.assertEqual(self.data("schema", "collab", "mutate")["commands"], [commands["collab mutate"]])
        self.assertEqual(commands["collab mutate"]["effect"], "replica")
        self.assertEqual(commands["get"]["effect"], "read")
        self.assertEqual(commands["raw"]["effect"], "write")
        self.assertEqual(commands["mcp"]["effect"], "stdio")
        self.assertEqual(commands["collab serve"]["effect"], "network")
        flags = {name: {f["name"]: f for f in cmd["options"]} for name, cmd in commands.items()}
        self.assertFalse(flags["raw"]["--output"]["required"])
        self.assertEqual(flags["add"]["--index"]["type"], "integer")
        self.assertEqual(flags["set"]["--width-emu"]["type"], "integer")
        self.assertEqual(flags["skills get"]["--full"]["type"], "switch")
        self.assertTrue(flags["sort"]["--key"]["repeatable"])
        self.assertEqual(flags["sort"]["--header"]["type"], "boolean")
        self.assertEqual(flags["import"]["--header"]["type"], "switch")
        for command in ("add", "set"):
            options = flags[command]
            self.assertEqual(options["--range"]["alias"], "--sqref")
            self.assertTrue(options["--range"]["repeatable"])
            self.assertEqual(options["--validation-type"]["choices"],
                             ["list", "whole", "decimal", "date", "time", "text-length", "custom"])
            self.assertEqual(options["--ref"]["alias"], "--refers-to")
            self.assertEqual(options["--rule-type"]["alias"], "--cf-type")
            self.assertEqual(len(set(options["--rule-type"]["choices"])), 20)
            self.assertIn("icon-set", options["--rule-type"]["choices"])
            self.assertIn("5Quarters", options["--icon-set"]["choices"])
            self.assertIn("last7Days", options["--period"]["choices"])
            self.assertEqual(options["--style"]["alias"], "--table-style")
            self.assertEqual(options["--clear-filters"]["type"], "switch")
            for name in ("--threshold", "--table-column", "--filter"):
                self.assertTrue(options[name]["repeatable"])
            for name in ("--allow-blank", "--show-input", "--show-error", "--in-cell-dropdown",
                         "--volatile", "--stop-if-true", "--show-value", "--reverse", "--show-row-stripes",
                         "--header-row", "--totals-row", "--show-first-column", "--show-last-column",
                         "--show-column-stripes"):
                self.assertEqual(options[name]["type"], "boolean")
        self.assertEqual(flags["set"]["--border-all"]["alias"], "--border")
        self.assertEqual(flags["set"]["--merge-cells"]["type"], "boolean")
        self.assertIn("slantDashDot", flags["set"]["--border-diagonal"]["choices"])
        for name, flag in [("sign", "--key-hex"), ("encrypt", "--password"), ("collab serve", "--auth-token")]:
            self.assertTrue(flags[name][flag]["sensitive"])
        self.assertEqual(list(self.root.iterdir()), [])

    def test_output_help_and_overwrite_behavior(self):
        outputs = {}
        for cmd in self.data("schema")["commands"]:
            for flag in cmd["options"]:
                if flag["name"] == "--output":
                    outputs[cmd["name"]] = flag["summary"]
                    if cmd["effect"] == "edit":
                        self.assertIn("overwrite", flag["summary"].lower())
                        self.assertIn("source", flag["summary"])
        for name in ("export-pdf", "encrypt", "decrypt", "sign"):
            self.assertIn("overwrite", outputs[name].lower())
        for name in ("view", "raw", "dump", "collab diff", "collab encode-update",
                     "collab sync-step1", "collab handle-message"):
            self.assertIn("new", outputs[name].lower())
        for name in ("set", "export-pdf", "collab handle-message"):
            help_text = " ".join(self.call(*name.split(), "--help").split())
            self.assertIn(outputs[name], help_text)

        self.data("create", "原件.xlsx")
        src = self.root / "原件.xlsx"
        original = src.read_bytes()
        dest = self.root / "备份.xlsx"
        dest.write_bytes(b"existing")
        self.data("set", src.name, "/Sheet1/A1", "--text", "new", "-o", dest.name)
        self.assertEqual(src.read_bytes(), original)
        self.assertEqual(self.data("get", dest.name, "/Sheet1/A1")["node"]["text"], "new")
        self.data("set", src.name, "/Sheet1/A1", "--text", "updated", "-o", src.name)
        self.assertEqual(self.data("get", src.name, "/Sheet1/A1")["node"]["text"], "updated")
        pdf = self.root / "输出.pdf"
        pdf.write_bytes(b"existing")
        self.data("export-pdf", src.name, "-o", pdf.name)
        self.assertTrue(pdf.read_bytes().startswith(b"%PDF-"))

    def test_replica_minimum_identity_and_conditional_flags(self):
        tree = {cmd["name"]: cmd for cmd in self.data("schema")["commands"]}
        flags = {cmd["name"]: {f["name"]: f for f in cmd["options"]}
                 for cmd in self.data("schema", "collab")["commands"]}
        creation = {"--actor-id": "alice", "--operation-id": "init", "--artifact-id": "n", "--kind": "markdown"}

        def minimum(command, values):
            key = "collab " + command
            for path in [("help", "collab", command), ("collab", command, "--help"), ("schema", "collab", command)]:
                self.assertEqual(self.data(*path)["commands"], [tree[key]])
            required = {k for k, f in flags[key].items() if f["required"]}
            self.assertEqual(required, values.keys(), command)
            return [word for pair in values.items() for word in pair]

        def refused(command, path, *args, error="usage"):
            store = self.root / path
            before = store.read_bytes() if store.exists() else None
            result = json.loads(self.call("collab", command, path, *args, "--json", invalid=True))
            self.assertEqual(result["error"]["code"], "office.collaboration." + error)
            self.assertEqual(store.read_bytes() if store.exists() else None, before)

        change = json.dumps(dict(type="markdown-replace", expectedMarkdown="", markdown="test"))
        for command in ("create", "join"):
            values = creation.copy()
            if command == "join":
                values["--input"] = "seed.bin"
            options = flags["collab " + command]
            args = minimum(command, values)
            help_text = " ".join(self.call("collab", command, "--help").split())
            self.assertEqual(help_text.split("Options:", 1)[1].count("[required]"), len(values))
            refused(command, command, *args[2:], error="create_failed")
            manifest = self.data("collab", command, command, *args)["replica"]["manifest"]
            for flag, field in (("--actor-kind", "actorKind"), ("--mode", "mode"), ("--namespace", "namespace")):
                self.assertEqual(manifest[field], options[flag]["default"])
                self.assertIn("[default: " + manifest[field] + "]", help_text)
            self.assertGreater(manifest["clientId"], 0)
            if command == "create":
                ids = minimum("mutate", {"--actor-id": "alice", "--operation-id": "edit"})
                refused("mutate", command, *ids)
                refused("mutate", command, *ids, "--mutation", change, "--mutation-input", "unused")
                self.data("collab", "mutate", command, *ids, "--mutation", change)
                self.data("collab", "diff", command, "--output", "seed.bin")
        self.data("collab", "sync-step1", "join", "--output", "step1.bin")
        message = minimum("handle-message", {"--input": "step1.bin"})
        self.data("collab", "handle-message", "create", *message, "--output", "step2.bin")
        refused("handle-message", "join", "--input", "step2.bin", error="sync_identity_required")
        for command in ("apply", "checkpoint", "leave"):
            values = {"--actor-id": "alice", "--operation-id": command}
            if command == "apply":
                values["--input"] = "seed.bin"
            args = minimum(command, values)
            refused(command, "join", *args, "--mode", "edit")
            self.data("collab", command, "join", *args)

    def test_packaged_agent_guides(self):
        skills = self.data("skills")["skills"]
        self.assertEqual([s["name"] for s in skills],
                         ["koffice-native", "koffice-collab", "koffice-formulas", "koffice-pdf"])
        self.assertEqual(skills, self.data("skills", "list", entry=DESKTOP)["skills"])
        self.assertEqual(Path(self.data("skills", "path")["path"]).resolve(), (BIN / "skills").resolve())
        for item in skills:
            name = item["name"]
            with self.subTest(name=name):
                manifest = self.data("skills", "manifest", name)
                folder = Path(self.data("skills", "path", name, entry=DESKTOP)["path"])
                self.assertEqual(folder.resolve(), (BIN / "skills" / name).resolve())
                self.assertEqual(Path(item["path"]), folder / "SKILL.md")
                content = (folder / "SKILL.md").read_bytes()
                text = content.decode("utf-8")
                self.assertEqual(manifest["contentSha256"], sha256(content).hexdigest())
                self.assertEqual(manifest["contentBytes"], len(content))
                self.assertTrue(item["description"])
                self.assertIn("description: " + item["description"] + "\n", text)
                self.assertEqual(self.data("skills", "get", name)["content"], text)
                expected = []
                for ref in sorted((folder / "references").glob("*.md")):
                    rel = ref.relative_to(folder).as_posix()
                    raw = ref.read_bytes()
                    expected.append({"name": rel, "bytes": len(raw), "sha256": sha256(raw).hexdigest()})
                    text += f"\n## {rel}\n\n" + raw.decode("utf-8")
                self.assertEqual(manifest["references"], expected)
                full = self.data("skills", "get", name, "--full", entry=DESKTOP)
                self.assertIs(full["full"], True)
                self.assertEqual(full["content"], text)
        for sub in ("get", "manifest", "path"):
            bad = self.call("skills", sub, "../koffice-native", "--json", invalid=True)
            self.assertEqual(json.loads(bad)["error"]["code"], "use.office.skill_not_found")
        for sub in ("get", "manifest"):
            bad = self.call("skills", sub, "--json", invalid=True)
            self.assertEqual(json.loads(bad)["error"]["code"], "use.cli.invalid_usage")
        self.assertEqual(list(self.root.iterdir()), [])

    def test_agent_guide_stays_available_without_companion_files(self):
        executable = self.root / ("独立 副本" + CLI[0].suffix)
        shutil.copy2(CLI[0], executable)
        entry = (executable,)
        name = "koffice-native"
        expected = self.data("skills", "get", name, "--full")
        self.assertIn("## references/worksheets.md", expected["content"])
        expected["path"] = None
        self.assertEqual(self.data("skills", "get", name, "--full", entry=entry), expected)
        self.assertEqual(list(self.root.iterdir()), [executable])
        # A stale reference file should invalidate the directory, even if SKILL.md matches.
        shutil.copytree(BIN / "skills", self.root / "skills")
        (self.root / "skills" / name / "references/worksheets.md").write_bytes(b"stale")
        self.assertEqual(self.data("skills", "get", name, "--full", entry=entry), expected)
        for args in ((), (name,)):
            result = self.call("skills", "path", *args, "--json", entry=entry, invalid=True)
            self.assertEqual(json.loads(result)["error"]["code"], "use.office.skills_missing")

    def test_direct_commands_and_desktop_options(self):
        self.assertEqual(self.data("schema", "get", entry=DESKTOP),
                         json.loads(self.call("--json", "schema", "get", entry=DESKTOP))["data"])
        self.assertEqual(self.data("--home", entry=DESKTOP)["view"], "home")
        version = self.data("--version", entry=DESKTOP)
        self.assertEqual(version["app"], "koffice")
        self.assertEqual(version["version"], self.data("version")["version"])
        self.assertEqual(version, self.data("version", entry=DESKTOP))
        for alias in ("--version", "-V"):
            self.assertEqual(json.loads(self.call(alias, entry=DESKTOP))["data"], version)
            self.assertEqual(json.loads(self.call("--json", alias, entry=DESKTOP))["data"], version)
        error = self.call("cli", "schema", "--json", entry=DESKTOP, invalid=True)
        self.assertEqual(json.loads(error)["error"]["code"], "use.cli.invalid_usage")

    def test_help_and_completion(self):
        self.assertIn("koffice [OPTIONS]", self.call("--help", entry=DESKTOP))
        self.assertIn("--formula", self.call("set", "--help", entry=DESKTOP))
        self.assertIn("sort", self.call("__complete", "so").splitlines())
        for shell in ("bash", "zsh", "fish"):
            self.assertIn("koffice-cli", self.call("completion", shell))
            script = self.call("completion", shell, entry=DESKTOP)
            self.assertIn("koffice", script)
            self.assertNotIn("koffice-cli", script)
        self.assertEqual(list(self.root.iterdir()), [])

    def test_raw_bom_and_large_part_export(self):
        self.data("create", "base.docx")
        part = "word/document.xml"
        namespace = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        doc = self.root / "原始 文档.docx"
        for codec, bom, label, large in (
                ("utf-8", codecs.BOM_UTF8, "utf8", False),
                ("utf-16-le", codecs.BOM_UTF16_LE, "utf16-little-endian", False),
                ("utf-16-be", codecs.BOM_UTF16_BE, "utf16-big-endian", False),
                ("utf-8", b"", "utf8", True)):
            with self.subTest(codec=codec, large=large):
                encoding = "UTF-8" if codec == "utf-8" else "UTF-16"
                text = "x" * (1024 * 1024) if large else "中文𠮷📑"
                xml = (f'<?xml version="1.0" encoding="{encoding}"?>\r\n'
                       f'<w:document xmlns:w="{namespace}"><w:body><w:p><w:r><w:t>{text}</w:t>'
                       '</w:r></w:p></w:body></w:document>')
                raw = bom + xml.encode(codec)
                with ZipFile(self.root / "base.docx") as source, ZipFile(doc, "w") as dest:
                    for name in source.namelist():
                        dest.writestr(name, raw if name == part else source.read(name))
                before = doc.read_bytes()
                metadata = dict(name="/" + part, byteLength=len(raw), sha256=sha256(raw).hexdigest(),
                                encoding=label, root=dict(namespace=namespace, localName="document"))
                args = ("raw", doc.name, "/" + part)
                if large:
                    error = json.loads(self.call(*args, "--json", invalid=True))["error"]
                    self.assertEqual(error["code"], "use.office.raw_output_too_large")
                else:
                    inline = self.data(*args)
                    self.assertEqual(inline["xml"], xml)
                    self.assertEqual(inline["part"], metadata)
                    self.assertIs(inline["exported"], False)
                output = "原件 大文件.xml" if large else f"原件 {codec}.xml"
                result = self.data(*args, "--output", output, entry=DESKTOP)
                self.assertEqual(result["operation"], "raw")
                self.assertIs(result["exported"], True)
                self.assertNotIn("xml", result)
                self.assertEqual(result["part"], metadata)
                self.assertEqual(result["outputPath"], output)
                self.assertEqual(result["revision"], dict(archiveBytes=len(before), sha256=sha256(before).hexdigest()))
                self.assertEqual((self.root / output).read_bytes(), raw)
                self.assertEqual(doc.read_bytes(), before)

    def test_number_format_and_fill(self):
        options = self.data("schema", "set", entry=DESKTOP)["commands"][0]["options"]
        self.assertTrue({"--number-format", "--fill"} <= {f["name"] for f in options})
        self.data("create", "格式.xlsx", entry=DESKTOP)
        path = "/Sheet1/A1"
        node = self.data("set", "格式.xlsx", path, "--number-format", "　date　", "--fill", "#abcdef",
                         "--number", "45678", entry=DESKTOP)["node"]
        self.assertEqual(node["format"]["numberFormat"], "yyyy-mm-dd")
        self.assertEqual(node["format"]["fill"], "ABCDEF")
        self.assertEqual(self.data("get", "格式.xlsx", path)["node"], node)
        before = (self.root / "格式.xlsx").read_bytes()
        for value in ("", "   ", "0]", "0;0;0;0;0", "件"*256):
            error = self.call("set", "格式.xlsx", path, "--number-format", value, "--json", invalid=True, entry=DESKTOP)
            self.assertEqual(json.loads(error)["error"]["code"], "use.office.number_format_invalid")
        self.assertEqual((self.root / "格式.xlsx").read_bytes(), before)

    def test_cell_alignment_schema_and_direct_readback(self):
        flags = {f["name"]: f for f in self.data("schema", "set", entry=DESKTOP)["commands"][0]["options"]}
        self.assertEqual(flags["--vertical-align"]["choices"], ["top", "center", "bottom", "justify", "distributed"])
        self.assertEqual(flags["--reading-order"]["choices"], ["context", "ltr", "rtl"])
        for flag in ("--wrap-text", "--shrink-to-fit"):
            self.assertEqual(flags[flag]["type"], "boolean")
        self.data("create", "book.xlsx", entry=DESKTOP)
        path = "/Sheet1/C4"
        node = self.data("set", "book.xlsx", path, "--boolean", "true", "--wrap-text", "false",
                         "--vertical-align", "top", entry=DESKTOP)["node"]
        self.assertEqual(node["format"]["valueType"], "Boolean")
        self.assertEqual(node["format"]["wrapText"], "false")
        self.assertEqual(self.data("get", "book.xlsx", path)["node"], node)
        before = (self.root / "book.xlsx").read_bytes()
        result = self.call("set", "book.xlsx", path, "--text-rotation", "181", "--json", entry=DESKTOP, invalid=True)
        self.assertEqual(json.loads(result)["error"]["code"], "use.office.text_rotation_invalid")
        self.assertEqual((self.root / "book.xlsx").read_bytes(), before)

    def test_run_format_schema_and_direct_readback(self):
        flags = {flag["name"]: flag for flag in self.data("schema", "set", entry=DESKTOP)["commands"][0]["options"]}
        for flag in ("--bold", "--italic", "--strikethrough", "--double-strikethrough"):
            self.assertEqual(flags[flag]["type"], "boolean")
        self.assertEqual(flags["--align"]["choices"], ["left", "center", "right", "justify"])
        self.assertEqual(flags["--underline"]["choices"], ["none", "single", "double"])
        self.data("create", "book.docx", entry=DESKTOP)
        self.data("add", "book.docx", "/body", "--type", "paragraph", "--text", "草稿", entry=DESKTOP)
        original = (self.root / "book.docx").read_bytes()
        path = "/body/p[1]/r[1]"
        result = self.data("set", "book.docx", path, "--bold=true", "--italic", "false",
                           "--underline", "single", "-o", "styled.docx", entry=DESKTOP)
        self.assertEqual(result["node"]["format"], dict(bold="true", italic="false", underline="single"))
        self.assertEqual(self.data("get", "styled.docx", path)["node"], result["node"])
        body = self.data("get", "styled.docx", "/body", "--depth", "2", entry=DESKTOP)["node"]
        self.assertEqual(body["children"][0]["children"], [result["node"]])
        self.assertEqual((self.root / "book.docx").read_bytes(), original)
        for args in [("--bold", "yes"), ("--underline", "true"), ("--italic", "true", "--italic", "false")]:
            error = self.call("set", "book.docx", path, *args, "--json", invalid=True, entry=DESKTOP)
            self.assertEqual(json.loads(error)["error"]["code"], "use.cli.invalid_usage")
            self.assertEqual((self.root / "book.docx").read_bytes(), original)

    def test_font_inputs_and_schema(self):
        flags = {f["name"]: f for f in self.data("schema", "set", entry=DESKTOP)["commands"][0]["options"]}
        self.assertEqual(flags["--script"]["choices"], ["baseline", "superscript", "subscript"])
        self.assertEqual(flags["--text-case"]["choices"], ["none", "small-caps", "all-caps"])
        self.assertIn("dark-gray", flags["--highlight"]["choices"])
        self.assertEqual(len(set(flags["--highlight"]["choices"])), 17)
        self.data("create", "font.docx", entry=DESKTOP)
        self.data("add", "font.docx", "/body", "--type", "paragraph", "--text", "Test", entry=DESKTOP)
        path = "/body/p[1]/r[1]"
        before = (self.root / "font.docx").read_bytes()
        for key, value, code in [
            ("--font-size", "12.01", "use.office.font_size_unsupported"),
            ("--font-size", "400.50", "use.cli.invalid_usage"),
            ("--font-family", "字" * 86, "use.office.font_family_invalid"),
            ("--font-family", "", "use.office.font_family_invalid"),
            ("--language", "", "use.office.language_invalid"),
            ("--language", "中文", "use.office.language_invalid"),
            ("--text-color", "AA00GG", "use.cli.invalid_usage"),
            ("--highlight", "orange", "use.cli.invalid_usage"),
        ]:
            with self.subTest(key=key, value=value):
                out = self.call("set", "font.docx", path, key, value, "--json", "-o", "new.docx",
                                entry=DESKTOP, invalid=True)
                self.assertEqual(json.loads(out)["error"]["code"], code)
                self.assertFalse((self.root / "new.docx").exists())
                self.assertEqual((self.root / "font.docx").read_bytes(), before)
        row = self.data("set", "font.docx", path, "--font-family", "字" * 85, "--font-size=400pt",
                        "--text-color", "aB3456", "--script", "subscript", "--language", "zh-Hans-CN",
                        "--text-case", "all-caps", "--highlight", "Dark_Blue", entry=DESKTOP)
        fmt = row["node"]["format"]
        self.assertEqual(fmt["font"], "字" * 85)
        self.assertEqual((fmt["size"], fmt["color"], fmt["highlight"]), ("400pt", "AB3456", "dark-blue"))
        self.assertEqual((fmt["language"], fmt["script"], fmt["textCase"]), ("zh-Hans-CN", "subscript", "all-caps"))
        self.assertEqual(self.data("get", "font.docx", path)["node"], row["node"])

    def test_placement_errors_do_not_write(self):
        self.data("create", "draft.docx", entry=DESKTOP)
        self.data("add", "draft.docx", "/body", "--type", "paragraph", "--text", "正文", entry=DESKTOP)
        original = (self.root / "draft.docx").read_bytes()
        for cmd in ("move", "copy"):
            opts = self.data("schema", cmd, entry=DESKTOP)["commands"][0]["options"]
            self.assertTrue({"--before", "--after", "--to", "--index"} <= {opt["name"] for opt in opts})
            for args, code in [
                (["--index", "2"], "use.office.position_invalid"),
                (["--index", "-1"], "use.cli.invalid_usage"),
                (["--before", "/body/p[2]"], "use.office.node_not_found"),
                (["--after", "/body/p[1]", "--before", "/body/p[1]"], "use.cli.invalid_usage"),
                (["--to", "/body/p[1]"], "use.office.mutation_parent_unsupported"),
            ]:
                with self.subTest(cmd=cmd, args=args):
                    out = self.call(cmd, "draft.docx", "/body/p[1]", *args, "-o", "copy.docx",
                                    "--json", entry=DESKTOP, invalid=True)
                    self.assertEqual(json.loads(out)["error"]["code"], code)
                    self.assertFalse((self.root / "copy.docx").exists())
                    self.assertEqual((self.root / "draft.docx").read_bytes(), original)

    def test_literals_and_copy(self):
        self.call("create", "--json", "--", "--表 格.xlsx", entry=DESKTOP)
        original = (self.root / "--表 格.xlsx").read_bytes()
        self.data("native", "set", "./--表 格.xlsx", "/Sheet1/A1", "--text=--output", "-o", "copy.xlsx")
        self.assertEqual(self.data("get", "copy.xlsx", "/Sheet1/A1", entry=DESKTOP)["node"]["text"], "--output")
        self.assertEqual((self.root / "--表 格.xlsx").read_bytes(), original)

    @unittest.skipUnless(os.name == "posix", "local provider requires POSIX file permissions")
    def test_desktop_installed_provider_runs_standalone(self):
        info = self.data("compat", "install", entry=DESKTOP)
        provider = self.root / ".koffice-compat" / info["version"] / "koffice-cli"
        self.assertEqual(self.data("schema", "get", entry=(provider,)), self.data("schema", "get"))

    def test_invalid_options_fail_before_write(self):
        for args in [("create", "a.xlsx", "--header"), ("schema", "collab", "missing"),
                     ("create", "a.xlsx", "--force", "--force"),
                     ("encrypt", "a.xlsx", "--password=demo-secret", "--password=demo-secret")]:
            with self.subTest(cmd=args[0]):
                out = self.call(*args, "--json", invalid=True)
                self.assertNotIn("demo-secret", out)
                self.assertEqual(json.loads(out)["error"]["code"], "use.cli.invalid_usage")
        self.assertEqual(list(self.root.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
