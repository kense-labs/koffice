"""Stateful two-session testing against the real shared library and a history model."""
from collections import Counter
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from gate_bombadil import check, executable, release, VERSION
from sdk_build import BASE, current
from toolchain import ROOT, dump_json, sha256_file

OUT = ROOT / "target/verification/bombadil-sdk"
SPEC = ROOT / "verification/bombadil/sdk.ts"
DRIVER = ROOT / "scripts/sdk_walk.py"
OPS = {"asyncBatch", "asyncCancel", "saveConflict", "append", "undo", "redo", "save", "reopen", "invalidBatch", "permission",
       "foreign", "stale", "propose", "approve", "apply", "reject"}
MIN_STEPS = 10000


def inputs():
    current()
    files = [Path(__file__), SPEC, DRIVER, BASE / "build.json", ROOT / "scripts/gate_bombadil.py"]
    return {str(f.relative_to(ROOT)): sha256_file(f) for f in files}


def execute(tool, directory, name, steps, *, driver=DRIVER, spec=SPEC):
    trace = directory / (name + ".bin")
    command = [tool, "external", "test", "--specification", spec, "--exit-on-violation",
               "--time-limit", "900s", "--output-path", trace]
    if name == "replay":
        command.extend(["--reproduce", directory / "walk.bin"])
    command.extend(["--", sys.executable, driver, str(steps)])
    if name == "negative":
        command.append("--negative")
    log = directory / (name + ".log")
    print(f"SDK {name}  {trace}", flush=True)
    with log.open("w") as output:
        result = subprocess.run(command, stdout=output, stderr=subprocess.STDOUT, cwd=directory, timeout=970)
    check(result.returncode == (2 if name == "negative" else 0), f"Bombadil failed, inspect {log}")
    return trace


def audit(tool, trace, steps):
    # Hash every action and observed state together. Exclude only driver timing
    # and Bombadil's bookkeeping. Keep memory bounded for long traces.
    counts, applied = Counter(), Counter()
    digest = hashlib.sha256()
    length = 0
    with tempfile.TemporaryFile() as stream:
        subprocess.run([tool, "trace", "--json", trace], stdout=stream, check=True, timeout=240)
        stream.seek(0)
        for index, line in enumerate(stream):
            row = json.loads(line)["metadata"]
            state, action = row["state"], row["action"]
            check(state["step"] == index and state["limit"] == steps and state["failure"] is None and
                  not row.get("not_applied") and row.get("settled", True), f"Unsettled SDK step {index}")
            if trace.stem == "negative" and index == 1:
                check([v["name"] for v in row["violations"]] == ["isolatedTransitions"],
                      "Missed simulated cross-session write")
            else:
                check(row["violations"] == [], f"SDK violation at {index}")
            if index:
                op = action["Session"]
                check(op == state["last"] and row.get("action_taken") and op["op"] in OPS and op["doc"] in (0, 1)
                      and 0 <= op["value"] <= 999, f"Unexpected SDK action {op}")
                counts[op["op"]] += 1
                if state["rc"] >= 0 or (op["op"], state["rc"]) in (("asyncCancel", -16), ("saveConflict", -17)):
                    applied[op["op"]] += 1
            else:
                check(action is None and state["last"] is None, "Invalid initial state")
            digest.update(json.dumps([action, state], sort_keys=True, separators=(",", ":")).encode())
            length += 1
    if trace.stem == "negative":
        check(length == 2, "Expected immediate counterexample")
    else:
        check(length == steps + 1 and set(counts) == OPS and applied["apply"] > 0
              and all(applied[k] > 0 for k in ("asyncBatch", "asyncCancel", "saveConflict"))
              and applied["undo"] > 0 and applied["redo"] > 0 and applied["reopen"] > 0,
              f"Incomplete SDK coverage {length} {counts} {applied}")
    return dict(steps=length - 1, coverage=dict(counts), accepted=dict(applied), digest=digest.hexdigest())


def check_report(report):
    check(report["gate"] == "bombadil-sdk" and report["ok"] is True and report["version"] == VERSION
          and report["inputs"] == inputs() and report["tool"] == release()[1], "Stale SDK walk")
    walk = report["walk"]
    check(walk == report["replay"] and walk["steps"] >= MIN_STEPS and set(walk["coverage"]) == OPS
          and sum(walk["coverage"].values()) == walk["steps"] and walk["accepted"]["apply"] > 0
          and all(walk["accepted"].get(k, 0) > 0 for k in ("asyncBatch", "asyncCancel", "saveConflict"))
          and report["negative"] == "isolatedTransitions", "SDK replay or coverage mismatch")
    for name in ("negative", "walk", "replay"):
        file = report["traces"][name]
        path = (OUT / file["file"]).resolve()
        check(path.parent.parent == OUT and path.name == name + ".bin" and sha256_file(path) == file["sha256"],
              f"Missing or stale {name} trace")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--steps", type=int, default=MIN_STEPS)
    steps = parser.parse_args().steps
    check(MIN_STEPS <= steps <= 100000, "Use 10000 to 100000 steps")
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "report.json").unlink(missing_ok=True)
    directory = Path(tempfile.mkdtemp(dir=OUT, prefix="run-"))
    tool = executable()
    report = dict(gate="bombadil-sdk", inputs=inputs(), version=VERSION, tool=sha256_file(tool), traces={})
    for name in ("negative", "walk", "replay"):
        trace = execute(tool, directory, name, steps)
        data = audit(tool, trace, steps)
        report["traces"][name] = dict(file=str(trace.relative_to(OUT)), sha256=sha256_file(trace))
        report[name] = "isolatedTransitions" if name == "negative" else data
    report["ok"] = True
    check_report(report)
    dump_json(OUT / "report.json", report)
    print(f"SDK Bombadil passed {steps} generated and {steps} replayed steps across two sessions")


if __name__ == "__main__":
    main()
