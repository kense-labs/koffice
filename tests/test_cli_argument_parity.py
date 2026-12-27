"""Compare the built KOffice argument surface with Aster's source-only inventory.

Only KOffice runs. Command aliases are resolved with help, so no document,
replica, network or stdio command needs to execute.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
CLI = Path(os.environ.get("KOFFICE_CLI", ROOT / "target/bin/koffice-cli")).resolve()
sys.path.insert(0, str(ROOT / "scripts"))
import aster_cli_contract as contract


# kcli exposes help as an action on the current catalog or command group.
HELP_SCOPES = {"help": (), "native help": (), "collab help": ("collab",), "skills help": ("skills",)}


class ArgumentParityTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.inventory = contract.inventory()

    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.root = Path(home.name)
        self.env = dict(PATH=os.pathsep.join(("/usr/bin", "/bin")), HOME=home.name, TMPDIR=home.name,
                        TEMP=home.name, TMP=home.name, USERPROFILE=home.name)
        self.schema = self.data("schema")
        self.assertEqual(self.schema["kcliApiVersion"], 1)
        self.commands = {cmd["name"]: cmd for cmd in self.schema["commands"]}
        self.assertEqual(len(self.commands), len(self.schema["commands"]), "duplicate command name")

    def call(self, *args):
        p = subprocess.run([CLI, *args], cwd=self.root, env=self.env,
                           input=b"", capture_output=True, timeout=15)
        self.assertEqual(p.returncode, 0, (args, p.stderr[:300], p.stdout[:300]))
        return p.stdout.decode("utf-8")

    def data(self, *args):
        reply = json.loads(self.call(*args, "--json"))
        self.assertEqual(reply["schemaVersion"], 1)
        self.assertIs(reply["ok"], True)
        return reply["data"]

    def test_commands_and_option_arity(self):
        self.assertEqual(self.inventory["unknown"], [])
        for name, expected in self.inventory["commands"].items():
            if name in HELP_SCOPES:
                continue
            with self.subTest(command=name):
                self.assertIn(name, self.commands)
                command = self.commands[name]
                self.assertNotEqual(command["effect"], "group")
                types = {}
                for option in command["options"]:
                    for spelling in ("name", "alias", "short"):
                        if spelling in option:
                            flag = option[spelling]
                            self.assertNotIn(flag, types, f"ambiguous spelling {flag}")
                            types[flag] = option["type"]
                self.assertLessEqual(set(expected["switches"]), set(expected["options"]))
                for flag in expected["options"]:
                    with self.subTest(option=flag):
                        self.assertIn(flag, types)
                        if flag in expected["switches"]:
                            self.assertEqual(types[flag], "switch")
                        else:
                            self.assertIn(types[flag], {"string", "integer", "boolean"})

    def test_help_actions_and_group_shorthands(self):
        for name, group in HELP_SCOPES.items():
            expected = self.inventory["commands"][name]
            self.assertEqual(expected["options"], ["--json"])
            self.assertEqual(expected["switches"], ["--json"])
            scope = self.schema
            if group:
                prefix = group[0]
                scope = self.data("schema", *group)
                self.assertEqual(scope["commands"], [
                    command for key, command in self.commands.items()
                    if key == prefix or key.startswith(prefix + " ")
                ])
                self.assertEqual(self.commands[prefix]["effect"], "group")
            for spelling in [name, *expected["aliases"]]:
                with self.subTest(command=name, spelling=spelling):
                    self.assertEqual(self.data(*spelling.split()), scope)

    def test_plain_help_actions(self):
        for name, group in HELP_SCOPES.items():
            with self.subTest(command=name):
                actual = self.call(*name.split())
                self.assertEqual(actual, self.call(*group, "--help"))
                self.assertIn("Usage:", actual)
                self.assertIn("Commands:", actual)

    def test_command_aliases(self):
        for name, expected in self.inventory["commands"].items():
            if name in HELP_SCOPES:
                continue
            for alias in expected["aliases"]:
                with self.subTest(command=name, alias=alias):
                    if name == "version" or alias == "skills":
                        # The bare skills group lists packaged guides. Version
                        # switches are actions, not subcommands accepting help.
                        self.assertEqual(self.data(*alias.split()), self.data(*name.split()))
                    else:
                        resolved = self.data(*alias.split(), "--help")
                        self.assertEqual(resolved["commands"], [self.commands[name]])


if __name__ == "__main__":
    unittest.main()
