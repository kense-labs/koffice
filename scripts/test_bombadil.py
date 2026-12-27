"""Regression tests for the most recent real Bombadil evidence, without editing it."""
from copy import deepcopy
import json
import sys
import unittest

from gate_bombadil import HEADLESS, OUT, audit, check_report, executable, read_trace


diagnostic = "--headless" in sys.argv
location = HEADLESS if diagnostic else OUT


class EvidenceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.report = json.loads((location / "report.json").read_text(encoding="utf-8"))
        check_report(cls.report, headless=diagnostic)
        tool = executable()
        cls.walk, cls.replay = [
            read_trace(tool, location / cls.report["traces"][name]["file"]) for name in ("walk", "replay")
        ]

    def test_replay_matches(self):
        self.assertEqual(audit(self.walk, diagnostic), audit(self.replay, diagnostic))
        with self.assertRaises(RuntimeError):
            check_report(self.report, headless=not diagnostic)

    def test_reject_modified_sdk_state(self):
        for kind in ("sdk.", "ai."):
            rows = deepcopy(self.walk)
            changed = next(r for r in rows[1:] if r["action"]["Office"]["name"].startswith(kind))
            changed["state"]["observed"]["dirty"] = True
            with self.assertRaises(RuntimeError):
                audit(rows, diagnostic)

    def test_reject_modified_assigned_review(self):
        for name, field in (("ai.contract", "clause"), ("ai.report", "total")):
            rows = deepcopy(self.walk)
            changed = next(r for r in rows[1:] if r["action"]["Office"]["name"] == name)
            changed["state"]["observed"].update(preview_sha256="0"*64, after_sha256="0"*64)
            self.assertNotEqual(audit(rows, diagnostic), audit(self.replay, diagnostic))
            cases = dict(legacy=0, wrongReviewer=0, changedDigest=0, blocked=1, replay=2,
                         actor="", reviewer="", tenant="", document="", preview_sha256="",
                         approved=1, applied=0)
            cases[field] = None
            if name == "ai.report":
                cases.update(formula="A1+3", amount=-1)
            for key, bad in cases.items():
                with self.subTest(name=name, key=key):
                    rows = deepcopy(self.walk)
                    changed = next(r for r in rows[1:] if r["action"]["Office"]["name"] == name)
                    changed["state"]["observed"][key] = bad
                    with self.assertRaises(RuntimeError):
                        audit(rows, diagnostic)

    def test_reject_incomplete_or_corrupt_walk(self):
        for case in ("short", "duplicate", "unsettled", "violation", "failure", "unknown", "counter"):
            with self.subTest(case=case):
                rows = deepcopy(self.walk)
                if case == "short":
                    rows.pop()
                elif case == "duplicate":
                    rows[2]["action"] = rows[1]["action"]
                elif case == "unsettled":
                    rows[1]["settled"] = False
                elif case == "violation":
                    rows[3]["violations"] = [{"name": "savedAndReopened"}]
                elif case == "failure":
                    rows[3]["state"]["failure"] = "edit failed"
                elif case == "unknown":
                    rows[3]["action"]["Office"]["name"] = "unknown"
                elif case == "counter":
                    rows[3]["state"]["counts"]["docx.format"] = 99
                with self.assertRaises(RuntimeError):
                    audit(rows, diagnostic)

    def test_reject_stale_or_incomplete_report(self):
        for case in ("trace", "tool", "specification", "coverage", "replay", "control", "build"):
            with self.subTest(case=case):
                report = deepcopy(self.report)
                if case == "trace":
                    report["traces"]["walk"]["sha256"] = ""
                elif case == "tool":
                    report["tool_sha256"] = ""
                elif case == "specification":
                    del report["inputs"]["verification/bombadil/koffice.ts"]
                elif case == "coverage":
                    del report["coverage"]["room.restore"]
                elif case == "replay":
                    report["replayed"] = 0
                elif case == "control":
                    report["negative_control"] = None
                elif case == "build":
                    report["binaries"]["koffice"] = ""
                with self.assertRaises(RuntimeError):
                    check_report(report, headless=diagnostic)


if __name__ == "__main__":
    unittest.main(argv=[a for a in sys.argv if a != "--headless"])
