"""Check koffice direct launch discovery and the file-command boundary."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import unittest


class DesktopDiscovery(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory(prefix="KOffice 发现 ")
        self.addCleanup(root.cleanup)
        self.work = Path(root.name)

    def call(self, *args, binary=None, status=0):
        p = subprocess.run([binary or APP, *args], cwd=self.work, capture_output=True,
                           timeout=30, encoding="utf-8", input="")
        self.assertEqual(p.returncode, status, (args, p.stdout[:160], p.stderr[:160]))
        self.assertFalse(p.stderr)
        return p.stdout

    def data(self, *args, binary=None):
        result = json.loads(self.call(*args, "--json", binary=binary))
        self.assertTrue(result["ok"])
        self.assertEqual(result["schemaVersion"], 1)
        return result["data"]

    def complete(self, *words, binary=None):
        return self.call("__complete", *words, binary=binary).split()

    def test_one_desktop_definition_without_an_extra_command(self):
        schema = self.data("schema")
        self.assertEqual(schema, self.data("schema", binary=CLI))
        self.assertFalse({"cli", "desktop"} & {c["name"] for c in schema["commands"]})
        desktop = schema["desktop"]
        self.assertEqual(desktop["program"], "koffice")
        self.assertTrue(desktop["scriptSchema"]["items"]["oneOf"])
        self.assertEqual(json.loads(self.call("schema", "desktop")), desktop)
        for args in [("schema", "desktop"), ("help", "desktop"), ("--help", "desktop"),
                     ("--open", "missing.md", "--help"), ("--library", "-h")]:
            self.assertEqual(self.data(*args), desktop)
        self.assertEqual(self.data("schema", "desktop", binary=CLI), desktop)
        topic = self.call("help", "desktop")
        self.assertIn(topic.strip(), self.call("--help"))
        self.assertEqual(topic, self.call("--open", "missing.md", "--help"))
        self.assertIn("--create-template <ID> <NEW_FILE>", topic)
        self.assertIn("koffice schema desktop --json", topic)
        self.assertNotIn("--open ", self.call("--help", binary=CLI))
        self.assertNotIn("--script ", self.call("get", "--help"))
        for flag in desktop["options"]:
            self.assertIn(flag["name"], topic)
        self.assertFalse(list(self.work.iterdir()))

    def test_completion_respects_command_scope(self):
        desktop = self.data("schema", "desktop")
        candidates = self.complete("--")
        self.assertEqual(len(candidates), len(set(candidates)))
        self.assertEqual(set(candidates), {f["name"] for f in desktop["options"]} | {"--help", "--version"})
        self.assertEqual(self.complete("--open", "x.md", "--sc"), ["--script"])
        self.assertEqual(self.complete("--json", "--op"), ["--open"])
        self.assertEqual(self.complete("--theme=d"), ["--theme=dark"])
        self.assertEqual(self.complete("--surface", "p"), ["presentation", "pdf"])
        self.assertNotIn("--open", self.complete("get", "--"))
        self.assertNotIn("--open", self.complete("--", binary=CLI))
        self.assertIn("--depth", self.complete("get", "--"))
        self.assertNotIn("desktop", self.complete("de"))
        for topic in ("help", "schema"):
            self.assertIn("desktop", self.complete(topic, "de"))
            self.assertIn("mutate", self.complete(topic, "collab", "mu"))
        self.assertFalse(list(self.work.iterdir()))

    def test_help_has_no_effects_and_data_values_are_literal(self):
        target = self.work / "notes.md"
        target.write_bytes(b"# Start\n")
        source = self.work / "--help"
        source.write_bytes(b"[]")
        self.assertEqual(self.data("--open", target, "--script=--help")["eventsProcessed"], 0)
        self.call("--open", target, "--script", "missing.json", "--output-state", "state.json", "--help")
        self.call("--create-template", "blank-markdown", "new.md", "-h")
        self.assertEqual(set(self.work.iterdir()), {source, target})
        self.assertEqual(target.read_bytes(), b"# Start\n")
        self.data("create", "test.docx")
        self.data("add", "test.docx", "/body", "--type", "paragraph", "--text=--help")
        self.assertEqual(self.data("get", "test.docx", "/body/p[1]")["node"]["text"], "--help")
        for args, status in [(("desktop",), 1), (("cli",), 1), (("schema", "desktop", "extra"), 1),
                             (("--open",), 2), (("--open", target, "--typo", "--help"), 2)]:
            result = json.loads(self.call(*args, "--json", status=status))
            self.assertEqual(result["error"]["code"], "use.cli.invalid_usage")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--cli", type=Path, required=True)
    args = parser.parse_args()
    APP = args.app.resolve(strict=True)
    CLI = args.cli.resolve(strict=True)
    unittest.main(argv=["test_desktop_discovery"])
