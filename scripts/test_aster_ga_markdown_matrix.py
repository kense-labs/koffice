"""Run the reviewed Markdown matrix through a real macOS AppKit window.

The KOffice SDK engine supplies an independent serialization oracle. Each
matrix case is then replayed in a disposable native window through the normal
desktop script path. The AppKit driver only proves the key window and posts no
editor actions for this runner.
"""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

import aster_catalog
import enterprise_markdown as markdown
import aster_functional
import gate_ga as ga
from gate_native_e2e import wait_for_idle_desktop


ROOT = ga.ROOT
SCOPE = "macos"
TEST = "scripts/test_aster_ga_markdown_matrix.py"
APP = ROOT / "target/bin/koffice"
DRIVER = ROOT / "target/verification/native-e2e/appkit-driver"
EVIDENCE = ROOT / "target/verification/aster/evidence" / SCOPE


def write_json(path: Path, value):
    payload = json.dumps(value, ensure_ascii=False, sort_keys=True,
                         separators=(",", ":")).encode("utf-8")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(payload)
    return payload


def assertion_plan(case):
    """Return only assertions with independently observable serialized output."""
    result = []
    markdown_index = 0
    saved_index = 0
    for step in case["acl"]:
        if step["action"] != "expect":
            continue
        body = step["body"]
        if 'role("textbox", "序列化 Markdown") value = ' in body:
            expected = case["expected"]["markdown"][markdown_index]
            markdown_index += 1
            result.append((step["step"], "markdown", {"value": expected}))
            continue
        if 'role("textbox", "保存内容") value = ' in body:
            expected = case["expected"]["saved"][saved_index]
            saved_index += 1
            result.append((step["step"], "saved", {"value": expected}))
            continue
        match = re.search(r'target = css\("([^"]+)"\) visible_count = (\d+)', body)
        if match:
            result.append((step["step"], "count", {"selector": match[1], "count": int(match[2])}))
            continue
        raise ValueError(f"unsupported control assertion in {case['id']}: {body}")
    if markdown_index != len(case["expected"]["markdown"]):
        raise ValueError(f"Markdown assertion count drift in {case['id']}")
    if saved_index != len(case["expected"]["saved"]):
        raise ValueError(f"save assertion count drift in {case['id']}")
    return result


def matrix_cases(temp):
    cases, _ = markdown.reference(temp)
    catalog = aster_catalog.load(ROOT)
    selected = []
    for case in cases:
        if case["id"] not in catalog["scenarios"]:
            raise ValueError(f"unknown reviewed matrix case {case['id']}")
        try:
            plan = assertion_plan(case)
        except ValueError as exc:
            if "unsupported control assertion" not in str(exc):
                raise
            continue
        selected.append((case, plan))
    if len(selected) != 216:
        raise ValueError(f"expected 216 serializable matrix cases, got {len(selected)}")
    return selected


def table_counts(text):
    rows = [line.strip("|").split("|") for line in text.splitlines() if line.startswith("|")]
    return {
        "table": int(bool(rows)),
        "table tr": max(0, len(rows) - 1),
        "table th": len(rows[0]) if rows else 0,
        "table td": sum(len(row) for row in rows[2:]),
    }


def run_native(stage, case):
    source = stage / "input.md"
    actions = stage / "actions.json"
    source.write_text(case["initial"], encoding="utf-8")
    actions.write_text(json.dumps(markdown.inputs(case), ensure_ascii=False), encoding="utf-8")
    env = os.environ.copy()
    env["K_HOME"] = str(stage / "k-cache")
    env["KOFFICE_APPKIT_SCENARIO"] = "aster-generic-script"
    command = [str(DRIVER), "--gui", "--gui-max-frames", "120",
               "--open", str(source), "--script", str(actions),
               "--width", "1280", "--height", "800", "--locale", "zh-CN"]
    if env.get("KOFFICE_NATIVE_WAIT_FOR_IDLE") == "1":
        wait_for_idle_desktop(15)
    completed = subprocess.run(command, cwd=stage, env=env, capture_output=True,
                               text=True, encoding="utf-8", errors="replace", timeout=60)
    ga.require(completed.returncode == 0,
               f"native matrix process failed for {case['id']}: {completed.stderr[-500:]}")
    windows = re.findall(r"KOFFICE_APPKIT_READY window=(\d+)", completed.stderr)
    ga.require(len(windows) == 1 and int(windows[0]) > 0,
               f"native matrix case did not reach one key window: {case['id']}")
    state = json.loads(completed.stdout)
    text = source.read_text(encoding="utf-8")
    ga.require(state.get("surface") == "markdown"
               and state.get("eventsProcessed") == len(markdown.inputs(case))
               and state.get("path") == str(source)
               and state.get("dirty") is False
               and state.get("mdPromptOpen") is False,
               f"native matrix state mismatch for {case['id']}")
    expected_counts = case["expected"]["counts"]
    if expected_counts:
        actual_counts = table_counts(text)
        if "hr" in expected_counts:
            actual_counts["hr"] = int(text.strip() == "---")
        ga.require(all(actual_counts.get(k) == v for k, v in expected_counts.items()),
                   f"native matrix structure mismatch for {case['id']}")
    else:
        ga.require(text == case["expected"]["markdown"][-1],
                   f"native matrix text mismatch for {case['id']}")
    ga.require(state.get("saveCount") == 1, f"native matrix did not save {case['id']}")
    return state, text


