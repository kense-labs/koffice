"""Native UI transitions for Bombadil. Only the test copy posts local NSEvents."""
import json
import re
import shutil
from pathlib import Path

from gate_collaboration import verify_notes, workspace_state
from gate_e2e import check_pdf_revision
from gate_native_e2e import DRIVER, OUT, build_driver, document_text, require, run_driver, worksheet
from toolchain import ROOT, sha256_file, tool_env

FIXTURES = {"docx": "doc_01.docx", "xlsx": "sheet_01.xlsx", "pptx": "deck_01.pptx",
            "pdf": "page_01.pdf", "md": "note_01.md"}


def environment(stage):
    env = tool_env()
    env.pop("KOFFICE_ROOM_TOKEN", None)
    env["HOME"] = env["CFFIXED_USER_HOME"] = str(stage)
    env["K_HOME"] = str(ROOT / "target/verification/native-e2e/k-cache")
    return env


def compile_driver(stage):
    stage.mkdir()
    shutil.copytree(ROOT / "assets", stage / "assets")
    report = OUT / "report.json"
    cached = OUT / "appkit-driver"
    if report.is_file() and cached.is_file():
        source = json.loads(report.read_text(encoding="utf-8"))
        if (source.get("ok") is True and source.get("driver_source_sha256") == sha256_file(DRIVER)
                and source.get("build_manifest") == sha256_file(ROOT / "target/bin/build.json")
                and source.get("driver_builder") == sha256_file(ROOT / "scripts/gate_native_e2e.py")
                and source.get("driver_sha256") == sha256_file(cached)):
            executable = stage / "koffice"
            shutil.copy2(cached, executable)
            require(sha256_file(executable) == source["driver_sha256"], "Native driver changed during copy")
            return executable
    return build_driver(stage, environment(stage))


class Native:
    def __init__(self, work: Path, driver: Path):
        self.work = work / "native"
        self.work.mkdir()
        self.driver = driver
        self.turn = 0

    def actions(self):
        return ["native." + ext for ext in FIXTURES]

    def step(self, name, value):
        self.turn += 1
        ext = name.split(".")[1]
        source = ROOT / "verification/fixtures" / ext / FIXTURES[ext]
        doc = self.work / f"{self.turn}.{ext}"
        if ext == "md":
            doc.write_bytes(b"# Native\n")
        else:
            shutil.copyfile(source, doc)
        stage = self.driver.parent
        env = environment(stage)
        env.update(KOFFICE_APPKIT_SCENARIO="bombadil-" + ext, KOFFICE_TEST_VALUE=str(value))
        args = [self.driver, "--open", doc, "--gui", "--gui-max-frames", "100"]
        if ext == "pdf":
            # The desktop keyboard adds the annotation after a scripted rotation.
            setup = self.work / "rotate.json"
            setup.write_text('[{"action":"rotate_pdf","delta":90}]', encoding="utf-8")
            args.extend(["--script", setup])
        proc = run_driver(args, stage, env, 60)
        hit = re.findall(r"KOFFICE_BOMBADIL window=(\d+) value=(\d+)", proc.stderr)
        require(len(hit) == 1 and int(hit[0][0]) > 0 and int(hit[0][1]) == value,
                f"{name} did not reach a real key window")
        state = json.loads(proc.stdout)
        marker = "abcdefghij"[value]
        persisted = doc.read_bytes()
        if ext == "docx":
            before, after = document_text(source), document_text(doc)
            # The selected letter may be serialized as its own text run.
            original, changed = "".join(before), "".join(after)
            start = len(before[0])
            positions = [i for i, (x, y) in enumerate(zip(original, changed)) if x != y]
            require(len(original) == len(changed) and len(positions) == 1
                    and start <= positions[0] < start + len(before[1]) and changed[positions[0]] == marker,
                    f"Shift selection did not replace a single character in paragraph two: {after}")
        elif ext == "xlsx":
            coord = f"{'ABCDE'[value % 5]}{4 + value // 5}"
            require(worksheet(doc) == {**worksheet(source), coord: marker}, f"Grid hit missed {coord}")
        elif ext == "md":
            require(persisted == f"# Native\n{marker}\n".encode(), "Markdown undo/redo changed the input")
        elif ext == "pptx":
            verify_notes(doc, expected=marker)
        else:
            check_pdf_revision(source.read_bytes(), persisted, marker)

        # Reopen with the shipping KOffice binary, never the injected test build.
        fresh = workspace_state(doc)
        require(fresh["surface"] == state["surface"] and doc.read_bytes() == persisted,
                f"{name} changed on reopen")
        if ext == "pdf":
            require(fresh["pdfRotation0"] == 90 and fresh["pdfAnnotations"] == 1, "PDF annotation lost")
        if ext == "pptx":
            require(fresh["noteBytes"] == 1, "Presenter note lost")
        return dict(window=int(hit[0][0]), surface=state["surface"], saved_dirty=state["dirty"],
                    save_count=state["saveCount"], undo_depth=state["undoDepth"], redo_depth=state["redoDepth"],
                    reopened=fresh["ok"], reopen_dirty=fresh["dirty"], reopen_undo_depth=fresh["undoDepth"],
                    reopen_redo_depth=fresh["redoDepth"], reopen_save_count=fresh["saveCount"])
