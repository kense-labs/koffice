"""Local PDF projections with an independent reader for reordered pages."""
import json
import subprocess

from test_pdf_desktop import click, text
from toolchain import ASTER_ROOT, ROOT, sha256_file


PDF_READER = ROOT / "scripts/aster_pdf_reopen.js"
OFFICE = ASTER_ROOT / "packages/office"


def reader_inputs():
    # Pin the external test reader as well as the actor and the app under test.
    files = {"dist/pdfium.wasm": "745cae5512b274bd692ffc565190336e6ed292f1d079bd7cc490e026feebab0a",
             "node_modules/@embedpdf/pdfium/dist/index.js": "5b4b66b29f28a28f755133bf7fe06c83e0111673ed871d2746c50aee79600c89"}
    for name, digest in files.items():
        if sha256_file(OFFICE / name) != digest:
            raise ValueError(f"Changed Aster PDF reader: {name}")
    return {"scripts/aster_pdf_reopen.js": sha256_file(PDF_READER),
            **{"aster/packages/office/" + name: digest for name, digest in files.items()}}


def check_reordered_pages(loaded, saved):
    expected = [dict(width=420+i, height=595, rotation=90*i) for i in (1, 0, 2)]
    if loaded != [dict(page, text=f"Alpha page {i+1}") for page, i in zip(expected, (1, 0, 2))]:
        raise ValueError("PDFium lost the page dimensions, rotation or text association")
    if saved != [dict(page, annotations=[]) for page in expected]:
        raise ValueError("PDFium export did not preserve the reordered pages")
    return ",".join(str(p["width"]) for p in saved)


def reference_resave(path, structure):
    reader_inputs()
    before = path.read_bytes()
    copy = path.with_name("pdfium-copy.pdf")
    if copy.exists():
        raise ValueError("Stale reference output")
    loaded = json.loads(subprocess.check_output(["bun", "-e", PDF_READER.read_text(), path, copy],
                                               cwd=OFFICE, timeout=30))
    if path.read_bytes() != before or not copy.is_file():
        raise ValueError("Reference reader modified the source or failed to write")
    return check_reordered_pages(loaded, structure(copy))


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


def next_arrow(frame):
    """Return the ink pixels in the 1x light-theme Next result control."""
    from PIL import Image
    with Image.open(frame) as image:
        if image.size != (1280, 900):
            raise ValueError("Unexpected search viewport")
        tile = image.convert("RGB").crop((841, 14, 856, 27))
        background = tile.getpixel((0, 0))
        return {(x, y): tile.getpixel((x, y)) for x in range(15) for y in range(13)
                if tile.getpixel((x, y)) != background}


def rail_frame(image, pages, selected, require):
    """Inspect card borders, labels and preview outlines at 1280x900 and 1x."""
    require(image.size == (1280, 900) and pages in (3, 4) and 1 <= selected <= pages, "Unexpected PDF rail")
    rgb = image.convert("RGB")
    panel = rgb.getpixel((5, 50))
    labels = set()
    for i in range(pages):
        y = 54 + 182*i
        # A selected card has a dark outer outline. Compare against the
        # unselected panel using both the top and left edges.
        edge = [rgb.getpixel((x, y)) for x in range(22, 150)]
        edge.extend(rgb.getpixel((10, pos)) for pos in range(y+12, y+160))
        if i+1 == selected:
            require(all(max(pixel) < 100 for pixel in edge), "Missing PDF selection outline")
        else:
            require(all(pixel == panel for pixel in edge), "Unexpected PDF selection outline")
        # Check that the sidebar really has ink in both the number and
        # preview regions. Counting document pages alone cannot show this.
        label = rgb.crop((13, y+4, 34, y+23))
        ink = tuple((x, row) for x in range(label.width) for row in range(label.height)
                    if max(label.getpixel((x, row))) < 200)
        require(len(ink) >= 5 and ink not in labels, "Missing or duplicate page label")
        labels.add(ink)
        line = rgb.getpixel((76, y+6))
        require(line != rgb.getpixel((76, y+9)) and line == rgb.getpixel((76, y+165)),
                "Missing thumbnail frame")
    require(rgb.getpixel((76, 54+182*pages+6)) == panel, "Unexpected extra PDF page")


