"""Local PDF projections. No browser focus, PDFium or host callbacks are inferred."""
import json
import subprocess

from test_pdf_desktop import click, text
from toolchain import ASTER_ROOT


def reference_file(row, name):
    return subprocess.check_output(["git", "show", f"{row['source_revision']}:packages/office/tests/e2e/{name}"],
                                   cwd=ASTER_ROOT, timeout=30)


def reference_pdf(row, path):
    # Only load the reference data factory and structure reader. The viewer and
    # React host remain outside this projection.
    harness = reference_file(row, "pdfHarness.tsx").decode()
    source = harness.splitlines()[0] + "\n" + harness[harness.index("const fixture ="):harness.index("function PdfHarness()")]

    def execute(script, file):
        return subprocess.check_output(["bun", "-e", source + "\n" + script, str(file)],
                                       cwd=ASTER_ROOT / "packages/office", timeout=30)

    execute("await Bun.write(Bun.argv[1], await fixture);", path)

    def read(file=path):
        return json.loads(execute("console.log(JSON.stringify(await inspectPdf(Bun.file(Bun.argv[1]))));", file))

    return path.read_bytes(), read


def key(name, mods=0):
    # Use KGPUI event masks throughout (Cmd=1, Shift=4).
    return dict(action="input", type="key", key=name, mods=mods)


def project(row, directory, desktop, reopen, require):
    name = row["name"]
    path = directory / "quality.pdf"
    source, structure = reference_pdf(row, path)
    save = dict(action="save")
    undo = key("z", 1)
    redo = key("z", 5)
    organize = click(234)

    def run(actions, *, fresh=True):
        if fresh:
            path.write_bytes(source)
        state = desktop([path], actions)
        require(not state["dirty"], f"Unexpected dirty state in {name}")
        return state

    def sequence(index):
        return ",".join(str(page[index]) for page in structure())

    if name == "navigation-save-reopen":
        state = run([click(1040), save])
        require(state["saveCount"] == 1 and path.read_bytes() == source and
                reopen(path)["pdfPages"] == 3, "Page navigation changed source")
        return {"page-two": str(state["pdfPage"]), "source-widths": sequence("width")}
    if name == "rotation-undo-redo-file-fidelity":
        rotate = [organize, click(630, 180), save]
        run(rotate)
        require(sequence("rotation") == "90,90,180", "Rotation not persisted")
        run(rotate + [undo, save])
        require(path.read_bytes() == source, "Undo changed original")
        state = run(rotate + [undo, save, redo, save])
        require(sequence("rotation") == "90,90,180", "Redo lost rotation")
        return {"page-order-and-sizes": sequence("width"), "three-real-saves": str(state["saveCount"])}
    if name == "page-reorder-file-fidelity":
        first = run([organize, click(641, 141), save])
        require(sequence("width") == "421,420,422", "Reorder not persisted")
        rotations = sequence("rotation")
        second = run([save], fresh=False)
        require(sequence("width") == "421,420,422", "Reopen lost page order")
        return {"rotations-follow-pages": rotations, "two-saves": str(first["saveCount"] + second["saveCount"])}
    if name == "page-deletion-and-undo":
        delete = [organize, click(742, 100), click(744, 142), key("Enter"), save]
        run(delete)
        remaining = sequence("rotation")
        run(delete + [undo, save])
        return {"surviving-rotations": remaining, "all-rotations-restored": sequence("rotation")}
    if name == "blank-page-insertion-and-undo":
        insert = [organize, click(640, 222), save]
        run(insert)
        pages = structure()
        require(len(pages) == 4 and round(pages[1]["width"]) == 595 and round(pages[1]["height"]) == 842,
                "Unexpected blank page count or size")
        rotations = sequence("rotation")
        run(insert + [undo, save])
        return {"rotations-preserved": rotations, "original-rotations": sequence("rotation")}
    if name == "search-navigation-and-clear":
        actions = [key("f", 1), text("Alpha"), key("Enter")]
        result = {}
        for label, event in (("second-page", click(847)), ("first-page", click(825)), ("last-page", click(825))):
            actions.append(event)
            state = run(actions)
            require(state["pdfMatches"] == 3 and path.read_bytes() == source, "Unexpected search output")
            result[label] = str(state["pdfPage"])
        state = run(actions + [click(800)])
        require(state["pdfQueryBytes"] == state["pdfMatches"] == 0 and path.read_bytes() == source,
                "Search did not clear or wrote to disk")
        return {**result, "query-cleared": "", "no-write": str(state["saveCount"])}

    if name in {"page-extraction-file-fidelity", "page-splitting-file-fidelity"}:
        split = name == "page-splitting-file-fidelity"
        state = run([dict(action="split_pdf_after_page" if split else "extract_pdf_page")])
        require(path.read_bytes() == source and reopen(path)["pdfPages"] == 3, "Source changed on export")
        files = sorted(directory.glob("quality-*.pdf"))
        require(len(files) == (2 if split else 1), "Wrong number of exported files")
        outputs = [dict(name=file.name, pages=structure(file)) for file in files]
        return {"both-physical-output-files" if split else "physical-extracted-page": outputs,
                "source-untouched" if split else "original-source-untouched": str(state["saveCount"])}
    if name == "merge-file-upload-and-undo":
        incoming = directory / "merge.pdf"
        raw = reference_file(row, "public/merge.pdf")
        incoming.write_bytes(raw)
        merge = [dict(action="merge_pdf", path=str(incoming)), save]
        run(merge)
        require(sequence("width") == "420,777,421,422", "Unexpected merged page order")
        rotations = sequence("rotation")
        run(merge + [undo, save])
        require(incoming.read_bytes() == raw and path.read_bytes() == source, "Merge undo changed an input")
        return {"merged-page-rotation-preserved": rotations, "original-rotations": sequence("rotation")}

    place = [click(434), click(610, 260), text("Reviewed")]
    if name == "text-edit-after-toolbar-focus":
        resume = click(617, 270)
        run(place[:2] + [click(274), resume, resume, text("Reviewed"), save])
        return {"actual-annotation-contents": structure()}
    if name == "new-text-annotation-save-reopen":
        first = run(place + [save])
        pages = structure()
        second = run([save], fresh=False)
        return {"actual-annotation-contents": pages, "second-save": str(first["saveCount"] + second["saveCount"]),
                "text-survives-reopen": structure()}
    if name == "backspace-edits-text":
        run(place + [key("Backspace"), save])
        return {"annotation-retained": structure()}
    if name == "keyboard-save-keeps-text-editing":
        steps = place + [key("s", 1)]
        run(steps)
        initial = structure()
        state = run(steps + [text(" again"), key("s", 1)])
        return {"current-draft-saved": initial, "second-save-accepted": str(state["saveCount"]),
                "continued-text-saved": structure()}
    if name == "saving-does-not-add-undo-step":
        state = run(place + [key("s", 1), click(162), save])
        return {"second-save-accepted": str(state["saveCount"]), "one-undo-reverts-one-change": structure()}
    if name == "text-undo-redo-preserves-annotation":
        run(place + [undo, redo, save])
        return {"text-history-preserves-annotation": structure()}
    raise ValueError(name)


