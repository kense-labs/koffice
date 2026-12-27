"""Controls for the replacement decision. No signed evidence or products are generated."""
import copy
from pathlib import Path
import unittest
from unittest.mock import patch

import gate_aster as a
import gate_ga as ga


class ReplacementChecks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        rows = ga.inventory(ga.ROOT)
        cls.data = dict(matrix=[dict(r, missing=r["required"].copy()) for r in rows.values()], ok=False)
        cls.lock = ga.parse(a.baseline.LOCK.read_bytes())

    def test_every_requirement_once(self):
        groups = a.group_rows(self.data)
        self.assertEqual({k: len(rows) for k, rows in groups.items()},
                         dict(editors=291, files=2, cli=30, mcp=23, sdk=10, collab=1, enterprise=8))
        self.assertEqual(sum(len(r["missing"]) for rows in groups.values() for r in rows), 1079)
        self.assertEqual(sum(r["id"].startswith("scenario.") for r in groups["editors"]), 278)

    def test_duplicate_absent_and_untrusted_scope(self):
        rows = self.data["matrix"]
        for changed in (rows[:-1], rows + rows[:1], [*rows[:-1], dict(rows[-1], required=["linux"])],
                        [dict(rows[0], verified=[dict(scope="enterprise")]), *rows[1:]]):
            with self.assertRaises(ValueError):
                a.group_rows(dict(matrix=changed))

    def test_summary_and_partial_observations_cannot_clear_missing_receipts(self):
        data = copy.deepcopy(self.data)
        data.update(ok=True, missing_receipts=0)
        row = data["matrix"][0]
        row["stage"]["macos"] = "observed"
        self.assertEqual(a.group_rows(data)["editors"][0]["missing"], list(ga.PLATFORMS))
        row["stage"]["macos"] = "verified"
        with self.assertRaises(ValueError):
            a.group_rows(data)

    def test_templates_must_have_individual_checks(self):
        rows = {k: dict(kind=kind, surface=v, passed=kind=="extension") for kind in ("extension","template")
                for k,v in self.lock[kind+"s"].items()}
        self.assertEqual(a.check_files(rows, self.lock), list(self.lock["templates"]))
        rows.pop("blank-document")
        with self.assertRaises(ValueError):
            a.check_files(rows, self.lock)

    def test_untrusted_markdown_summary(self):
        data = dict(revision=self.lock["revision"], matrix_sha256=self.lock["markdown_matrix_sha256"],
                    diagnostic_only=True, ok=False, inputs={}, rows=[], summary=dict(complete=234))
        with patch.object(a.md, "reference", return_value=([dict(id="1")], self.lock)):
            with patch.object(a, "sha256_file", return_value="fixed"):
                with self.assertRaisesRegex(ValueError, "stale"):
                    a.markdown_summary(data)
                data["inputs"] = {str(p.relative_to(a.ROOT)): "fixed" for p in
                                  (a.md.APP, a.md.SDK / "sdk.json", a.md.LOCK, Path(a.md.__file__).resolve())}
                with self.assertRaisesRegex(ValueError, "row count"):
                    a.markdown_summary(data)
                data["rows"] = [dict(id="2")]
                with self.assertRaisesRegex(ValueError, "changed ACL"):
                    a.markdown_summary(data)

    def test_native_word_requires_both_directions_and_find_at_all_widths(self):
        native = dict(word_narrow_zoom=[], word_narrow_find=[])
        for width in (320, 375, 420):
            native["word_narrow_find"].append(dict(width=width, dialog=1))
            for name, pct in (("minus", 80), ("plus", 100)):
                native["word_narrow_zoom"].append(dict(width=width, action="word-"+name, zoomPct=pct))
        a.package_release.check_native_word(native)
        for field in native:
            for index in range(len(native[field])):
                data = copy.deepcopy(native)
                del data[field][index]
                with self.assertRaises(SystemExit):
                    a.package_release.check_native_word(data)
        for value in (True, 0, 1.0):
            native["word_narrow_find"][0]["dialog"] = value
            with self.assertRaises(SystemExit):
                a.package_release.check_native_word(native)

    def test_multiple_failures_keep_successful_sibling_probes(self):
        with patch.object(a, "report", return_value={}), \
                patch.object(a, "markdown_summary", return_value={"failures": []}), \
                patch.object(a.aster_journeys, "check_report", return_value={"mismatches": 1}), \
                patch.object(a, "native_report", side_effect=ValueError("no window")), \
                patch.object(a.package_release, "check_bombadil_report", side_effect=SystemExit("stale")), \
                patch.object(a.package_release, "check_markdown_walk"):
            items, gaps = a.probe("editors", self.lock, {})
        self.assertEqual(set(items), {"markdown", "journeys", "bombadil_markdown"})
        self.assertEqual(gaps, ["1 mismatched journey assertions", "native: ValueError: no window",
                                "bombadil: SystemExit: stale"])

    def test_duplicate_report_keys(self):
        with self.assertRaises(ValueError):
            ga.parse(b'{"ok":false,"ok":true}')


if __name__ == "__main__":
    unittest.main()
