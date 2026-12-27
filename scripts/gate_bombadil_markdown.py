"""Bombadil permutations of the pinned Markdown ACL through the real desktop."""
from collections import Counter
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import enterprise_markdown as md
import sdk_build
from gate_bombadil import check, executable, read_trace, release, VERSION
from toolchain import ROOT, dump_json, sha256_file

OUT = ROOT / "target/verification/bombadil-markdown"
SPEC = ROOT / "verification/bombadil/markdown.ts"
DRIVER = Path(__file__).resolve()
VIOLATION = "markdownSemantics"
PHASES = ("negative", "duplicate", "walk", "replay")
GAPS = ["native selection and host focus", "visual rendering and visible element counts",
        "native host keyboard-to-callback integration", "intermediate dialog validation feedback"]


def inputs():
    files = (DRIVER, SPEC, md.SDK / "sdk.json", md.APP, md.LOCK, Path(md.__file__).resolve(),
             ROOT / "scripts/gate_bombadil.py", ROOT / "scripts/toolchain.py")
    return {str(p.relative_to(ROOT)): sha256_file(p) for p in files}


def reference():
    with tempfile.TemporaryDirectory() as tmp:
        cases, lock = md.reference(Path(tmp))
    inventory = {c["id"]: c for c in cases}
    check(len(inventory) == 234, "Missing or duplicate Markdown scenarios")
    return inventory, lock


def expectation(case):
    command = case["command"]
    expected = case["expected"]
    trigger = {"table": "table_serialized", "hr": "rule_serialized"}.get(command, "edited")
    if case["dialog"]:
        trigger = "dismissed"
    return dict(trigger=trigger, mode=int(md.MODES[case["mode"]])-1,
                generation=0 if case["dialog"] else {"undo": 2, "redo": 3}.get(command, 1),
                text=None if expected["counts"] else expected["markdown"][-1],
                saved=expected["saved"][-1] if command == "save" else None)


def send(kind, **fields):
    print(json.dumps(dict(type=kind, **fields)), flush=True)


def serve(phase, probe):
    send("initialized", name="koffice-markdown", protocol=0, stall_timeout_ms=90000)
    cases, _ = reference()
    state = dict(remaining=list(cases), step=0, last=None, expected=None, observed=None, failure=None)
    send("state", state=state)
    for line in sys.stdin:
        msg = json.loads(line)
        if msg["type"] == "terminate":
            return
        check(msg["type"] == "apply_action", "unexpected RPC")
        name = msg["action"]["Markdown"]["id"]
        case = cases[name]
        state["remaining"].remove(name)
        state.update(step=state["step"]+1, last=name, expected=expectation(case), observed=None)
        try:
            with tempfile.TemporaryDirectory() as tmp:
                folder = Path(tmp)
                observed = md.desktop(folder, case)
                observed["host"] = md.observe_engine(case, probe, folder) if case["command"] == "save" else None
            if phase == "duplicate" and observed["host"] is not None:
                observed["host"]["callbackCount"] += 1
            if phase == "negative":
                # Simulate a leaked save after a real case, without altering the model.
                observed["state"]["saveCount"] += 1
            state["observed"] = observed
        except Exception as exc:
            state["failure"] = f"{type(exc).__name__}: {exc}"[:500]
        send("state", state=state)
    raise EOFError("Disconnected")


def execute(tool, directory, name, probe):
    trace, log = directory / f"{name}.bin", directory / f"{name}.log"
    args = [tool, "external", "test", "--specification", SPEC, "--output-path", trace,
            "--exit-on-violation", "--time-limit", "900s"]
    if name == "replay":
        args += ["--reproduce", directory / "walk.bin"]
    args += ["--", sys.executable, "-B", DRIVER, "--driver", name, probe]
    print(f"Markdown {name}  {trace}", flush=True)
    with log.open("w") as output:
        done = subprocess.run(args, cwd=directory, timeout=960, stdout=output, stderr=subprocess.STDOUT)
    check(done.returncode == (2 if name in ("negative", "duplicate") else 0), f"{name} failed, inspect {log}")
    return trace