def readonly_controls(lib, doc, require):
    """Use the same PDF and editor for both frames, changing only permissions."""
    import ctypes
    from sdk_walk import SDK, Slice

    call = lib.call
    require(call("runtime_fonts", lib.runtime, bytes(SDK / "assets/fonts")) == 0, "PDF fonts")
    editor = call("editor_create", doc, 0)
    require(editor > 0 and call("editor_attach", editor, 1280, 400) == 0 and
            call("editor_configure", editor, 0, 1, 0) == 0, "PDF editor")

    def render():
        size = 1280 * 400 * 4
        buf = ctypes.create_string_buffer(size)
        require(call("editor_render", editor, Slice(ctypes.addressof(buf), size)) == size, "Missing PDF frame")
        return buf.raw

    protected = render()
    initial = lib.read("session_snapshot", doc)
    require(call("editor_pointer", editor, doc, 0, 1046, 18, 0) == 0, "Read-only navigation rejected")
    selected = json.loads(lib.read("editor_selection", editor))
    require(selected["session"] == doc and selected["editor"] == editor and selected["pageCount"] == 3
            and selected["revision"] == 0 and render()[40*1280*4:] != protected[40*1280*4:],
            "Navigation failed to change the rendered page")
    require(call("editor_pointer", editor, doc, 0, 944, 18, 0) == 0 and render() == protected
            and lib.read("session_snapshot", doc) == initial, "Read-only navigation changed the document")
    require(call("session_readonly", doc, 0) == 0, "Failed to remove read-only flag")
    editable = render()
    require(call("session_readonly", doc, 1) == 0 and render() == protected, "Failed to restore read-only frame")
    require(call("editor_detach", editor) == 0 and call("editor_destroy", editor) == 0, "PDF editor cleanup")
    require(protected[40*1280*4:] == editable[40*1280*4:], "Permission change altered the document frame")
    result = {"navigation-allowed": str(selected["pageIndex"]+1)}
    for key, left, right in (("no-save-action", 67, 134), ("no-organizer", 224, 252),
                             ("no-annotation-tool", 422, 452)):
        def area(frame):
            return b"".join(frame[4*(1280*y+left):4*(1280*y+right)] for y in range(3, 36))
        blank = protected[:4] * ((right-left) * 33)
        require(area(editable) != blank, f"Missing positive control for {key}")
        result[key] = area(protected) == blank
    return result


