"""Record reconnection tests against the exact distributed library and service."""
from hashlib import sha256
import json
import re
import subprocess
import sys

import test_room_drafts
from test_controlled_drafts import EXPECTED as CONTROLLED
from sdk_build import BASE, VERSION, SDK, LIBRARY, SERVER, current, check
from toolchain import ROOT, dump_json, sha256_file

OUT = ROOT / "target/verification/room-drafts"


def inputs():
    current()
    files = [BASE / "build.json", SDK / LIBRARY, SDK / SERVER, SDK / "include/koffice.h"]
    files.extend(ROOT / "scripts" / (name + ".py") for name in (
        "gate_room_drafts", "test_room_drafts", "test_room_roster", "test_controlled_drafts", "sdk_walk", "sdk_build", "test_sdk_review",
        "test_sdk_server", "gate_collaboration", "generate_fixtures"))
    return {str(path.relative_to(ROOT)): sha256_file(path) for path in files}


def check_report(data):
    check(data["gate"] == OUT.name and data["ok"] is True and data["inputs"] == inputs(),
          "Stale room draft evidence")
    check(all(data[k] is True for k in ("tls", "offline", "identity_bound", "tampering_rejected",
                                      "live_revocation", "independent_xml")), "Incomplete draft checks")
    check(data["controlled"] == CONTROLLED, "Incomplete controlled draft policy evidence")
    check(set(data["formats"]) == {"docx", "xlsx"}, "Missing draft format")
    content = "# 评审记录\n" + "".join(f"已审阅 user-{i:02}\n" for i in range(1, 51))
    check(data["roster"] == dict(version=VERSION, mode="sequential", tls=True, extension=".markdown",
          members=64, writers=50, revision=50, restart_readers=64, oversized_rejected=True,
          reordered=True, downgraded=True, revoked=True, actor_rebinding_rejected=True,
          rejected_log_unchanged=True, export_sha256=sha256(content.encode()).hexdigest()),
          "Incomplete membership, role refresh or restart evidence")
    for kind, record in data["formats"].items():
        hashes = [record[k + "_sha256"] for k in ("merged", "latest")]
        check(record["revision"] == 3 and record["drafts"] == (2 if kind == "docx" else 3)
              and record["retry_after_restart"] is True and record["conflict_preserved"] is True
              and all(re.fullmatch("[0-9a-f]{64}", h) for h in hashes) and hashes[0] != hashes[1],
              f"Incomplete {kind} reconnection evidence")


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    path = OUT / "report.json"
    path.unlink(missing_ok=True)
    report = dict(gate=OUT.name, inputs=inputs(), ok=True, **test_room_drafts.exercise())
    report["controlled"] = json.loads(subprocess.check_output(
        [sys.executable, "-B", ROOT / "scripts/test_controlled_drafts.py"], cwd=ROOT, timeout=180))
    report["roster"] = json.loads(subprocess.check_output(
        [sys.executable, "-B", ROOT / "scripts/test_room_roster.py"], cwd=ROOT, timeout=180))
    check_report(report)
    dump_json(path, report)
    print("DOCX/XLSX offline drafts, conflict copies and restart retries passed")
