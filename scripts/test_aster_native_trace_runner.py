"""Tests for the non-authorizing native Aster trace planner."""
import unittest

import aster_native_trace_runner as runner


class NativeTracePlan(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.report = runner.plan()

    def test_frozen_catalog_is_complete(self):
        self.assertEqual(self.report["catalog"],
                         {"scenarios": 278, "steps": 4757, "assertions": 867})

    def test_current_probes_do_not_claim_native_completion(self):
        self.assertFalse(self.report["ok"])
        # A complete mapping still cannot authorize a trace without execution.
        self.assertEqual(self.report["reviewed_bindings"], 278)
        self.assertTrue(all(case["reviewed_binding"] for case in self.report["scenarios"]))
        self.assertEqual(self.report["drivers"].get("appkit-focus-only"), 2)
        self.assertEqual(self.report["drivers"].get("desktop-script-probe"), 41)
        self.assertEqual(self.report["drivers"].get("uncovered"), 235)
        self.assertEqual(self.report["trace_policy"], "never-created")

    def test_required_blockers_are_explicit(self):
        blockers = self.report["blockers"]
        self.assertEqual(blockers.get("missing-reviewed-binding", 0), 0)
        self.assertEqual(blockers.get("missing-independent-oracle", 0), 0)
        self.assertEqual(blockers["full-native-step-sequence-unverified"], 278)
        self.assertEqual(blockers["probe-is-desktop-script-or-K-host"], 41)
        self.assertEqual(blockers["no-functional-probe"], 235)
        self.assertEqual(self.report["release_blockers"], [
            "missing-reviewed-signing-authority:macos",
            "missing-reviewed-signing-authority:windows",
            "missing-reviewed-signing-authority:linux",
            "missing-reviewed-signing-authority:enterprise",
        ])

    def test_plan_has_no_evidence_side_effects(self):
        for item in self.report["scenarios"]:
            self.assertNotIn("trace", item)
            self.assertNotIn("observation", item)

    def test_plan_records_ga_contract(self):
        contract = self.report["ga_contract"]
        self.assertEqual(contract["scenario_fields"]["driver"], "native")
        self.assertEqual(contract["scenario_fields"]["real_window"], True)
        self.assertIn("exact reviewed ACL step IDs", contract["scenario_fields"]["steps"])


if __name__ == "__main__":
    unittest.main()