def run(app=APP):
    ga.require(SCOPE == aster_functional.host_scope(), "Markdown matrix evidence requires macOS arm64")
    ga.require(APP.resolve() == app.resolve(), "matrix runner cannot substitute the production binary")
    ga.require(DRIVER.is_file(), "run just gate-native-e2e before native matrix evidence")
    files = ga.sources(ROOT)
    source = ga.canonical(files)
    candidate = aster_functional.identity(SCOPE, source)
    bindings = ga.parse((ROOT / "verification/ga/coverage.json").read_bytes())["bindings"]
    with tempfile.TemporaryDirectory(prefix="aster markdown matrix ", dir=ROOT / "target/verification") as raw:
        stage = Path(raw)
        shutil.copytree(ROOT / "assets", stage / "assets")
        with tempfile.TemporaryDirectory(prefix="aster markdown sdk ", dir=stage) as probe_raw:
            probe = markdown.compile_engine(Path(probe_raw))
            with tempfile.TemporaryDirectory(prefix="aster markdown reference ", dir=stage) as ref_raw:
                selected = matrix_cases(Path(ref_raw))
                for number, (case, plan) in enumerate(selected, 1):
                    with tempfile.TemporaryDirectory(prefix="engine-case-", dir=Path(probe).parent) as engine_raw:
                        engine = markdown.observe_engine(case, probe, Path(engine_raw))
                    history_ok = (engine["history"][0] == case["expected"]["markdown"][0]
                                  and (case["expected"]["counts"]
                                       or engine["history"] == case["expected"]["markdown"]))
                    ga.require(engine["comparison"] not in ("mismatch", "unsupported")
                               and history_ok
                               and engine["saved"] == case["expected"]["saved"],
                               f"SDK matrix oracle mismatch for {case['id']}")
                    _, native_text = run_native(stage, case)
                    binding = bindings[case["id"]]
                    observations = []
                    history_index = 0
                    saved_index = 0
                    for index, (_, kind, expected) in enumerate(plan, 1):
                        if kind == "markdown":
                            observed = {"value": engine["history"][history_index]}
                            history_index += 1
                        elif kind == "saved":
                            observed = {"value": engine["saved"][saved_index]}
                            saved_index += 1
                        else:
                            counts = table_counts(native_text)
                            if expected["selector"] == "hr":
                                counts["hr"] = int(native_text.strip() == "---")
                            observed = {"selector": expected["selector"],
                                        "count": counts[expected["selector"]]}
                        payload = write_json(EVIDENCE / "observations" / case["id"] / str(index), observed)
                        ga.require(observed == binding["assertions"][index - 1]["expected"],
                                   f"matrix observation drift {case['id']} assertion {index}")
                        observations.append({"name": binding["assertions"][index - 1]["name"],
                                             "observed_sha256": ga.digest(payload)})
                    history_complete = (history_index == len(engine["history"])
                                        if not case["expected"]["counts"] else
                                        history_index <= len(engine["history"])
                                        and engine["history"][0] == case["expected"]["markdown"][0])
                    ga.require(history_complete and saved_index == len(engine["saved"]),
                               f"matrix history mapping drift {case['id']}")
                    trace = {
                        "id": case["id"], "scope": SCOPE, "source": source,
                        "candidate": candidate["id"], "artifact": candidate["builds"][SCOPE]["artifact"],
                        "status": "passed", "driver": "native", "real_window": True,
                        "test": TEST, "test_sha256": ga.hash_file(ROOT / TEST),
                        "binding_sha256": ga.canonical(binding),
                        "steps": [f"step-{step['step']}" for step in case["acl"]],
                        "assertions": observations,
                    }
                    write_json(EVIDENCE / "traces" / (case["id"] + ".json"), trace)
                    if number % 25 == 0:
                        print(f"native Markdown matrix {number}/{len(selected)}", flush=True)
    return len(selected)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=APP)
    args = parser.parse_args()
    count = run(args.app)
    print(f"Native Markdown matrix passed {count} serializable scenarios")


if __name__ == "__main__":
    main()