def audit(tool, trace, cases):
    rows = read_trace(tool, trace)
    negative = trace.stem == "negative"
    duplicate = trace.stem == "duplicate"
    if duplicate:
        check(2 <= len(rows) <= 230, "Missing first save in duplicate trace")
    else:
        check(len(rows) == (2 if negative else 235), "Incomplete trace")
    callbacks = 0
    remaining, order, outcomes = list(cases), [], Counter()
    digest = hashlib.sha256()
    for i, row in enumerate(rows):
        state, action = row["state"], row["action"]
        check(state["step"] == i and state["failure"] is None and not row.get("not_applied")
              and row.get("settled", True), f"Unsettled action {i}")
        injected = (negative or duplicate) and i == len(rows)-1
        check([v["name"] for v in row["violations"]] == ([VIOLATION] if injected else []),
              f"Incorrect violation at {i}")
        if not i:
            check(action is None and state["last"] is None and state["observed"] is None,
                  "Bad initial Markdown state")
        else:
            name = action["Markdown"]["id"]
            check(row["action_taken"] and name in remaining and name == state["last"], "Unexpected step")
            remaining.remove(name)
            order.append(name)
            case = cases[name]
            expected, observed = expectation(case), state["observed"]
            check(state["expected"] == expected and observed["actions"] == md.inputs(case)
                  and observed["exit"] == 0, f"Input mismatch {name}")
            snap, text = dict(observed["state"]), observed["file"]
            if negative:
                snap["saveCount"] -= 1
            check(observed["trigger"] == expected["trigger"] == md.inspect_desktop(case, snap, text)
                  and snap["contentGen"] == expected["generation"]
                  and (expected["saved"] is None or text == expected["saved"]), f"Output mismatch {name}")
            host = observed["host"]
            if duplicate:
                check((expected["saved"] is not None) == injected, "Duplicate must fail on the first save")
            if expected["saved"] is not None:
                check(isinstance(host, dict) and type(host.get("callbackCount")) is int
                      and host["callbackCount"] == (2 if duplicate else 1), f"Bad host count {name}")
                original = dict(host, callbackCount=1) if duplicate else host
                check(original["comparison"] == md.compare(case, original["history"], original) == "save_match"
                      and original["saved"] == [text], f"Bad host snapshot {name}")
                callbacks += 1
            else:
                check(host is None, f"Unexpected save probe {name}")
            outcomes[expected["trigger"]] += 1
        check(state["remaining"] == remaining, "Coverage inventory mismatch")
        digest.update(json.dumps([action, state], sort_keys=True, separators=(",", ":")).encode())
    return dict(steps=len(order), host_saves=callbacks, order=order, outcomes=dict(outcomes), digest=digest.hexdigest())


def check_report(report):
    lock = json.loads(md.LOCK.read_bytes())
    ids = {"scenario." + md.SUITE + "." + name for name in lock["suites"][md.SUITE]}
    walk = report["walk"]
    check(report["ok"] is True and report["gate"] == OUT.name and report["version"] == VERSION
          and report["tool_sha256"] == release()[1] and report["inputs"] == inputs()
          and report["matrix_sha256"] == lock["markdown_matrix_sha256"]
          and report["revision"] == lock["revision"] and report["unverified"] == GAPS
          and report["negative_control"] == VIOLATION and walk == report["replay"]
          and walk["steps"] == len(walk["order"]) == len(ids) == sum(walk["outcomes"].values()) == 234
          and walk["host_saves"] == 6 and report["duplicate"]["host_saves"] == 1
          and report["duplicate_control"] == VIOLATION and set(walk["order"]) == ids, "Stale or incomplete Markdown walk")
    for name in PHASES:
        artifact = report["traces"][name]
        path = (OUT / artifact["file"]).resolve()
        check(path.parent.parent == OUT.resolve() and path.name == name + ".bin"
              and sha256_file(path) == artifact["sha256"], f"Missing or stale {name} trace")


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(dir=OUT, prefix="run-"))
    report = dict(gate=OUT.name, ok=False, version=VERSION, traces={}, directory=directory.name,
                  scope="headless desktop --script and independent synchronous K host saves",
                  unverified=GAPS)
    try:
        report["inputs"] = inputs()
        tool = executable()
        cases, lock = reference()
        report.update(tool_sha256=sha256_file(tool), revision=lock["revision"],
                      matrix_sha256=lock["markdown_matrix_sha256"])
        sdk_build.current()
        with tempfile.TemporaryDirectory(prefix="koffice-md-replay-") as tmp:
            probe = md.compile_engine(Path(tmp))
            for name in PHASES:
                trace = execute(tool, directory, name, probe)
                report["traces"][name] = dict(file=str(trace.relative_to(OUT)), sha256=sha256_file(trace))
                report[name] = audit(tool, trace, cases)
                if name in ("negative", "duplicate"):
                    report[name + "_control"] = VIOLATION
        report["ok"] = True
        check_report(report)
    except Exception as exc:
        report.update(ok=False, error=str(exc))
        raise
    finally:
        dump_json(OUT / "report.json", report)
    print("Markdown Bombadil passed 234 desktop scenarios and exact replay plus desktop and host negative controls")


if __name__ == "__main__":
    if "--driver" in sys.argv:
        serve(sys.argv[2], Path(sys.argv[3]))
    else:
        main()