def desktop_rail(path, pages, desktop, require):
    from PIL import Image
    original = path.read_bytes()
    capture = path.with_suffix(".png")
    for page, events in ((1, []), (pages, [click(60, 74+182*(pages-1))])):
        state = desktop([path], events, capture=capture)
        require(state["pdfPages"] == pages and state["pdfPage"] == page and not state["pdfOrganizer"]
                and state["undoDepth"] == state["saveCount"] == 0 and not state["dirty"]
                and path.read_bytes() == original, "Thumbnail navigation or reopen failed")
        with Image.open(capture) as image:
            rail_frame(image, pages, page, require)
    return True


def project(row, directory, desktop, reopen, require, observe):
    name = row["name"]
    path = directory / "quality.pdf"
    source, structure = reference_pdf(row, path)
    save = dict(action="save")
    undo = key("z", 1)
    redo = key("z", 5)
    organize = click(234)

    def run(actions, *, fresh=True, capture=None):
        if fresh:
            path.write_bytes(source)
        state = desktop([path], actions, capture=capture)
        require(not state["dirty"], f"Unexpected dirty state in {name}")
        return state

    def sequence(index):
        return ",".join(str(page[index]) for page in structure())

    if name == "navigation-save-reopen":
        state = run([click(1040), save])
        require(state["saveCount"] == 1 and path.read_bytes() == source and
                reopen(path)["pdfPages"] == 3, "Page navigation changed source")
        return {"page-two": str(state["pdfPage"]), "source-widths": sequence("width"),
                "all-pages": desktop_rail(path, 3, desktop, require)}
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
        widths = reference_resave(path, structure)
        second = run([save], fresh=False)
        require(sequence("width") == "421,420,422", "Reopen lost page order")
        require(first["saveCount"] == second["saveCount"] == 1, "Each desktop session must save once")
        return {"rotations-follow-pages": rotations, "two-saves": str(first["saveCount"] + second["saveCount"]),
                "order-survives-pdfium-reopen": widths}
    if name == "page-deletion-and-undo":
        delete = [organize, click(742, 100), click(744, 142), key("Enter"), save]
        run(delete)
        remaining = sequence("rotation")
        run(delete + [undo, save])
        return {"surviving-rotations": remaining, "all-rotations-restored": sequence("rotation")}
    if name == "blank-page-insertion-and-undo":
        insert = [organize, click(640, 222), save]
        from PIL import Image
        frame = directory / "insert.png"
        inserted = run(insert, capture=frame)
        require(inserted["pdfPage"] == 2 and inserted["pdfPages"] == 4 and not inserted["pdfOrganizer"],
                "Inserted page did not become visible")
        with Image.open(frame) as image:
            rail_frame(image, 4, 2, require)
        pages = structure()
        require(len(pages) == 4 and round(pages[1]["width"]) == 595 and round(pages[1]["height"]) == 842,
                "Unexpected blank page count or size")
        rotations = sequence("rotation")
        visible = desktop_rail(path, 4, desktop, require)
        run(insert + [undo, save])
        return {"rotations-preserved": rotations, "four-pages": visible, "original-rotations": sequence("rotation")}
    if name == "search-navigation-and-clear":
        query = next(s["acl"] for s in row["steps"] if s["id"] == "query")
        require('value = "Alpha"' in query, "Changed search fixture")
        actions = [key("f", 1), text("Alpha"), key("Enter")]
        result = {}
        frame = directory / "search.png"
        for label, event in (("second-page", click(847)), ("first-page", click(825)), ("last-page", click(825))):
            actions.append(event)
            state = run(actions, capture=frame)
            require(state["pdfMatches"] == 3 and path.read_bytes() == source, "Unexpected search output")
            result[label] = str(state["pdfPage"])
        enabled_ink = next_arrow(frame)
        cleared = actions + [click(800)]
        state = run(cleared, capture=frame)
        idle_ink = next_arrow(frame)
        require(len(enabled_ink) >= 9 and idle_ink.keys() == enabled_ink.keys(),
                "Missing or displaced Next result chevron")
        muted = all(all(a < b for a, b in zip(enabled_ink[xy], idle_ink[xy])) for xy in enabled_ink)
        require(state["pdfQueryBytes"] == state["pdfMatches"] == state["pdfResult"] == 0
                and state["pdfPage"] == 3 and path.read_bytes() == source, "Clear changed the page or wrote to disk")
        # Type with no intervening click. This distinguishes actual input routing
        # from a stale focus flag. Reuse the next button that moved page 1 to 2.
        again = run(cleared + [text("Alpha"), key("Enter")])
        focused = (state["pdfSearchFocused"] is True and again["pdfQueryBytes"] == 5
                   and again["pdfMatches"] == 3 and again["pdfResult"] == again["pdfPage"] == 1)
        idle = run(cleared + [click(847)])
        disabled = muted and all(idle[k] == state[k] for k in ("pdfPage", "pdfMatches", "pdfQueryBytes", "pdfResult"))
        require(all(s["saveCount"] == s["undoDepth"] == 0 for s in (state, idle, again))
                and path.read_bytes() == source, "Search changed history or persisted data")
        return {**result, "query-cleared": "", "search-focus-returned": focused,
                "results-disabled": disabled, "no-write": str(state["saveCount"])}

    if name in {"page-extraction-file-fidelity", "page-splitting-file-fidelity"}:
        split = name == "page-splitting-file-fidelity"
        frame = None if split else directory / "extraction.png"
        state = run([dict(action="split_pdf_after_page" if split else "extract_pdf_page")], capture=frame)
        if not split:
            from PIL import Image
            require(state["pdfPage"] == 1 and state["pdfPages"] == 3 and not state["pdfOrganizer"],
                    "Extraction changed the active source")
            with Image.open(frame) as image:
                rail_frame(image, 3, 1, require)
        require(path.read_bytes() == source and reopen(path)["pdfPages"] == 3, "Source changed on export")
        files = sorted(directory.glob("quality-*.pdf"))
        require(len(files) == (2 if split else 1), "Wrong number of exported files")
        outputs = [dict(name=file.name, pages=structure(file)) for file in files]
        result = {"both-physical-output-files" if split else "physical-extracted-page": outputs,
                  "source-untouched" if split else "original-source-untouched": str(state["saveCount"])}
        if not split:
            result["all-original-pages"] = desktop_rail(path, 3, desktop, require)
        return result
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
    def draft(events, continued=False):
        path.write_bytes(source)
        actual = observe(path, events, continued)
        if not continued:
            require(path.read_bytes() == source, "Typing saved the PDF before the save action")
        return actual

    if name == "text-edit-after-toolbar-focus":
        resume = click(617, 270)
        edit = place[:2] + [click(274), resume, resume, text("Reviewed")]
        live = draft(edit)
        run(edit + [save])
        return {"real-input-observed": live, "actual-annotation-contents": structure()}
    if name == "new-text-annotation-save-reopen":
        live = draft(place)
        first = run(place + [save])
        pages = structure()
        second = run([save], fresh=False)
        return {"real-input-observed": live, "actual-annotation-contents": pages,
                "second-save": str(first["saveCount"] + second["saveCount"]), "text-survives-reopen": structure()}
    if name == "backspace-edits-text":
        edit = place + [key("Backspace")]
        live = draft(edit)
        run(edit + [save])
        return {"native-text-edited": live, "annotation-retained": structure()}
    if name == "keyboard-save-keeps-text-editing":
        steps = place + [key("s", 1)]
        run(steps)
        initial = structure()
        more = steps + [text(" again")]
        live = draft(more, continued=True)
        require(structure() == initial, "Continued typing changed the previous saved revision")
        state = run(more + [key("s", 1)])
        return {"current-draft-saved": initial, "second-save-accepted": str(state["saveCount"]),
                "caret-and-focus-retained": live, "continued-text-saved": structure()}
    if name == "saving-does-not-add-undo-step":
        state = run(place + [key("s", 1), click(162), save])
        return {"second-save-accepted": str(state["saveCount"]), "one-undo-reverts-one-change": structure()}
    if name == "text-undo-redo-preserves-annotation":
        run(place + [undo, redo, save])
        return {"text-history-preserves-annotation": structure()}
    raise ValueError(name)


