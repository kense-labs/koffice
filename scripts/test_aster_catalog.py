"""Offline checks for the fixed ID catalog. Use aster_catalog.py for a live comparison."""
from copy import deepcopy
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import aster_catalog as catalog


class CatalogTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.data = catalog.load(catalog.ROOT)

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.path = self.root / catalog.CATALOG
        self.path.parent.mkdir(parents=True)

    def test_all_original_ids_without_acl_text(self):
        self.assertEqual(catalog.summary(self.data), dict(sha256=catalog.DIGEST, scenarios=278,
                         steps=4757, assertions=867, commands=54, commandOptions=400, extensions=13, templates=18))
        scenarios = self.data["scenarios"]
        for key, row in scenarios.items():
            self.assertEqual(set(row), {"steps", "assertions"})
            self.assertEqual(len(row["steps"]), len(set(row["steps"])))
            self.assertEqual(row["assertions"], [s for s in row["steps"] if s in row["assertions"]])
            for name in row["steps"]:
                self.assertRegex(name, r"^[A-Za-z0-9_.-]+$")
            if key.startswith("scenario.markdown-matrix."):
                self.assertEqual(row["steps"], [f"step-{i+1}" for i in range(len(row["steps"]))])
        self.assertEqual(scenarios["scenario.markdown-matrix.visual-bold-button"]["assertions"],
                         ["step-4", "step-8"])
        self.assertIn("file-two", scenarios["scenario.studio-host.word-tracking-off-and-real-file-reopen"]["assertions"])
        self.assertIn("--actor-id", self.data["commands"]["collab join"])
        self.assertIn("--header", self.data["commands"]["sort"])
        self.assertEqual(self.data["commands"]["mcp"], [])

    def test_isolated_copy_has_no_reference_or_repository_dependency(self):
        script = self.root / "scripts/aster_catalog.py"
        script.parent.mkdir()
        shutil.copyfile(catalog.__file__, script)
        self.path.write_text(json.dumps(dict(reversed(list(self.data.items())))), encoding="utf-8")
        raw = subprocess.check_output([sys.executable, "-ISB", script, "--offline"], cwd=self.root, timeout=15)
        self.assertEqual(json.loads(raw), catalog.summary(self.data))

    def test_changed_ids_order_options_and_file_types_are_rejected(self):
        for group in ("steps", "assertions", "commands", "extensions", "templates"):
            changed = deepcopy(self.data)
            if group == "steps":
                changed["scenarios"]["scenario.markdown-matrix.visual-bold-button"]["steps"].reverse()
            elif group == "assertions":
                changed["scenarios"]["scenario.markdown-matrix.visual-bold-button"]["assertions"].pop()
            elif group == "commands":
                changed[group]["sort"].remove("--header")
            else:
                changed[group].pop(next(iter(changed[group])))
            self.path.write_text(json.dumps(changed), encoding="utf-8")
            with self.subTest(group=group), self.assertRaises(ValueError):
                catalog.load(self.root)

    def test_missing_duplicate_and_symlinked_catalog_rejected(self):
        with self.assertRaises(ValueError):
            catalog.load(self.root)
        repeated = json.dumps(self.data).replace('"mcp": []', '"mcp": [], "mcp": []', 1)
        self.assertEqual(json.loads(repeated), self.data)
        self.path.write_text(repeated, encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "duplicate"):
            catalog.load(self.root)
        self.path.unlink()
        self.path.symlink_to(catalog.ROOT / catalog.CATALOG)
        with self.assertRaises(ValueError):
            catalog.load(self.root)

    def test_reference_drift_rejected(self):
        with patch.object(catalog, "generate", return_value=deepcopy(self.data)) as generate:
            self.assertEqual(catalog.check_reference(), self.data)
            generate.return_value["commands"]["mcp"].append("--unknown")
            with self.assertRaisesRegex(ValueError, "functional IDs"):
                catalog.check_reference()


if __name__ == "__main__":
    unittest.main()
