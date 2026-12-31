"""Run one reviewed Aster DOCX journey through a real AppKit window.

The default command is a self-check. ``--emit-evidence`` additionally writes
one diagnostic trace and four independently parsed observations under the
local Aster evidence directory. It never writes a signing key or marks a GA
receipt as verified.
"""
import argparse
import json
import shutil
import subprocess
import tempfile
from pathlib import Path
from zipfile import ZipFile

from bombadil_native import environment
from gate_native_e2e import build_driver, run, run_driver
import generate_fixtures as fixtures
import gate_ga as ga
from aster_functional import identity
from toolchain import ROOT, require_current_build, sha256_file, tool_env

KEY = "scenario.editors-journeys.document-edit-history-docx"
TEST_PATH = "scripts/test_aster_native_docx_journey.py"
EXPECTED_ORIGINAL = "新项目方案"
EXPECTED_EDITED = "Aster Document"
STEPS = [
    "open", "ready", "focus-document", "select-document", "replace-document",
    "edited", "undo", "original-restored", "redo", "edit-restored",
    "export-reopen", "reopened", "docx-text-preserved", "document",
]
ASSERTIONS = ["edited", "original-restored", "edit-restored", "docx-text-preserved"]
EXPECTED = {
    "edited": {"text": EXPECTED_EDITED, "disk_text": EXPECTED_EDITED, "saved": True, "save_count": 1},
    "original-restored": {"text": EXPECTED_ORIGINAL, "disk_text": EXPECTED_ORIGINAL,
                          "disk_unchanged": True, "dirty": False},
    "edit-restored": {"text": EXPECTED_EDITED, "disk_text": EXPECTED_EDITED, "saved": True, "save_count": 1},
    "docx-text-preserved": {"text": EXPECTED_EDITED, "disk_text": EXPECTED_EDITED,
                            "reopened": True, "undo_depth": 0},
}


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def docx_text(path):
    with ZipFile(path) as archive:
        raw = archive.read("word/document.xml")
    import xml.etree.ElementTree as ET
    root = ET.fromstring(raw)
    return "".join(node.text or "" for node in root.iter() if node.tag.endswith("}t"))


def run_phase(driver, stage, phase):
    path = stage / f"{phase}.docx"
    fixtures.make_docx(path, [EXPECTED_ORIGINAL])
    before = path.read_bytes()
    env = environment(stage)
    env["KOFFICE_APPKIT_SCENARIO"] = "aster-docx-journey"
    env["KOFFICE_ASTER_DOCX_PHASE"] = phase
    state_path = stage / f"{phase}.state.json"
    proc = run_driver(
        [driver, "--gui", "--gui-max-frames", "260", "--output-state", state_path, "--open", path],
        stage, env, 90,
    )
    marker = f"KOFFICE_APPKIT_ASTER_DOCX window="
    require(marker in proc.stderr and "KOFFICE_APPKIT_READY window=" in proc.stderr,
            f"AppKit marker missing for {phase}: {proc.stderr[-800:]}")
    state = json.loads(proc.stdout)
    text = docx_text(path)
    if phase == "original":
        require(path.read_bytes() == before and text == EXPECTED_ORIGINAL and not state["dirty"],
                f"undo did not restore original DOCX: bytes_same={path.read_bytes() == before} text={text!r} expected={EXPECTED_ORIGINAL!r} state={state}")
    else:
        require(text == EXPECTED_EDITED and not state["dirty"] and state["saveCount"] == 1,
                f"native {phase} save mismatch: {state} text={text!r}")
    return state, text, before, path.read_bytes()


def run_journey():
    require_current_build()
    with tempfile.TemporaryDirectory(prefix="aster-docx-native-", dir=ROOT / "target/verification/native-e2e") as tmp:
        stage = Path(tmp).resolve()
        shutil.copytree(ROOT / "assets", stage / "assets")
        env = environment(stage)
        driver = build_driver(stage, env)
        original_state, original_text, original_bytes, original_after = run_phase(driver, stage, "original")
        edited_state, edited_text, _, edited_bytes = run_phase(driver, stage, "edited")
        restored_state, restored_text, _, restored_bytes = run_phase(driver, stage, "restored")
        reopened = json.loads(run([ROOT / "target/bin/koffice", "--gui", "--gui-max-frames", "6",
                                   "--open", stage / "restored.docx"], stage, env, 60).stdout)
        require(reopened["ok"] and not reopened["dirty"] and reopened["undoDepth"] == 0,
                f"production reopen mismatch: {reopened}")
        require(original_after == original_bytes and edited_text == restored_text == EXPECTED_EDITED,
                "independent DOCX observations diverged")
        observations = {
            "edited": {"text": edited_text, "disk_text": docx_text(stage / "edited.docx"),
                        "saved": not edited_state["dirty"], "save_count": edited_state["saveCount"]},
            "original-restored": {"text": original_text, "disk_text": docx_text(stage / "original.docx"),
                                  "disk_unchanged": original_after == original_bytes,
                                  "dirty": original_state["dirty"]},
            "edit-restored": {"text": restored_text, "disk_text": docx_text(stage / "restored.docx"),
                              "saved": not restored_state["dirty"], "save_count": restored_state["saveCount"]},
            "docx-text-preserved": {"text": docx_text(stage / "restored.docx"),
                                    "disk_text": docx_text(stage / "restored.docx"),
                                    "reopened": bool(reopened["ok"]),
                                    "undo_depth": reopened["undoDepth"]},
        }
        for name, expected in EXPECTED.items():
            require(observations[name] == expected,
                    f"independent oracle mismatch {name}: {observations[name]} != {expected}")
        return observations


def emit_evidence(observations):
    source_files = ga.sources(ROOT)
    source = ga.canonical(source_files)
    candidate = identity("macos", source)
    binding = ga.parse((ROOT / "verification/ga/coverage.json").read_bytes())["bindings"][KEY]
    base = ROOT / "target/verification/aster/evidence/macos"
    trace_dir = base / "traces"
    obs_root = base / "observations" / KEY
    trace_dir.mkdir(parents=True, exist_ok=True)
    obs_root.mkdir(parents=True, exist_ok=True)
    assertion_rows = []
    for index, name in enumerate(ASSERTIONS, 1):
        path = obs_root / str(index)
        path.write_text(json.dumps(observations[name], ensure_ascii=False, sort_keys=True, separators=(",", ":")), encoding="utf-8")
        assertion_rows.append({"name": name, "observed_sha256": sha256_file(path)})
    trace = {
        "id": KEY,
        "scope": "macos",
        "source": source,
        "candidate": candidate["id"],
        "artifact": candidate["builds"]["macos"]["artifact"],
        "status": "passed",
        "test": TEST_PATH,
        "test_sha256": sha256_file(ROOT / TEST_PATH),
        "binding_sha256": ga.canonical(binding),
        "steps": STEPS,
        "driver": "native",
        "real_window": True,
        "assertions": assertion_rows,
    }
    trace_path = trace_dir / f"{KEY}.json"
    trace_path.write_text(json.dumps(trace, ensure_ascii=False, sort_keys=True, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"trace": str(trace_path), "source": source, "candidate": candidate["id"],
                      "artifact": candidate["builds"]["macos"]["artifact"], "assertions": assertion_rows},
                     ensure_ascii=False, indent=2))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--emit-evidence", action="store_true")
    args = parser.parse_args()
    observations = run_journey()
    if args.emit_evidence:
        emit_evidence(observations)
    else:
        print(json.dumps(observations, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
