"""Exercise rejection of incomplete SDK evidence without changing the originals."""
from copy import deepcopy
import json
import unittest
import tempfile
from pathlib import Path

from sdk_build import LIBRARY, MCP, SERVER, MIGRATE, check_executables, check_worker_capture

from gate_sdk import OUT, check_report


class Evidence(unittest.TestCase):
    def test_missing_execute_permission(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name in (LIBRARY, MCP, SERVER, MIGRATE):
                path = root / name
                path.parent.mkdir(exist_ok=True)
                path.touch()
                path.chmod(0o755)
            check_executables(root)
            for binary in (MCP, SERVER, LIBRARY, MIGRATE):
                (root / binary).chmod(0o644)
                with self.assertRaises(RuntimeError):
                    check_executables(root)
                (root / binary).chmod(0o755)

    def test_non_flat_worker_capture(self):
        names = "k_tmain_office_compute_task k_tmain_office_supervise_task"
        check_worker_capture(names)
        for call in ("K_MEMCPY(t, &K_GL->runtime_g, 9223372036854775807);",
                     "K_MEMCPY(&K_GL->runtime_g, img, (size_t)sz);"):
            with self.assertRaises(RuntimeError):
                check_worker_capture(names + call)

    def test_missing_or_stale(self):
        good = json.loads((OUT / "report.json").read_bytes())
        check_report(good)
        for section, key in (("inputs", "target/sdk/build.json"), ("inputs", "scripts/sdk_cases.py"),
                             ("abi", "ko_v1_ai_apply"), ("files", "pdf"),
                             ("macos", "approved"), ("rooms", "live_downgrade"),
                             ("rooms", "operation_conflicts_rejected"), ("rooms", "actor_mismatch_rejected"), ("rooms", "pilot_retries"),
                             ("rooms", "revoked_export_rejected"), ("rooms", "formats")):
            with self.subTest(section=section, key=key):
                altered = deepcopy(good)
                if key == "formats":
                    del altered[section][key]["xlsx"]
                else:
                    altered[section][key] = False
                with self.assertRaises(RuntimeError):
                    check_report(altered)
        for i in range(3):
            altered = deepcopy(good)
            altered["pdf_viewer"]["saveLabels"][i][i] = "?"
            with self.assertRaises(RuntimeError):
                check_report(altered)
        altered = deepcopy(good)
        altered["pdf_viewer"]["saveRetries"] = 2
        with self.assertRaises(RuntimeError):
            check_report(altered)
        for key, wrong in (("target", 2), ("viewed", 1), ("rotations", [0, 90, 270])):
            altered = deepcopy(good)
            altered["pdf_viewer"]["pageReview"][key] = wrong
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                check_report(altered)
        for sequence in ([1], good["pdf_viewer"]["pageChanges"][:-1],
                         [True] + good["pdf_viewer"]["pageChanges"][1:]):
            altered = deepcopy(good)
            altered["pdf_viewer"]["pageChanges"] = sequence
            with self.assertRaises(RuntimeError):
                check_report(altered)
        for key in ("pdf_viewer", "k_host", "c_host", "mcp", "persistence", "embedded", "save_recovery", "review", "previous_abi", "preview2_abi", "preview4_abi", "preview5_abi", "selection", "direct_edit", "runtime", "server"):
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                check_report({**good, key: False})
        for kind in ("docx", "xlsx"):
            for key in ("batch_atomic", "batch_reloaded", "stale_rejected", "viewer_rejected", "after_sha256", "converged"):
                altered = deepcopy(good)
                del altered["review"][kind][key]
                with self.subTest(kind=kind, key=key), self.assertRaises(RuntimeError):
                    check_report(altered)


if __name__ == "__main__":
    unittest.main()
