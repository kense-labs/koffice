"""Reject misleading phase counts and independently re-read recorded SDK traces."""
from copy import deepcopy
import json
import unittest

from gate_bombadil_formats import OUT, audit, check_report, executable


class FormatEvidence(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.report = json.loads((OUT / "report.json").read_bytes())

    def test_traces_reproduce_both_digests(self):
        tool = executable()
        check_report(self.report)
        for name in ("negative", "walk", "replay"):
            path = OUT / self.report["traces"][name]["file"]
            self.assertEqual(audit(tool, path, self.report["cycles"]), self.report[name])

    def test_aggregate_count_cannot_replace_missing_format(self):
        changed = deepcopy(self.report)
        for name in ("walk", "replay"):
            counts = changed[name]["coverage"]
            counts["md.prepare"] += counts.pop("pdf.prepare")
        with self.assertRaises(RuntimeError):
            check_report(changed)

    def test_stale_build_control_and_replay(self):
        for part, key in (("inputs", "target/sdk/build.json"), ("replay", "digest"), ("traces", "walk")):
            changed = deepcopy(self.report)
            if part == "traces":
                changed[part][key]["sha256"] = "0"*64
            else:
                changed[part][key] = "0"*64
            with self.subTest(part=part), self.assertRaises(RuntimeError):
                check_report(changed)
        with self.assertRaises(RuntimeError):
            check_report({**self.report, "negative": None})


if __name__ == "__main__":
    unittest.main()
