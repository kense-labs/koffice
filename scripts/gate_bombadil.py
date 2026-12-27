"""Run and independently audit a generated KOffice walk and its Bombadil replay."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile

from bombadil_native import compile_driver
from sdk_build import BASE as SDK_BASE, current as current_sdk
from toolchain import ROOT, TOOLS, binary_hashes, dump_json, require_current_build, sha256_file

VERSION = "0.9.0"
# Official release binaries, also distributed in @antithesishq/bombadil 0.9.0.
RELEASES = {
    ("Darwin", "arm64"): ("aarch64-darwin", "032a89982290e4170f04ef723b8773d452eae7b18e00eeb7c7befb3a1209a837"),
    ("Linux", "aarch64"): ("aarch64-linux", "8e3203b60dd072436373b087e6d6da889460052a0b173ef75400a051bfbd8ba7"),
    ("Linux", "x86_64"): ("x86_64-linux", "8c5d4a2963a2856931f3251630c5627b8b5e84cd1c5f02f0198f6db23c00b7a4"),
}
OUT = ROOT / "target/verification/bombadil"
HEADLESS = OUT.with_name("bombadil-headless")
SPEC = ROOT / "verification/bombadil/koffice.ts"
CATALOG = SPEC.with_name("actions.json")
DRIVER = ROOT / "scripts/bombadil_driver.py"
ROUNDS = 2
TIMEOUT = 600


def check(ok, message):
    if not ok:
        raise RuntimeError(message)


def release():
    key = (platform.system(), platform.machine())
    check(key in RELEASES, f"No verified Bombadil release configured for {key}")
    return RELEASES[key]


def executable():
    asset, expected = release()
    override = os.environ.get("KOFFICE_BOMBADIL")
    path = Path(override).expanduser().resolve() if override else TOOLS / f"bombadil-{VERSION}" / "bombadil"
    if not path.exists() and not override:
        path.parent.mkdir(parents=True, exist_ok=True)
        url = f"https://github.com/antithesishq/bombadil/releases/download/v{VERSION}/bombadil-{asset}"
        with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
            download = Path(tmp) / "bombadil"
            subprocess.run(["curl", "--fail", "--silent", "--show-error", "--location",
                            "--proto", "=https", "--retry", "2", "--max-time", "180", url,
                            "--output", download], check=True)
            check(sha256_file(download) == expected, "Downloaded Bombadil digest mismatch")
            download.chmod(0o755)
            download.replace(path)
    check(path.is_file() and sha256_file(path) == expected, f"Expected verified Bombadil {VERSION} at {path}")
    version = subprocess.check_output([path, "--version"], text=True, timeout=15).strip()
    check(version == f"bombadil {VERSION}", f"Unexpected Bombadil version {version}")
    return path


def inputs():
    current_sdk()
    sources = list((ROOT / "scripts").glob("bombadil_*.py")) + [
        Path(__file__).resolve(), SPEC, CATALOG, SDK_BASE / "build.json", ROOT / "scripts/native/sdk_consumer.c", ROOT / "scripts/native/workspace_events.m",
        ROOT / "verification/fixtures/manifest.json", ROOT / "verification/baseline/markdown-bootstrap.base64",
    ]
    sources += [ROOT / f"scripts/{name}.py" for name in (
        "gate_native_e2e", "gate_e2e", "gate_collaboration", "gate_ab_cli_mcp", "check_format_ranges",
        "generate_fixtures", "toolchain", "gate_sdk", "sdk_cases", "sdk_build", "sdk_walk")]
    fixtures = json.loads((ROOT / "verification/fixtures/manifest.json").read_text(encoding="utf-8"))
    sources.extend(ROOT / row["path"] for kind in ("docx", "xlsx", "pptx", "md", "pdf") for row in fixtures[kind])
    return {str(p.relative_to(ROOT)): sha256_file(p) for p in sorted(sources)}


def inventory(headless=False):
    groups = json.loads(CATALOG.read_text(encoding="utf-8"))
    names = [name for actions in groups.values() for name in actions]
    check(set(groups) == {"editors", "native", "tabs", "rooms", "protocol", "files", "sdk", "ai"}
          and {"ai.contract", "ai.report"} <= set(groups["ai"])
          and all(groups.values()) and len(set(names)) == len(names), "Missing or duplicate test coverage")
    return sorted(set(names) - set(groups["native"])) if headless else sorted(names)


def read_trace(tool, path):
    output = subprocess.check_output([tool, "trace", "--json", path], text=True, timeout=60)
    return [json.loads(line)["metadata"] for line in output.splitlines()]


def audit(rows, headless=False):
    names = inventory(headless)
    check(len(rows) == ROUNDS * len(names) + 1, "Incomplete Bombadil trace")
    counts = Counter(dict.fromkeys(names, 0))
    previous = 0
    outcomes = []
    for index, row in enumerate(rows):
        state = row["state"]
        check(row["violations"] == [] and state["failure"] is None and not row.get("not_applied")
              and row.get("settled", True) and state["steps"] == index and state["rounds"] == ROUNDS,
              f"Failed or unacknowledged transition at step {index}")
        if index == 0:
            check(row["action"] is None and state["last"] is None, "Expected initial observation")
        else:
            action = row["action"]["Office"]
            name, value = action["name"], action["value"]
            turn = (index - 1) // len(names)
            check(name in counts and counts[name] == turn and type(value) is int and value // 5 == turn % 2
                  and row.get("action_taken") and action == state["last"], f"Unexpected step {index}: {action}")
            counts[name] += 1
            result = state["observed"]
            check(result, f"No application observation for {name}")
            if name.startswith(("sdk.", "ai.")):
                group, kind = name.split(".")
                check(result["kind"] == kind and result["value"] == value
                      and result["mode"] == ("embed" if group == "sdk" else "ai")
                      and result["rendered"] is (group == "sdk")
                      and result["dirty"] is False and result["readOnly"] is True and result["revision"] == 0
                      and result["before_sha256"] != result["after_sha256"]
                      and (result["rotation"] == (value % 3 + 1) * 90 if kind == "pdf" else result["matches"] == 1),
                      f"Invalid SDK effect at step {index}")
            if name in ("ai.contract", "ai.report"):
                expected = dict(tenant=f"org-{value % 2}", document=f"{name[3:]}-{value}",
                                actor=f"assistant-{value}", reviewer=f"reviewer-{value}",
                                legacy=-8, wrongReviewer=-8, changedDigest=-8, blocked=-12, replay=-5,
                                applied=1, approved=True, preview_sha256=result["after_sha256"])
                if name == "ai.contract":
                    expected["clause"] = f"合同金额 {125 + value} 元，已核准 <甲&乙>。"
                else:
                    expected.update(amount=125 + value, formula="A1*3", total=(125 + value) * 3)
                check(re.fullmatch("[0-9a-f]{64}", str(result["after_sha256"]))
                      and all(result.get(k) == v and type(result[k]) is type(v) for k, v in expected.items()),
                      f"Invalid assigned review at step {index}")
            if name.startswith("room."):
                check(result["previous"] == previous, "Acknowledged room history is discontinuous")
                previous = result["revision"]
            # Window IDs and ZIP input timestamps vary. Keep the review preview
            # hash so replay must also reproduce the approved bytes exactly.
            semantic = {k: v for k, v in result.items() if k not in ("window", "before_sha256", "after_sha256")}
            outcomes.append((action, semantic))
        check(state["counts"] == dict(counts), f"Bad coverage counters at step {index}")
    return outcomes


def execute(tool, native, directory, name, *, reproduce=None, negative=False):
    trace = directory / f"{name}.bin"
    log = directory / f"{name}.log"
    command = [tool, "external", "test", "--specification", SPEC, "--output-path", trace,
               "--exit-on-violation", "--time-limit", f"{TIMEOUT}s"]
    if reproduce:
        command.extend(["--reproduce", reproduce])
    mode = ["--native", native] if native else ["--headless", directory]
    command.extend(["--", sys.executable, DRIVER, *mode, "--rounds", str(ROUNDS)])
    if negative:
        command.append("--negative")
    env = os.environ.copy()
    for key in ("KOFFICE_ROOM_TOKEN", "KOFFICE_RELEASE_SEED_HEX", "KOFFICE_APPKIT_SCENARIO", "KOFFICE_TEST_VALUE"):
        env.pop(key, None)
    print(f"Bombadil {name}  {trace}", flush=True)
    with log.open("w") as output:
        run = subprocess.run(command, cwd=ROOT, env=env, stdout=output, stderr=subprocess.STDOUT, timeout=TIMEOUT + 60)
    if run.returncode != (2 if negative else 0):
        print(log.read_text(encoding="utf-8", errors="replace")[-1800:], file=sys.stderr)
        raise RuntimeError(f"{name} failed with status {run.returncode}. Inspect {log} and {trace}")
    return read_trace(tool, trace)


def check_report(report, *, headless=False):
    names = inventory(headless)
    out = HEADLESS if headless else OUT
    check(report.get("ok") is True and report.get("gate") == out.name
          and report.get("version") == VERSION and report.get("tool_sha256") == release()[1]
          and report.get("inputs") == inputs() and report.get("binaries") == binary_hashes()
          and report.get("coverage") == dict.fromkeys(names, ROUNDS)
          and report.get("steps") == report.get("replayed") == ROUNDS * len(names)
          and report.get("negative_control") == "savedAndReopened",
          "Missing, incomplete or stale Bombadil verification")
    for name in ("walk", "replay", "negative"):
        artifact = report["traces"][name]
        path = (out / artifact["file"]).resolve()
        check(path.parent.parent == out.resolve() and path.name == name + ".bin" and path.is_file()
              and sha256_file(path) == artifact["sha256"], f"Missing or changed Bombadil {name} trace")


def run_gate(tool, reproduce, headless=False):
    out = HEADLESS if headless else OUT
    require_current_build()
    check(sys.platform == "darwin", "Native Bombadil actions currently require the macOS AppKit backend")
    directory = Path(tempfile.mkdtemp(prefix="reproduce-" if reproduce else "run-", dir=out))
    report = dict(gate=out.name, ok=False, version=VERSION, tool_sha256=sha256_file(tool),
                  inputs=inputs(), binaries=binary_hashes(), directory=directory.name)
    with tempfile.TemporaryDirectory(dir=directory) as tmp:
        native = None if headless else compile_driver(Path(tmp) / "app")
        if native:
            report["driver_sha256"] = sha256_file(native)
        if reproduce:
            # Diagnostic replay never creates or replaces a passing gate report.
            rows = execute(tool, native, directory, "reproduced", reproduce=reproduce)
            check(len(rows) == len(read_trace(tool, reproduce)), "Replay ended before the recorded sequence")
            print(f"Replayed {len(rows)-1} recorded actions")
            return
        negative = execute(tool, native, directory, "negative", negative=True)
        check(len(negative) == 2 and negative[-1]["state"]["failure"] is None and
              [v["name"] for v in negative[-1]["violations"]] == ["savedAndReopened"],
              "Bombadil did not detect a dirty reopened file in the mutation control")
        report["negative_control"] = "savedAndReopened"
        walk = audit(execute(tool, native, directory, "walk"), headless)
        replay = audit(execute(tool, native, directory, "replay", reproduce=directory / "walk.bin"), headless)
        for step, (expected, actual) in enumerate(zip(walk, replay), 1):
            check(expected == actual, f"Different application result when replaying step {step} ({expected[0]})")
        report.update(steps=len(walk), replayed=len(replay), coverage=Counter(op["name"] for op, _ in walk))
    report["traces"] = {}
    for key in ("walk", "replay", "negative"):
        trace = directory / f"{key}.bin"
        report["traces"][key] = dict(file=str(trace.relative_to(out)), sha256=sha256_file(trace))
    require_current_build()
    report["ok"] = True
    check_report(report, headless=headless)
    dump_json(out / "report.json", report)
    print(f"Bombadil passed {len(report['coverage'])} actions, {len(walk)} generated steps and {len(replay)} replayed")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--install", action="store_true")
    parser.add_argument("--reproduce", type=Path)
    parser.add_argument("--headless", action="store_true", help="Separate diagnostic report without native window actions")
    args = parser.parse_args()
    out = HEADLESS if args.headless else OUT
    out.mkdir(parents=True, exist_ok=True)
    gate = not args.install and not args.reproduce
    if gate:
        (out / "report.json").unlink(missing_ok=True)
    try:
        tool = executable()
        if args.install:
            print(tool)
            return
        run_gate(tool, args.reproduce.resolve() if args.reproduce else None, args.headless)
    except Exception as error:
        if gate:
            dump_json(out / "report.json", dict(gate=out.name, ok=False, error=str(error)))
        raise SystemExit(f"Bombadil failed: {error}") from error


if __name__ == "__main__":
    main()
