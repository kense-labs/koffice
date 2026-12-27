"""Generate, replay and audit real C ABI/TLS draft operations with Bombadil."""
import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import tempfile

from gate_bombadil import VERSION, check, executable, release
from gate_bombadil_sdk import execute
from room_drafts_walk import KINDS, OPS
from sdk_build import BASE, current
from toolchain import ROOT, dump_json, sha256_file

OUT = ROOT / "target/verification/bombadil-drafts"
DRIVER = ROOT / "scripts/room_drafts_walk.py"
SPEC = ROOT / "verification/bombadil/drafts.ts"
ROUND = len(OPS) * len(KINDS)
MIN_STEPS = 4 * ROUND
COVERAGE = {kind + "." + op for kind in KINDS for op in OPS}


def inputs():
    current()
    files = [Path(__file__), DRIVER, SPEC, BASE / "build.json"]
    files += [DRIVER.parent / (name + ".py") for name in (
        "gate_bombadil", "gate_bombadil_sdk", "sdk_walk", "test_room_drafts", "test_sdk_server",
        "test_sdk_review", "gate_collaboration", "generate_fixtures")]
    return {str(f.relative_to(ROOT)): sha256_file(f) for f in files}


def audit(tool, trace, steps):
    counts = Counter()
    digest = sha256()
    writes = set()
    length = 0
    negative = trace.stem == "negative"
    previous = None
    raw = subprocess.check_output([tool, "trace", "--json", trace], timeout=120)
    for i, line in enumerate(raw.splitlines()):
        row = json.loads(line)["metadata"]
        state, action = row["state"], row["action"]
        check(state["step"] == i and state["limit"] == steps and state["failure"] is None and
              not row.get("not_applied") and row.get("settled", True), f"Draft driver failed at {i}: {state}")
        violations = [v["name"] for v in row["violations"]]
        if negative and i == 1:
            check(violations == ["draftIntegrity"] and state["entries"] == state["revision"] + 1,
                  "Missing counterexample for a duplicated journal entry")
        else:
            check(not violations and state["entries"] == state["revision"], "History invariant violation")
        if i == 0:
            check(action is None and state["last"] is None, "Unexpected initial action")
        else:
            a = action["Draft"]
            op, kind, value = a["op"], a["kind"], a["value"]
            check(a == state["last"] and row.get("action_taken") and 0 <= value <= 999 and
                  [kind, op] in previous["options"], "Unapplied or invalid draft action")
            counts[kind + "." + op] += 1
            if op in ("prepare", "peer", "later"):
                writes.add((kind, value))
            if op == "prepare":
                check(state["revision"] == 0, "Draft preparation wrote a revision")
            elif op in ("peer", "merge", "later"):
                check(state["revision"] == previous["revision"] + 1 and state["rc"] == state["revision"] and
                      state["journal"] != previous["journal"] and state["remote"] != previous["remote"],
                      "Expected a single committed change")
            else:
                check(all(state[k] == previous[k] for k in ("journal", "revision", "remote")) and
                      state["rc"] == {"conflict": -5, "tamper": -8, "revoke": -4,
                                      "retry": state["revision"]}[op], "Rejected action mutated history")
            if op in ("conflict", "merge"):
                check(state["local"] and state["local"] != state["remote"], "Lost the local copy")
        previous = state
        digest.update(json.dumps([action, state], sort_keys=True, separators=(",", ":")).encode())
        length += 1
    if negative:
        check(length == 2, "Expected an immediate violation")
    else:
        check(length == steps + 1 and set(counts) == COVERAGE and set(counts.values()) == {steps // ROUND}
              and len(writes) >= 6, f"Incomplete draft walk {length} {counts}")
    return dict(steps=length - 1, coverage=dict(counts), distinct_values=len(writes), digest=digest.hexdigest())


def check_report(report):
    check(report["gate"] == "bombadil-drafts" and report["ok"] is True and report["version"] == VERSION
          and report["inputs"] == inputs() and report["tool"] == release()[1], "Stale draft walk")
    walk = report["walk"]
    n = walk["steps"]
    check(walk == report["replay"] and MIN_STEPS <= n <= 512 and n % ROUND == 0
          and set(walk["coverage"]) == COVERAGE and set(walk["coverage"].values()) == {n // ROUND}
          and walk["distinct_values"] >= 6 and report["negative"] == "draftIntegrity",
          "Draft replay or coverage mismatch")
    tool = executable()
    for name in ("negative", "walk", "replay"):
        entry = report["traces"][name]
        path = (OUT / entry["file"]).resolve()
        check(path.parent.parent == OUT and path.name == name + ".bin" and sha256_file(path) == entry["sha256"],
              f"Missing or stale {name} draft trace")
        result = audit(tool, path, n)
        if name != "negative":
            check(result == report[name], f"Draft report disagrees with the {name} trace")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--steps", type=int, default=MIN_STEPS)
    steps = parser.parse_args().steps
    check(MIN_STEPS <= steps <= 512 and steps % ROUND == 0, f"Use a multiple of {ROUND} from {MIN_STEPS} to 512")
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "report.json").unlink(missing_ok=True)
    directory = Path(tempfile.mkdtemp(dir=OUT, prefix="run-"))
    tool = executable()
    report = dict(gate="bombadil-drafts", inputs=inputs(), version=VERSION, tool=sha256_file(tool), traces={})
    for name in ("negative", "walk", "replay"):
        trace = execute(tool, directory, name, steps, driver=DRIVER, spec=SPEC)
        data = audit(tool, trace, steps)
        report["traces"][name] = dict(file=str(trace.relative_to(OUT)), sha256=sha256_file(trace))
        report[name] = "draftIntegrity" if name == "negative" else data
    report["ok"] = True
    check_report(report)
    dump_json(OUT / "report.json", report)
    print(f"Draft Bombadil passed {steps} generated and {steps} replayed C/TLS steps")


if __name__ == "__main__":
    main()