def host_project(row, directory, lib, require):
    """Observe SDK receipts, versioned exports and physical files in an isolated host."""
    from sdk_walk import Slice
    path = directory / "quality.pdf"
    source, structure = reference_pdf(row, path)
    call, read = lib.call, lib.read
    name = row["name"]
    loads = []

    def load():
        data = path.read_bytes()
        loads.append(len(data))
        return call("session_open", lib.runtime, b"pdf", data, int(name == "read-only-pdf"))

    if name == "source-failure-retry":
        path.write_bytes(source[:16])
        require(load() == -3, "Truncated source accepted")
        path.write_bytes(source)
    doc = load()
    require(doc > 0, "PDF did not open")
    rotate = b'{"action":"rotate_pdf","page":0,"delta":90}'
    if name in {"source-failure-retry", "read-only-pdf"}:
        if name == "read-only-pdf":
            controls = readonly_controls(lib, doc, require)
            require(call("session_execute", doc, 0, rotate) == -4 and
                    call("storage_begin", doc, 0, b"original") == -4, "Read-only write accepted")
        data = read("session_export", doc, 0)
        require(data == source and call("session_close", doc, 0) == 0, "Changed initial PDF")
        if name == "source-failure-retry":
            path.write_bytes(data)
            require([p["rotation"] for p in structure()] == [0, 90, 180], "Corrupt recovered source")
            return {"retried-source": str(len(loads))}
        writes = 0
        while call("event_poll", lib.runtime, Slice(None, 0)) > 0:
            event = json.loads(read("event_poll", lib.runtime))
            writes += event["type"] == "SaveStarted"
        require(path.read_bytes() == source, "Read-only source changed")
        return {**controls, "no-host-write": str(writes)}

    require(call("storage_bind", doc, b"original") == 0 and
            call("session_execute", doc, 0, rotate) == 1, "Failed to stage rotation")
    ticket = call("storage_begin", doc, 1, b"original")
    require(ticket > 0, "No initial write ticket")
    draft = read("storage_export", doc, ticket)
    # Model cancellation and explicit rejection separately in the SDK protocol.
    failure = -16 if name == "rotation-save-refused-recovery" else -8
    require(call("storage_finish", doc, ticket, failure, b"") == failure and
            call("session_close", doc, 0) == -6 and read("storage_version", doc) == b"original" and
            path.read_bytes() == source, "Failed write lost the pending edit or changed storage")
    retry = call("storage_begin", doc, 1, b"original")
    require(retry > 0 and retry != ticket, "Save ticket reused")
    saved = read("storage_export", doc, retry)
    require(saved == draft, "Retry changed draft")
    path.write_bytes(saved)
    require(call("storage_finish", doc, retry, 0, b"updated") == 0, "Retry failed")
    events = []
    while call("event_poll", lib.runtime, Slice(None, 0)) > 0:
        event = json.loads(read("event_poll", lib.runtime))
        if event["session"] == doc and event["type"] in ("SaveAborted", "Saved"):
            events.append(event)
    require([(e["request"], e["status"], e["dirty"]) for e in events] ==
            [(ticket, failure, True), (retry, 0, False)], "Wrong SDK save receipts")
    require(call("session_close", doc, 0) == 0, "Clean close rejected")
    pages = structure()
    require([p["rotation"] for p in pages] == [90, 90, 180], "Lost rotation on save")
    result = {"saved-status": events[-1]["type"]}
    if name == "rotation-save-rejection-recovery":
        reopened = load()
        require(reopened > 0 and read("session_export", reopened, 0) == saved and
                call("session_close", reopened, 0) == 0, "Committed PDF did not reopen")
        result["correct-pages"] = ",".join(str(p["width"]) for p in pages)
        result["source-loaded-twice"] = str(len(loads))
    return result