def recovered_rail(lib, doc, require):
    """Inspect the same recovered SDK session, without silently opening a fresh document."""
    import ctypes
    from PIL import Image
    from sdk_walk import SDK, Slice

    call = lib.call
    require(call("runtime_fonts", lib.runtime, bytes(SDK / "assets/fonts")) == 0, "PDF recovery fonts")
    editor = call("editor_create", doc, 0)
    require(editor > 0 and call("editor_attach", editor, 1280, 900) == 0, "Recovered editor")
    initial = lib.read("session_snapshot", doc)
    size = 1280 * 900 * 4
    buf = ctypes.create_string_buffer(size)
    for page in (1, 3):
        if page == 3:
            require(call("editor_pointer", editor, doc, 0, 60, 438, 0) == 0, "Third thumbnail not reachable")
        selected = json.loads(lib.read("editor_selection", editor))
        require(selected == dict(editor=editor, session=doc, pageIndex=page-1, pageCount=3, revision=0),
                "Unexpected recovered PDF selection")
        require(call("editor_render", editor, Slice(ctypes.addressof(buf), size)) == size, "Missing recovery frame")
        rail_frame(Image.frombytes("RGBA", (1280, 900), buf.raw), 3, page, require)
    require(lib.read("session_snapshot", doc) == initial and call("editor_detach", editor) == 0
            and call("editor_destroy", editor) == 0, "Recovery navigation changed document or leaked editor")
    return True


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
    if name == "navigation-save-reopen":
        editor = call("editor_create", doc, 0)
        require(editor > 0 and call("editor_attach", editor, 1280, 400) == 0 and
                call("editor_pointer", editor, doc, 0, 1046, 18, 0) == 0 and
                json.loads(read("editor_selection", editor))["pageIndex"] == 1, "Next page failed")
        require(call("editor_detach", editor) == 0 and call("editor_destroy", editor) == 0, "Detach failed")
        path.write_bytes(read("session_export", doc, 0))
        require(path.read_bytes() == source and call("session_acknowledge_save", doc, 0) == 0
                and call("session_close", doc, 0) == 0, "Navigation save changed PDF")
        reopened = load()
        require(reopened > 0 and recovered_rail(lib, reopened, require)
                and read("session_export", reopened, 0) == source and call("session_close", reopened, 0) == 0,
                "Saved pages unavailable after reload")
        return {"loaded-twice": str(len(loads))}

    rotate = b'{"action":"rotate_pdf","page":0,"delta":90}'
    if name in {"source-failure-retry", "read-only-pdf"}:
        if name == "read-only-pdf":
            controls = readonly_controls(lib, doc, require)
            require(call("session_execute", doc, 0, rotate) == -4 and
                    call("storage_begin", doc, 0, b"original") == -4, "Read-only write accepted")
        else:
            controls = {"all-pages": recovered_rail(lib, doc, require)}
        data = read("session_export", doc, 0)
        require(data == source and call("session_close", doc, 0) == 0, "Changed initial PDF")
        if name == "source-failure-retry":
            path.write_bytes(data)
            require([p["rotation"] for p in structure()] == [0, 90, 180], "Corrupt recovered source")
            return {**controls, "retried-source": str(len(loads))}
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
    from pdf_save_labels import save_label
    from sdk_walk import SDK
    require(call("runtime_fonts", lib.runtime, bytes(SDK / "assets/fonts")) == 0, "Save status fonts")
    failed_label = save_label(lib, doc)
    require(failed_label == "Save failed", "No visible save failure")
    revision = 1
    if name == "rotation-save-rejection-recovery":
        require(call("session_undo", doc, 1) == 2 and read("session_export", doc, 2) == source,
                "Undo after rejection did not restore the original PDF")
        revision = call("session_redo", doc, 2)
        require(revision == 3 and read("session_export", doc, revision) == draft
                and read("storage_version", doc) == b"original" and path.read_bytes() == source,
                "Redo after rejection changed the draft or host storage")
    retry = call("storage_begin", doc, revision, b"original")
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
    accepted_label = save_label(lib, doc)
    require(accepted_label == events[-1]["type"] == "Saved", "Missing visible retry confirmation")
    require(call("session_close", doc, 0) == 0, "Clean close rejected")
    pages = structure()
    require([p["rotation"] for p in pages] == [90, 90, 180], "Lost rotation on save")
    result = {"saved-status": accepted_label, "failure-visible": failed_label}
    if name == "rotation-save-rejection-recovery":
        reopened = load()
        require(reopened > 0 and read("session_export", reopened, 0) == saved and
                call("session_close", reopened, 0) == 0, "Committed PDF did not reopen")
        result["undo-available"] = revision == 3
        result["correct-pages"] = ",".join(str(p["width"]) for p in pages)
        result["source-loaded-twice"] = str(len(loads))
    return result
