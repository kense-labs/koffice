"""Recompute all three traces and reject mismatched results, actions and identities."""
from copy import deepcopy
import json
import unittest
from unittest.mock import patch

import gate_bombadil_markdown as md


class MarkdownEvidence(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.report = json.loads((md.OUT / "report.json").read_bytes())
        cls.cases, _ = md.reference()
        cls.tool = md.executable()

    def test_each_trace_recomputes(self):
        md.check_report(self.report)
        for name in md.PHASES:
            path = md.OUT / self.report["traces"][name]["file"]
            self.assertEqual(md.audit(self.tool, path, self.cases), self.report[name])

    def test_host_callback_and_negative_control_must_be_observed(self):
        for phase in ("walk", "duplicate"):
            rows = md.read_trace(self.tool, md.OUT / self.report["traces"][phase]["file"])
            index = next(i for i, row in enumerate(rows) if i and row["state"]["expected"]["saved"] is not None)
            for field, invalid in (("saved", ["Other"]), ("dirtyAfter", True), ("mode", -1),
                                   ("callbackCount", 1 if phase == "duplicate" else 2)):
                changed = deepcopy(rows)
                changed[index]["state"]["observed"]["host"][field] = invalid
                with patch.object(md, "read_trace", return_value=changed), self.assertRaises(RuntimeError):
                    md.audit(self.tool, md.OUT / self.report["traces"][phase]["file"], self.cases)

    def test_duplicate_id_preserves_count_but_fails_coverage(self):
        changed = deepcopy(self.report)
        for phase in ("walk", "replay"):
            order = changed[phase]["order"]
            order[-1] = order[0]
        with self.assertRaises(RuntimeError):
            md.check_report(changed)

    def test_stale_app_and_replay(self):
        for section, key in (("inputs", "target/bin/koffice"), ("replay", "digest")):
            changed = deepcopy(self.report)
            changed[section][key] = "0"*64
            with self.assertRaises(RuntimeError):
                md.check_report(changed)
        changed = deepcopy(self.report)
        changed["traces"]["walk"]["sha256"] = "f"*64
        with self.assertRaises(RuntimeError):
            md.check_report(changed)

    def test_one_wrong_action_or_saved_file_blocks_the_walk(self):
        path = md.OUT / self.report["traces"]["walk"]["file"]
        rows = md.read_trace(self.tool, path)
        index = next(i for i, row in enumerate(rows) if i and row["state"]["expected"]["saved"] is not None)
        for key, value in (("file", "Other"), ("actions", [])):
            changed = deepcopy(rows)
            changed[index]["state"]["observed"][key] = value
            with patch.object(md, "read_trace", return_value=changed), self.assertRaises(RuntimeError):
                md.audit(self.tool, path, self.cases)


if __name__ == "__main__":
    unittest.main()
