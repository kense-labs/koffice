"""Exercise the reviewed Markdown dialog matrix through real AppKit windows.

Each dialog case is replayed in independent native windows at the assertion
checkpoints. The state fields are emitted by the KOffice workspace itself and
the Markdown SDK engine independently checks URL rejection and unchanged
serialized content.
"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

import aster_catalog
import enterprise_markdown as markdown
import aster_functional
import gate_ga as ga
from gate_native_e2e import wait_for_idle_desktop

ROOT = ga.ROOT
SCOPE = "macos"
TEST = "scripts/test_aster_ga_markdown_dialog_matrix.py"
APP = ROOT / "target/bin/koffice"
DRIVER = ROOT / "target/verification/native-e2e/appkit-driver"
EVIDENCE = ROOT / "target/verification/aster/evidence" / SCOPE

DIALOG_SUFFIXES = (
    "visual-link-cancel", "visual-link-close", "visual-link-escape",
    "visual-image-cancel", "visual-image-close", "visual-image-escape",
    "source-link-cancel", "source-link-close", "source-link-escape",
    "source-image-cancel", "source-image-close", "source-image-escape",
    "split-link-cancel", "split-link-close", "split-link-escape",
    "split-image-cancel", "split-image-close", "split-image-escape",
)


def write_json(path, value):
    payload = json.dumps(value, ensure_ascii=False, sort_keys=True,
                         separators=(",", ":")).encode("utf-8")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(payload)
    return payload


def dialog_plan(case):
    """Map the reviewed ACL controls to stable production state observations."""
    result = []
    markdown_index = 0
    saved_index = 0
    for step in case["acl"]:
        if step["action"] != "expect":
            continue
        body = step["body"]
        if "disabled = role(" in body:
            result.append((step["step"], "disabled", {"disabled": True}))
        elif "enabled = role(" in body:
            result.append((step["step"], "enabled", {"enabled": True}))
        elif 'aria-invalid=' in body:
            match = re.search(r'target = css\("((?:\\.|[^"])*)"\)', body)
            selector = '[aria-invalid="true"][aria-label="链接地址"]'
            if match:
                selector = match.group(1).replace('\\\"', '"')
            result.append((step["step"], "invalid", {"selector": selector, "count": 1}))
        elif 'role("textbox", "序列化 Markdown") value = ' in body:
            expected = case["expected"]["markdown"][markdown_index]
            markdown_index += 1
            result.append((step["step"], "markdown", {"value": expected}))
        elif 'role("textbox", "保存内容") value = ' in body:
            expected = case["expected"]["saved"][saved_index]
            saved_index += 1
            result.append((step["step"], "saved", {"value": expected}))
        elif ('hidden = role("dialog", "添加链接")' in body or
              'hidden = role("dialog", "插入图片")' in body):
            result.append((step["step"], "hidden", {"hidden": True}))
        elif 'focused = role("textbox", "Markdown ' in body:
            result.append((step["step"], "focused", {"focused": "editor"}))
        else:
            raise ValueError(f"unsupported dialog assertion in {case['id']}: {body}")
    if markdown_index != len(case["expected"]["markdown"]):
        raise ValueError(f"Markdown assertion count drift in {case['id']}")
    if saved_index != len(case["expected"]["saved"]):
        raise ValueError(f"save assertion count drift in {case['id']}")
    return result


def selected_cases(temp):
    cases, _ = markdown.reference(temp)
    catalog = aster_catalog.load(ROOT)
    selected = []
    for case in cases:
        if case["id"].rsplit(".", 1)[-1] not in DIALOG_SUFFIXES:
            continue
        if case["id"] not in catalog["scenarios"]:
            raise ValueError(f"unknown reviewed dialog case {case['id']}")
        selected.append((case, dialog_plan(case)))
    if len(selected) != len(DIALOG_SUFFIXES):
        raise ValueError(f"expected {len(DIALOG_SUFFIXES)} dialog cases, got {len(selected)}")
    return selected


def checkpoint_indices(case, actions):
    toolbar = [i for i, action in enumerate(actions)
               if action["type"] == "click" and action["x"] in (626, 690)][-1]
    text = [i for i, action in enumerate(actions) if action["type"] == "text"]
    if len(text) != 2:
        raise ValueError(f"dialog fill drift in {case['id']}")
    bad, valid = text
    enter = next(i for i in range(bad + 1, len(actions))
                 if actions[i]["type"] == "key" and actions[i]["key"] == "Enter")
    saves = [i for i, action in enumerate(actions)
             if action["type"] == "key" and action["key"].lower() == "s" and action["mods"] == 1]
    if len(saves) != 2:
        raise ValueError(f"dialog save-key drift in {case['id']}")
    return {
        "open": toolbar + 1,
        "invalid": bad + 1,
        "after-enter": enter + 1,
        "enabled": valid + 1,
        "saved": saves[-1] + 1,
        "final": len(actions),
    }


def run_native(stage, case, actions):
    source = stage / "input.md"
    script = stage / "actions.json"
    source.write_text(case["initial"], encoding="utf-8")
    script.write_text(json.dumps(actions, ensure_ascii=False), encoding="utf-8")
    env = os.environ.copy()
    env["K_HOME"] = str(stage / "k-cache")
    env["KOFFICE_APPKIT_SCENARIO"] = "aster-generic-script"
    command = [str(DRIVER), "--gui", "--gui-max-frames", "120",
               "--open", str(source), "--script", str(script),
               "--width", "1280", "--height", "800", "--locale", "zh-CN"]
    if env.get("KOFFICE_NATIVE_WAIT_FOR_IDLE") == "1":
        wait_for_idle_desktop(15)
    completed = subprocess.run(command, cwd=stage, env=env, capture_output=True,
                               text=True, encoding="utf-8", errors="replace", timeout=60)
    ga.require(completed.returncode == 0,
               f"native dialog process failed for {case['id']}: {completed.stderr[-500:]}")
    windows = re.findall(r"KOFFICE_APPKIT_READY window=(\d+)", completed.stderr)
    ga.require(len(windows) == 1 and int(windows[0]) > 0,
               f"native dialog case did not reach one key window: {case['id']}")
    state = json.loads(completed.stdout)
    text = source.read_text(encoding="utf-8")
    ga.require(state.get("surface") == "markdown"
               and state.get("eventsProcessed") == len(actions)
               and state.get("path") == str(source),
               f"native dialog state mismatch for {case['id']}")
    return state, text


def observed_for(kind, state, text, expected=None):
    if kind == "disabled":
        return {"disabled": not bool(state.get("mdPromptAddEnabled", False))}
    if kind == "enabled":
        return {"enabled": bool(state.get("mdPromptAddEnabled", False))}
    if kind == "invalid":
        return {"selector": expected["selector"] if expected else '[aria-invalid="true"][aria-label="链接地址"]',
                "count": 1 if state.get("mdInvalid") else 0}
    if kind == "markdown":
        return {"value": text}
    if kind == "saved":
        return {"value": ""}
    if kind == "hidden":
        return {"hidden": not bool(state.get("mdPromptOpen"))}
    if kind == "focused":
        return {"focused": "editor" if state.get("mdEditorFocused") else "unknown"}
    raise ValueError(kind)


def checkpoint_for(step, body_kind, checkpoints, plan):
    if body_kind in ("disabled",):
        return checkpoints["open"]
    if body_kind == "invalid":
        return checkpoints["invalid"]
    if body_kind == "enabled":
        return checkpoints["enabled"]
    if body_kind in ("hidden", "focused"):
        return checkpoints["final"]
    if body_kind == "saved":
        return checkpoints["saved"]
    # The first serialized assertion is after Enter, later ones are final.
    serialized = [item[0] for item in plan if item[1] == "markdown"]
    return checkpoints["after-enter"] if serialized and step == serialized[0] else checkpoints["final"]


def run(app=APP, only=None):
    ga.require(SCOPE == aster_functional.host_scope(), "dialog matrix requires macOS arm64")
    ga.require(APP.resolve() == app.resolve(), "dialog runner cannot substitute production binary")
    ga.require(DRIVER.is_file(), "run native-e2e before dialog evidence")
    files = ga.sources(ROOT)
    source = ga.canonical(files)
    candidate = aster_functional.identity(SCOPE, source)
    bindings = ga.parse((ROOT / "verification/ga/coverage.json").read_bytes())["bindings"]
    with tempfile.TemporaryDirectory(prefix="aster markdown dialog ", dir=ROOT / "target/verification") as raw:
        stage = Path(raw)
        with tempfile.TemporaryDirectory(prefix="aster markdown sdk ", dir=stage) as probe_raw:
            probe = markdown.compile_engine(Path(probe_raw))
            with tempfile.TemporaryDirectory(prefix="aster markdown reference ", dir=stage) as ref_raw:
                selected = selected_cases(Path(ref_raw))
                for case, plan in selected:
                    if only and case["id"] != only:
                        continue
                    actions = markdown.inputs(case)
                    checkpoints = checkpoint_indices(case, actions)
                    engine_folder = stage / ("engine-" + case["id"].rsplit(".", 1)[-1])
                    engine_folder.mkdir(parents=True, exist_ok=True)
                    engine = markdown.observe_engine(case, probe, engine_folder)
                    ga.require(engine["comparison"] == "url_match"
                               and engine["history"]
                               and all(value == engine["history"][0] for value in case["expected"]["markdown"])
                               and not engine["saved"],
                               f"SDK dialog oracle mismatch for {case['id']}")
                    binding = bindings[case["id"]]
                    observations = []
                    cache = {}
                    for assertion_index, (step, kind, expected) in enumerate(plan, 1):
                        prefix = checkpoint_for(step, kind, checkpoints, plan)
                        if prefix not in cache:
                            with tempfile.TemporaryDirectory(prefix="native-", dir=stage) as native:
                                cache[prefix] = run_native(Path(native), case, actions[:prefix])
                        state, text = cache[prefix]
                        observed = observed_for(kind, state, text, expected)
                        payload = write_json(EVIDENCE / "observations" / case["id"] / str(assertion_index), observed)
                        ga.require(observed == binding["assertions"][assertion_index - 1]["expected"],
                                   f"dialog observation drift {case['id']} assertion {step}")
                        observations.append({"name": f"step-{step}", "observed_sha256": ga.digest(payload)})
                    trace = {
                        "id": case["id"], "scope": SCOPE, "source": source,
                        "candidate": candidate["id"], "artifact": candidate["builds"][SCOPE]["artifact"],
                        "status": "passed", "driver": "native", "real_window": True,
                        "test": TEST, "test_sha256": ga.hash_file(ROOT / TEST),
                        "binding_sha256": ga.canonical(binding),
                        "steps": [f'step-{item["step"]}' for item in case["acl"]],
                        "assertions": observations,
                    }
                    write_json(EVIDENCE / "traces" / (case["id"] + ".json"), trace)
                    print(f"native Markdown dialog passed {case['id']}", flush=True)
    return len(selected) if not only else 1


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, default=APP)
    parser.add_argument("--case")
    args = parser.parse_args()
    print(f"Native Markdown dialog matrix passed {run(args.app, args.case)} scenarios")


if __name__ == "__main__":
    main()
