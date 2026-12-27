"""Check workspace rejection boundaries and export of unsaved document text."""
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from bombadil_native import FIXTURES
from gate_collaboration import GUI, SAVE, check, workspace_state
from toolchain import ROOT, sha256_file


class Files:
    def __init__(self, work):
        self.work = work

    def actions(self):
        return ["files." + ext for ext in FIXTURES] + ["files.export"]

    def step(self, name, value):
        with tempfile.TemporaryDirectory(dir=self.work) as folder:
            return self._exercise(Path(folder), name.split(".")[1], value)

    def _exercise(self, folder, action, value):
        ext = ("docx" if value >= 5 else "md") if action == "export" else action
        source = folder / f"未保存 {value}.{ext}"
        shutil.copyfile(ROOT / "verification/fixtures" / ext / FIXTURES[ext], source)
        other = folder / "已打开.pdf"
        shutil.copyfile(ROOT / "verification/fixtures/pdf/page_01.pdf", other)
        opened = [other, source] if ext == "md" else [source]
        baseline = [sha256_file(p) for p in opened]
        initial = workspace_state(source)
        script = folder / "actions.json"
        output = folder / "state.json"
        exported = folder / "预览.pdf"
        marker = f"draft-{value}-only"
        draft = dict(action="type_text", text=marker)
        if ext == "xlsx":
            draft = dict(action="set_cell", row=3, col=0, text=marker)
        cases = {
            "docx": (dict(action="select_text", paragraph=2, start=500+value), "invalid_selection"),
            "xlsx": (dict(action="fill_range", row=0, col=0, rows=32, cols=33+value, text="88"), "invalid_range"),
            "pptx": (dict(action="select_slide", index=initial["deckSlides"]+value), "invalid_slide"),
            "pdf": (dict(action="rotate_pdf", delta=value+1), "invalid_edit"),
            "md": (dict(action="export_pdf", output=str(other)), "export_over_open_file"),
            "export": (dict(action="export_pdf", output=str(exported)), None),
        }
        attempt, error = cases[action]
        # A queued Save after an invalid action must never flush the draft.
        operations = [draft, attempt] + ([SAVE] if error else [])
        script.write_text(json.dumps(operations), encoding="utf-8")
        command = [GUI]
        for path in opened:
            command.extend(["--open", path])
        proc = subprocess.run(command + ["--script", script, "--output-state", output], cwd=ROOT,
                              text=True, capture_output=True, timeout=45)
        unchanged = [sha256_file(p) for p in opened] == baseline
        check(unchanged and workspace_state(source) == initial, f"{action} modified an open source")
        result = dict(unchanged=unchanged, returncode=proc.returncode, state_written=output.exists())
        if error:
            match = re.search(r"scripted UI journey execution failed \((\w+)\)", proc.stderr)
            observed = match.group(1) if match else ""
            check(proc.returncode == 1 and observed == error and not output.exists() and not exported.exists(),
                  f"Unexpected rejection for {action}: {proc.stderr[-300:]}")
            return dict(result, rejected=observed)
        check(proc.returncode == 0 and output.exists(), f"Draft export failed: {proc.stderr[-300:]}")
        state = json.loads(output.read_text(encoding="utf-8"))
        pdf = exported.read_bytes()
        check(pdf.startswith(b"%PDF-") and pdf.rstrip().endswith(b"%%EOF") and
              any(marker.encode() in line and b" Tj" in line for line in pdf.splitlines()),
              "Export did not include draft text in an active text operator")
        offset = int(pdf.rsplit(b"startxref", 1)[1].split()[0])
        check(pdf[offset:].startswith(b"xref"), "Exported PDF has an invalid xref pointer")
        fresh = workspace_state(exported)
        return dict(result, dirty=state["dirty"], saves=state["saveCount"], size=len(pdf),
                    reported=state["lastPdfExportBytes"], pages=fresh["pdfPages"], surface=fresh["surface"])
