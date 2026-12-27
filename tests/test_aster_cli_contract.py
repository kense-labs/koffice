"""Regression checks for source-only discovery. Never spawn a baseline process."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import aster_cli_contract as contract
import test_aster_cli_native as native


class AsterContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with patch("subprocess.Popen", side_effect=AssertionError("inventory must not start a process")):
            cls.data = contract.inventory()
        cls.commands = cls.data["commands"]

    def test_actual_sources_and_tests(self):
        data = self.data
        self.assertEqual(data, json.loads(json.dumps(data)))
        self.assertEqual(data, contract.inventory())
        frozen = json.loads((ROOT / "verification/baseline/office.json").read_text())
        native = {n for n, r in self.commands.items() if r["family"] == "native"}
        self.assertEqual(native, set(frozen["commands"]))
        self.assertEqual(data["summary"]["nativeCommands"], 29)
        self.assertEqual(data["summary"]["collaborationCommands"], 15)
        self.assertEqual(data["summary"]["skillsCommands"], 4)
        self.assertEqual(data["summary"]["testFiles"], 50)
        self.assertEqual(data["summary"]["rustTests"], 106)
        self.assertEqual(set(data["testFiles"]), {p.name for p in (contract.CLI / "tests").glob("*.rs")})
        self.assertFalse(data["testFiles"]["office_skill_locate.rs"]["calls"])
        self.assertIn("office_watch.rs", self.commands["watch"]["testFiles"])
        self.assertIn("office_collaboration_cli.rs", self.commands["collab watch"]["testFiles"])
        self.assertIn("office_data_validation_mcp.rs", self.commands["mcp"]["testFiles"])
        self.assertNotIn("office_data_validation_mcp.rs", self.commands["add"]["testFiles"])

    def test_aliases_options_and_handlers(self):
        rows = self.commands
        self.assertIn("collaboration synchronize", rows["collab diff"]["aliases"])
        self.assertIn("collab project", rows["collab read"]["aliases"])
        self.assertIn("native add-part", rows["add-part"]["aliases"])
        self.assertIn("-V", rows["version"]["aliases"])
        self.assertIn("--input", rows["collab join"]["options"])
        self.assertNotIn("--input", rows["collab create"]["options"])
        self.assertIn("--include-updates", rows["collab watch"]["switches"])
        self.assertNotIn("--include-updates", rows["watch"]["options"])
        self.assertIn("--actor-avatar-url", rows["collab session"]["options"])
        self.assertIn("--border-diagonal-color", rows["set"]["options"])
        self.assertNotIn("--border-diagonal-color", rows["add"]["options"])
        self.assertIn("--sqref", rows["add"]["options"])
        self.assertIn("--full", rows["skills get"]["switches"])
        self.assertIn("--header", rows["import"]["switches"])
        self.assertNotIn("--header", rows["sort"]["switches"])
        self.assertIn("--regex", rows["find"]["switches"])
        self.assertTrue(rows["create"]["acceptsEndOfOptions"])
        self.assertIn("screenshot", rows["view"]["usage"][0])

    def test_static_inventory_never_asserts_compatibility(self):
        for row in self.commands.values():
            self.assertIn(row["status"], ("unverified", "partial"))
            self.assertEqual(set(row["options"]) - set(row["independentSamples"]),
                             set(row["optionsWithoutIndependentOracle"]))
        self.assertEqual(self.commands["set"]["status"], "partial")
        for cmd, flags in (("dump", {"--json", "--output"}),
                           ("add-part", {"--json", "--output", "--type"}),
                           ("batch", {"--json", "--output", "--input"})):
            sources = self.commands[cmd]["sampleSources"]
            native = [r for r in sources if r["file"] == "scripts/test_aster_cli_native.py"]
            self.assertEqual(len(native), 1)
            self.assertEqual(set(native[0]["options"]), flags)
            self.assertEqual(native[0]["key"], "cli." + cmd)
        self.assertEqual(set(self.commands["raw"]["independentSamples"]), {"--json", "--output"})
        self.assertEqual(self.commands["raw"]["optionsWithoutIndependentOracle"], [])
        self.assertIn("--occurrence", self.commands["set"]["independentSamples"])
        self.assertIn("--font-family", self.commands["set"]["independentSamples"])
        self.assertIn("--align", self.commands["set"]["independentSamples"])
        self.assertIn("--vertical-align", self.commands["set"]["independentSamples"])
        self.assertIn("--border-all", self.commands["set"]["independentSamples"])
        self.assertIn("--merge-cells", self.commands["set"]["independentSamples"])
        for command in ("add", "set"):
            self.assertIn("--validation-type", self.commands[command]["independentSamples"])
            self.assertIn("--cf-type", self.commands[command]["independentSamples"])
            self.assertIn("--threshold", self.commands[command]["independentSamples"])
            self.assertIn("--sqref", self.commands[command]["independentSamples"])
            self.assertIn("--formula2", self.commands[command]["independentSamples"])
        self.assertEqual(self.commands["watch"]["status"], "partial")
        self.assertEqual(self.commands["collab watch"]["status"], "partial")
        self.assertEqual(self.data["unknown"], [])
        self.assertEqual(self.data["summary"]["unknown"], len(self.data["unknown"]))

    def test_paired_flags_require_their_own_registered_probe(self):
        def covered(test, key):
            rows = {k: dict(options=v["options"]) for k, v in self.commands.items()}
            contract.attach_samples(rows, dict(partial_tests={test: [key]}, bindings={}))
            return {k: set(v["sampleSources"][0]["options"]) for k, v in rows.items()
                    if v.get("sampleSources")}

        preview = "scripts/test_aster_preview_contract.py"
        self.assertEqual(covered(preview, "cli.watch"),
                         {"watch": {"--json", "--timeout-ms", "--poll-ms", "--port"}})
        self.assertEqual(covered(preview, "wps.automation"), {})
        replica = covered("scripts/test_aster_replica.py", "wps.collaboration")
        self.assertEqual(replica["collab find"], {"--json", "--find", "--limit"})
        self.assertNotIn("--if-state-vector-input", replica["collab apply"])
        self.assertNotIn("collab session", replica)
        self.assertNotIn("collab watch", replica)
        self.assertEqual(covered("scripts/test_aster_collab_watch.py", "wps.collaboration"),
                         {"collab watch": {"--json", "--after-sequence", "--include-updates",
                                           "--max-events", "--poll-ms", "--timeout-ms"}})
        self.assertEqual(covered("scripts/test_aster_skill_assets.py", "wps.automation")["skills get"],
                         {"--json", "--full"})

    def test_dynamic_option_provenance(self):
        files = self.data["testFiles"]
        tables = {file: c for file, suite in files.items() for c in suite["calls"] if "expanded" in c}
        self.assertEqual(len(tables), 4)
        view = tables["office_annotated_cli.rs"]
        self.assertEqual(view["command"], "view")
        self.assertEqual(view["expanded"]["variants"], [
            ["--limit", "0", "--json"], ["--limit", "1001", "--json"],
            ["--output", "annotated.txt", "--json"], ["--type", "content", "--json"],
            ["--timeout-ms", "1000", "--json"]])
        rules = tables["office_conditional_formatting_cli.rs"]
        self.assertEqual(rules["command"], "add")
        self.assertEqual(rules["expanded"]["variants"][2].count("--threshold"), 3)
        self.assertIn("--min-color", rules["options"])
        self.assertEqual(tables["office_spreadsheet_formula_cli.rs"]["expanded"]["variants"],
                         [["--number"], ["--formula"], ["--formula"]])
        sort = tables["office_spreadsheet_sort_cli.rs"]
        self.assertEqual(sort["command"], "set")
        self.assertEqual(sort["expanded"]["variants"], [["--text"], ["--number"], ["--number"]])
        self.assertNotIn("--number", self.commands["sort"]["testOptions"])

    def test_binding_preserves_reviewed_samples_only(self):
        for key, script in (("cli.find", "scripts/enterprise_cli.py"), ("cli.import", contract.SHEET_TEST),
                            ("cli.set", contract.NATIVE_TEST), ("wps.collaboration", contract.NATIVE_TEST)):
            with self.subTest(key=key):
                def index(coverage):
                    rows = {k: dict(options=row["options"]) for k, row in self.commands.items()}
                    contract.attach_samples(rows, coverage)
                    return {k: (r["sampleSources"][0]["options"], r["sampleSources"][0]["assignment"])
                            for k, r in rows.items() if "sampleSources" in r}
                partial = index(dict(partial_tests={script: [key]}, bindings={}))
                binding = dict(test=script, assertions=[dict(name="effect", expected=dict(cell="A1"))])
                promoted = index(dict(partial_tests={}, bindings={key: binding}))
                self.assertTrue(partial)
                self.assertEqual(promoted, {k: (opts, "binding") for k, (opts, _) in partial.items()})
                self.assertEqual(index(dict(partial_tests={}, bindings={key: dict(binding, test="scripts/other.py")})), {})
                self.assertEqual(index(dict(partial_tests={}, bindings={key: dict(binding, assertions=[])})), {})

    def test_overlapping_sources_are_deduplicated(self):
        keys = ["wps.collaboration" if k.startswith("collab ") else "cli." + k for k in native.SAMPLE_OPTIONS]
        mapping = {"partial_tests": {contract.NATIVE_TEST: keys, "scripts/enterprise_cli.py": ["cli.set"]},
                   "bindings": {}}
        rows = {k: dict(options=row["options"]) for k, row in self.commands.items()}
        contract.attach_samples(rows, mapping)
        self.assertEqual(set(native.SAMPLE_OPTIONS), {k for k, r in rows.items() if "sampleSources" in r})
        samples = {flag for s in rows["set"]["sampleSources"] for flag in s["options"]}
        self.assertEqual(samples, {"--json", "--regex", "--x-emu", "--y-emu", "--author", "--initials",
                                   "--width-emu", "--text", "--number", "--formula", "--find", "--replace",
                                   "--occurrence", "--output", "--bold", "--italic", "--underline",
                                   "--strikethrough", "--double-strikethrough", "--font-family", "--font-size",
                                   "--text-color", "--highlight", "--language", "--script", "--text-case", "--align",
                                   "--wrap-text", "--shrink-to-fit", "--reading-order", "--vertical-align",
                                   "--indent", "--text-rotation", "--number-format", "--fill",
                                   "--border", "--border-all", "--border-color", "--border-left",
                                   "--border-right", "--border-top", "--border-bottom", "--border-diagonal",
                                   "--border-left-color", "--border-right-color", "--border-top-color", "--border-bottom-color",
                                   "--border-diagonal-color", "--border-diagonal-up", "--border-diagonal-down", "--merge-cells",
                                   "--alignment", "--lang", "--fill-color", "--numfmt",
                                   "--rotation", "--wrap", "--valign", "--cell-direction", "--range",
                                   "--sqref", "--validation-type", "--operator", "--formula1", "--formula2",
                                   "--allow-blank", "--show-input", "--show-error", "--in-cell-dropdown",
                                   "--prompt-title", "--prompt", "--error-title", "--error-message", "--error-style",
                                   "--rule-type", "--cf-type", "--stop-if-true", "--rank", "--percent", "--bottom",
                                   "--above", "--above-average", "--std-dev", "--standard-deviations", "--equal-average",
                                   "--period", "--color", "--bar-color", "--min", "--max", "--min-length", "--max-length",
                                   "--midpoint", "--mid-point", "--min-color", "--mid-color", "--max-color", "--show-value",
                                   "--icon-set", "--icons", "--reverse", "--threshold",
                                   "--name", "--ref", "--comment", "--volatile", "--refers-to", "--scope",
                                   "--url", "--link", "--href", "--display", "--tooltip", "--location",
                                   "--display-name", "--table-column", "--style", "--table-style", "--header-row",
                                   "--totals-row", "--show-first-column", "--show-last-column", "--show-column-stripes",
                                   "--show-row-stripes", "--filter", "--clear-filters"})
        self.assertNotIn("--position", rows["copy-sheet"]["sampleSources"][0]["options"])

    def test_native_probe_rejects_hidden_writes_and_identical_arms(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            binary = root / "fake"
            binary.write_bytes(b"placeholder")
            with self.assertRaisesRegex(ValueError, "distinct binaries"):
                native.exercise(binary, binary)
            def fake_process(*args, **kwargs):
                (root / "secret-write").write_bytes(b"x")
                return subprocess.CompletedProcess(args, 0, b'{"schemaVersion":1,"ok":true,"data":{}}')
            with patch("subprocess.run", side_effect=fake_process), self.assertRaisesRegex(ValueError, "writes"):
                native.Probe(binary, root).run("view", "doc.docx", "text")

    def test_sheet_samples_distinguish_switch_and_argument(self):
        for name in ("sort", "import"):
            row = self.commands[name]
            self.assertEqual(row["status"], "partial")
            self.assertIn("--header", row["independentSamples"])
            self.assertNotIn("--header", row["optionArityConflicts"])
        self.assertIn("--stdin", self.commands["import"]["independentSamples"])
        self.assertIn("--case-sensitive", self.commands["sort"]["independentSamples"])
        self.assertEqual(self.commands["sort"]["optionsWithoutIndependentOracle"], [])
        self.assertEqual(self.commands["sort"]["optionArityConflicts"], [])

    def test_dynamic_argv_and_raw_literals(self):
        with tempfile.TemporaryDirectory() as temp:
            test = Path(temp) / "mixed.rs"
            test.write_text('''#[test]
fn mixed() {
    run(&["set", file, "/body/p[1]", "--text", r#"] \\"--trap\\""#, "--json"]);
    command.extend(args);
    run(&["collaboration", "project", store, "--json"]);
}''')
            unknown = []
            records = {n: dict(testFiles=[], testOptions=[]) for n in ("set", "collab read")}
            info = contract.test_index(test, records, {"set": "set", "collaboration project": "collab read"}, unknown)
            self.assertEqual([c["command"] for c in info["calls"]], ["set", "collab read"])
            self.assertEqual(records["set"]["testOptions"], ["--json", "--text"])
            self.assertTrue(any(row["reason"] == "dynamic-argv" for row in unknown))


if __name__ == "__main__":
    unittest.main()
