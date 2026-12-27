"""The contract tests work with only the pinned catalog, without an Aster checkout."""
from collections import Counter
from copy import deepcopy
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import aster_supplement as catalog


class Supplement(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.data = catalog.load(catalog.ROOT)

    def test_reviewed_counts_and_sources(self):
        files, cases, rejected = (self.data[key] for key in ("files", "cases", "excluded"))
        self.assertEqual(Counter(row["suite"] for row in files.values()), dict(
            office=30, workbench=42, rust=155, studio=85, acl=4, desktop=5, work=5))
        self.assertEqual(len(cases), 1728)
        self.assertEqual(len(rejected), 209)
        self.assertEqual(catalog.summary(self.data)["by_suite"], dict(
            office=143, workbench=102, rust=697, studio=755, acl=13, desktop=18))
        self.assertFalse(cases.keys() & rejected.keys())
        self.assertEqual(catalog.render(self.data).encode(), (catalog.ROOT / catalog.CATALOG).read_bytes())
        for path, row in files.items():
            if "same_as" in row:
                self.assertEqual(row["sha256"], files[row["same_as"]]["sha256"])
            else:
                self.assertTrue(any(r["source"] == path for r in (*cases.values(), *rejected.values())))
        for row in rejected.values():
            self.assertTrue(self.data["reasons"][row["reason"]])

    def test_nonempty_methods_without_claiming_success(self):
        parents = catalog.required(self.data)
        self.assertEqual(len(parents), 18)
        known = json.loads((catalog.ROOT / "verification/ga/requirements.json").read_bytes())
        self.assertTrue(set(parents) <= {f"{prefix}.{name}" for prefix in ("wps", "sdk")
                                         for name in known[prefix]})
        self.assertEqual(sorted(x for cases in parents.values() for x in cases), sorted(self.data["cases"]))
        for req, ids in parents.items():
            for item in ids:
                row = self.data["cases"][item]
                self.assertNotIn("passed", row)
                self.assertGreater(row["line"], 0)
                profile = self.data["profiles"][row["profile"]]
                self.assertEqual(profile["requirement"], req)
                self.assertTrue(profile["method"] and profile["oracle"])

    def test_cartesian_and_mixed_host_cases(self):
        cases, excluded = self.data["cases"], self.data["excluded"]
        observed = {tuple(v["variant"]) for key, v in cases.items()
                    if key.startswith("office.document-revision-tracking.220.")}
        self.assertEqual(observed, {(i, j) for i in (1, 2) for j in range(1, 9)})
        self.assertEqual(cases["workbench.contract-review-composer.158"]["profile"], "revision")
        self.assertEqual(excluded["workbench.contract-review-composer.60"]["reason"], "chat")
        self.assertIn("studio.documentPreview.69.33", cases)
        self.assertIn("studio.documentPreview.69.34", excluded)
        self.assertIn("workbench.task-rename.55.2.2", excluded)
        self.assertIn("acl.review.345", cases)
        self.assertNotIn("acl.no-window.3", cases)

    def test_unreviewed_inputs(self):
        with self.assertRaises(ValueError):
            catalog.classify(catalog.OFFICE, "unscoped")
        for text in ("it.each(values)('a', handler)", "test(`variant ${kind}`, handler)"):
            with self.assertRaisesRegex(ValueError, "dynamic case"):
                list(catalog.declarations("office", "extra.test.ts", "desktop", text))
        bad = deepcopy(self.data)
        bad["cases"].pop("office.document-revision-tracking.220.2.8")
        with patch.object(catalog, "generate", return_value=bad):
            with self.assertRaisesRegex(ValueError, "unreviewed source"):
                catalog.check_reference()

    def test_deleted_reclassified_duplicate_or_linked_catalog(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / catalog.CATALOG
            path.parent.mkdir(parents=True)
            with self.assertRaises(ValueError):
                catalog.load(tmp)
            for group in ("files", "cases", "excluded", "profiles"):
                data = deepcopy(self.data)
                data[group].popitem()
                path.write_text(catalog.render(data), encoding="utf8")
                with self.assertRaises(ValueError):
                    catalog.load(tmp)
            path.write_text('{"cases":{}, "cases":{}}')
            with self.assertRaisesRegex(ValueError, "duplicate"):
                catalog.load(tmp)
            path.unlink()
            path.symlink_to(catalog.ROOT / catalog.CATALOG)
            with self.assertRaises(ValueError):
                catalog.load(tmp)


if __name__ == "__main__":
    unittest.main()
