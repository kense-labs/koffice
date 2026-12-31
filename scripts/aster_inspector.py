"""Drive an AppKit document inspector with real KOffice previews and edits."""
from concurrent.futures import ThreadPoolExecutor
import shutil
import subprocess

import aster_journeys as j
from aster_pdf_journeys import reference_file, reference_pdf, key
from aster_studio import request
from gate_ga import require
from gate_native_e2e import wait_for_idle_desktop, OUT
from toolchain import ROOT, aster_office_baseline
import test_word_fonts as fonts

SOURCE = ROOT / "scripts/native/inspector.m"
CASES = ("base-control-layout", "picker-search-and-nested-escape", "merge-file-upload-and-undo")


def exercise(row, root, exe):
    pdf = row["suite"] == "pdf-journeys"
    if pdf:
        path = root / "quality.pdf"
        original, inspect = reference_pdf(row, path)
        raw = reference_file(row, "public/merge.pdf")
        (root / "merge.pdf").write_bytes(raw)
        (root / "other.pdf").write_bytes(original)
    else:
        path = fonts.fixture(aster_office_baseline(), root)
    frame = root / "preview.png"

    def render(actions):
        state = j.desktop([path], actions, capture=frame)
        require(not state["dirty"] and frame.is_file(), "failed to render saved document")
        return state

    render([])
    wait_for_idle_desktop(15)
    with subprocess.Popen([exe, path.suffix[1:]], cwd=root, text=True, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as proc:
        def send(action, **data):
            return request(proc, action, **data)

        try:
            if pdf:
                return merge(path, send, render, original, raw, inspect)
            require(send("refresh")["ready"], "missing document preview")
            if row["name"] == "base-control-layout":
                with ThreadPoolExecutor(max_workers=1) as worker:
                    pending = worker.submit(render, [fonts.SELECT])
                    dialog = send("owner")
                    require(dialog["dialog"] and dialog["idle"] and dialog["pickerHeight"] > 0,
                            "missing format controls")
                    focused = send("field")
                    shutil.copyfile(root / "base-controls.png", OUT / "base-controls.png")
                    pending.result()
                    require(not send("refresh")["disabled"], "Apply never became available")
                return {"pending-disabled": bool(dialog["disabled"]),
                        "pending-preserves-target": dialog["pendingSize"] == dialog["idleSize"],
                        "text-field-and-picker-height": dialog["nameHeight"] == dialog["pickerHeight"],
                        "field-reachable": bool(dialog["reachable"]), "field-focus": bool(focused["fieldFocus"])}
            return picker(row, path, send, render)
        finally:
            proc.stdin.close()
            try:
                require(proc.wait(5) == 0, "inspector failed")
            except subprocess.TimeoutExpired:
                proc.kill()
                raise


def picker(row, path, send, render):
    require(len(send("font")["matches"]) > 1, "font menu did not open")
    query = j.value(row, "search-by-keyword")
    filtered = send("search", value=query)
    require(filtered["query"] == query and "Sans serif" in filtered["matches"], "missing matching font")
    chosen = send("enter")
    state = render([fonts.SELECT, fonts.click(223, 52), fonts.commit(chosen["query"]), fonts.key("Enter"), j.SAVE])
    families = j.xml(path, fonts.DOC).findall(".//" + fonts.WORD + "rFonts")
    require(state["saveCount"] == 1 and families and
            all(f.get(fonts.WORD+"ascii") == fonts.CHINESE for f in families), "incorrect saved font")
    require(send("refresh")["ready"] and send("owner")["dialog"], "missing format dialog")
    nested = send("nested")
    first = send("escape")
    last = send("escape")
    return {"one-suggestion": len(filtered["matches"]), "chosen": chosen["output"],
            "picker-closed": not chosen["menu"], "trigger-focus": bool(chosen["triggerFocus"]),
            "menu-visible": bool(nested["menu"] and nested["matches"]), "menu-closed": not first["menu"],
            "dialog-retained": bool(first["dialog"]), "nested-trigger-focus": bool(first["nestedFocus"]),
            "dialog-closed": not last["dialog"], "return-to-owner": bool(last["ownerFocus"])}


def merge(path, send, render, original, raw, inspect):
    def refresh(widths):
        pages = inspect()
        observed = ",".join(str(page["width"]) for page in pages)
        ui = send("refresh", widths=observed)
        require(ui["ready"] and ui["output"] == widths and j.reopen(path)["pdfPages"] == len(pages),
                "unexpected page order or unavailable PDF organizer")
        return ",".join(str(page["rotation"]) for page in pages)

    refresh("420,421,422")
    require(send("owner")["dialog"], "organizer failed to open")
    selected = send("file", name="merge.pdf")
    require(not selected["dialog"] and selected["file"] == "merge.pdf", "incorrect upload")
    upload = path.with_name(selected["file"])
    require(not upload.is_symlink() and upload.read_bytes() == raw, "unexpected file")
    actions = [dict(action="merge_pdf", path=str(upload)), j.SAVE]
    render(actions)
    rotations = refresh("420,777,421,422")
    require(not send("undo")["file"], "undo not dispatched")
    # The desktop script runner starts a fresh process. Rebuild its exact edit
    # history before dispatching Cmd+Z, then inspect the second physical save.
    path.write_bytes(original)
    state = render(actions + [key("z", 1), j.SAVE])
    require(state["saveCount"] == 2 and path.read_bytes() == original and upload.read_bytes() == raw,
            "undo did not restore both inputs")
    return {"merged-page-rotation-preserved": rotations, "original-rotations": refresh("420,421,422")}
