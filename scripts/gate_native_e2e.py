"""Native Cocoa E2E. The test-only input source posts to its own NSApp."""
import json
import platform
import plistlib
import time
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
import xml.etree.ElementTree as ET
from zipfile import BadZipFile, ZipFile

from toolchain import require_current_build, ROOT, dump_json, k_compiler, sha256_file, tool_env


OUT = ROOT / "target/verification/native-e2e"
DRIVER = ROOT / "scripts/native/workspace_events.m"
PRODUCTION = ROOT / "target/bin/koffice"


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def wait_for_idle_desktop(seconds):
    # A build may take several minutes. Check again before each window, never
    # filter dispatched events or retry a failed assertion on a busy desktop.
    deadline = time.monotonic() + 600
    while time.monotonic() < deadline:
        users = plistlib.loads(subprocess.check_output(
            ["ioreg", "-n", "Root", "-d1", "-a"], timeout=10)).get("IOConsoleUsers", [])
        hid = subprocess.check_output(["ioreg", "-c", "IOHIDSystem", "-r"], timeout=10)
        idle = re.search(rb'"HIDIdleTime" = (\d+)', hid)
        if (users and not any(s.get("CGSSessionScreenIsLocked", False) for s in users)
                and idle and int(idle[1]) >= seconds * 1_000_000_000):
            return
        time.sleep(2)
    raise RuntimeError("No idle, unlocked desktop for the next native window")


def run(command, cwd, env, timeout):
    if "--gui" in command and env.get("KOFFICE_NATIVE_WAIT_FOR_IDLE") == "1":
        wait_for_idle_desktop(15)
    process = subprocess.run(command, cwd=cwd, env=env, timeout=timeout,
                             capture_output=True, text=True, encoding="utf-8", errors="replace")
    require(process.returncode == 0, f"{command[0]} exited {process.returncode}\n"
            f"{process.stderr[-2000:]}\n{process.stdout[-500:]}")
    return process


def run_driver(command, cwd, env, timeout):
    # AppKit may finish the frame budget before the process gets a key
    # window. Retry only an idle launch, never a dispatched input or error.
    for attempt in range(3):
        if "--output-state" in command:
            Path(command[command.index("--output-state") + 1]).unlink(missing_ok=True)
        launch = list(command)
        if attempt and "--gui-max-frames" in launch:
            index = launch.index("--gui-max-frames") + 1
            # Let an idle retry wait for normal AppKit activation on a busy desktop.
            launch[index] = str(max(int(launch[index]), 250 * attempt))
        process = run(launch, cwd, env, timeout)
        if "KOFFICE_APPKIT_READY" in process.stderr:
            windows = re.findall(r"KOFFICE_APPKIT_READY window=(\d+)", process.stderr)
            require(len(windows) == 1 and int(windows[0]) > 0, "Expected exactly one key window")
            return process
    raise RuntimeError(f"No key window for {env.get('KOFFICE_APPKIT_SCENARIO', 'file tabs')}")


def build_driver(stage, env):
    # Keep the distributed application unmodified. The only link difference
    # in the GUI driver is an additional translation unit that posts NSEvents.
    compiler = k_compiler()
    for directory in ("packages", "apps"):
        shutil.copytree(ROOT / directory, stage / directory)
    for name in ("k.kcl", "k.lock"):
        shutil.copyfile(ROOT / name, stage / name)
    bridge = stage / "packages/kgpui"
    build = bridge / "kgpui.build"
    original = build.read_text(encoding="utf-8")
    old = 'c_sources_macos = ["c_src/kgpui_macos.m"];'
    require(original.count(old) == 1, "Unrecognized production Cocoa target")
    shutil.copyfile(DRIVER, bridge / "c_src" / DRIVER.name)
    build.write_text(original.replace(old, old[:-2] + f', "c_src/{DRIVER.name}"];'), encoding="utf-8")
    exe = stage / "koffice"
    run([compiler, "lock", "--offline"], stage, env, 120)
    # A cold optimized link competes with the frozen unit builds on CI.
    # Keep the per-window deadlines independent of the build budget.
    run([compiler, "build", "apps/koffice/main.k", "--offline", "--locked", "-o", exe], stage, env, 1800)
    return exe


def document_text(path):
    with ZipFile(path) as archive:
        xml = ET.fromstring(archive.read("word/document.xml"))
        return [item.text for item in xml.findall(".//{*}t")]


def worksheet(path):
    with ZipFile(path) as archive:
        xml = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
        return {cell.get("r"): "".join(cell.itertext()) for cell in xml.findall(".//{*}c")}


def check_review_xml(path, initial_text):
    """Verify the saved thread independently of KOffice's document reader."""
    w = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
    w14 = "{http://schemas.microsoft.com/office/word/2010/wordml}"
    w15 = "{http://schemas.microsoft.com/office/word/2012/wordml}"
    require(document_text(path) == initial_text, "Review typing modified the document body")
    with ZipFile(path) as archive:
        body = ET.fromstring(archive.read("word/document.xml"))
        notes = ET.fromstring(archive.read("word/comments.xml")).findall(w + "comment")
        extended = ET.fromstring(archive.read("word/commentsExtended.xml")).findall(w15 + "commentEx")
    require(len(notes) == len(extended) == 2, "Expected a comment and one reply in the DOCX")
    by_text = {"".join(t.text or "" for t in note.iter(w + "t")): note for note in notes}
    require(set(by_text) == {"note", "ok"}, "AppKit input did not reach the saved comment and reply")
    require(all(note.get(w + "author") == "KOffice" for note in notes), "Incorrect local review author")
    ids = [note.get(w + "id") for note in notes]
    require(all(ids) and len(set(ids)) == 2, "Missing or duplicate DOCX comment IDs")
    root_id = by_text["note"].get(w + "id")
    paragraphs = body.findall(f"{w}body/{w}p")
    for tag in ("commentRangeStart", "commentRangeEnd", "commentReference"):
        anchors = [(i, node.get(w + "id")) for i, para in enumerate(paragraphs, 1)
                   for node in para.iter(w + tag)]
        require(anchors == [(2, root_id)], f"Expected {tag} on paragraph 2, got {anchors}")
    para_ids = {text: note.find(w + "p").get(w14 + "paraId") for text, note in by_text.items()
                if note.find(w + "p") is not None}
    metadata = {row.get(w15 + "paraId"): row for row in extended}
    require(len(metadata) == len(para_ids) == 2 and all(para_ids.values())
            and set(metadata) == set(para_ids.values()), "Missing or mismatched review metadata")
    parent = metadata[para_ids["note"]]
    child = metadata[para_ids["ok"]]
    require(parent.get(w15 + "done") == "1" and parent.get(w15 + "paraIdParent") is None
            and child.get(w15 + "paraIdParent") == para_ids["note"],
            "Resolved status or reply linkage did not persist")


def check_sheet_format(driver, stage, env, report):
    path = stage / "format.xlsx"
    shutil.copyfile(ROOT / "verification/fixtures/xlsx/sheet_01.xlsx", path)
    original = sha256_file(path)
    samples = report["sheet_format_dialog"] = []
    phases = ["open", "close", "return"]
    for index, phase in enumerate(phases):
        scenario = "sheet-format-" + phase
        output = stage / (scenario + ".json")
        launch = run_driver([driver, "--gui", "--gui-max-frames", "220", "--output-state", output,
                             "--width", "1280", "--height", "468", "--locale", "zh-CN", "--open", path],
                            stage, dict(env, KOFFICE_APPKIT_SCENARIO=scenario), 60)
        window = re.search(r"KOFFICE_APPKIT_READY window=(\d+)", launch.stderr)[1]
        markers = re.findall(r"KOFFICE_FORMAT (\w+) (\d+)", launch.stderr)
        require(markers == [(step, window) for step in phases[:index+1]], f"{scenario} incomplete: {markers}")
        preferences = re.findall(r"KOFFICE_FORMAT open \d+ reduce=([01])", launch.stderr)
        require(len(preferences) == 1, "Missing AppKit motion setting")
        state = json.loads(output.read_bytes())
        require(state["ok"] and state["surface"] == "spreadsheet" and state["path"] == str(path)
                and state["dialog"] == (0 if phase == "close" else 5)
                and state["saveCount"] == state["undoDepth"] == 0 and not state["dirty"]
                and original == sha256_file(path), f"{scenario} unexpected state: {state}")
        samples.append(dict(phase=phase, dialog=state["dialog"], reduced=preferences[0] == "1"))


def check_narrow_word(driver, stage, env, report):
    doc = stage / "narrow.docx"
    shutil.copyfile(ROOT / "verification/fixtures/docx/doc_01.docx", doc)
    original = sha256_file(doc)
    results = report["word_narrow_zoom"] = []
    searches = report["word_narrow_find"] = []
    proofing = report["word_narrow_proofing"] = []
    for width in (320, 375, 420):
        for scenario, expected in (("word-minus", 80), ("word-plus", 100), ("word-view", 110), ("word-find", 90)):
            out = stage / f"{scenario}-{width}.json"
            launch = run_driver([driver, "--gui", "--gui-max-frames", "100", "--output-state", out,
                          "--width", str(width), "--height", "720", "--open", doc],
                         stage, dict(env, KOFFICE_APPKIT_SCENARIO=scenario), 60)
            find = scenario == "word-find"
            marker = "FIND" if find else "VIEW" if scenario == "word-view" else "ZOOM"
            windows = re.findall(rf"KOFFICE_APPKIT_{marker} window=(\d+) width=(\d+)", launch.stderr)
            require(len(windows) == 1 and int(windows[0][0]) > 0 and int(windows[0][1]) == width,
                    f"{scenario} did not reach a {width}px key window: {windows}")
            state = json.loads(out.read_text(encoding="utf-8"))
            require(state["ok"] and state["surface"] == "document" and state["path"] == str(doc)
                    and state["dialog"] == int(find) and not state["dirty"]
                    and state["zoomPct"] == expected and sha256_file(doc) == original,
                    f"{scenario} at {width}px: {state}")
            if find:
                searches.append({"width": width, "dialog": state["dialog"]})
            else:
                results.append({"width": width, "action": scenario, "zoomPct": state["zoomPct"]})

        for phase, dialog in (("open", 7), ("close", 0), ("return", 7)):
            scenario = "word-proof-" + phase
            locale = "en-US" if width == 375 else "zh-CN"
            launch = run_driver([driver, "--gui", "--gui-max-frames", "100", "--width", str(width),
                                 "--height", "720", "--locale", locale, "--open", doc],
                                stage, dict(env, KOFFICE_APPKIT_SCENARIO=scenario), 60)
            windows = re.findall(r"KOFFICE_PROOF window=(\d+) width=(\d+)", launch.stderr)
            require(len(windows) == 1 and int(windows[0][0]) > 0 and int(windows[0][1]) == width,
                    f"{scenario} missing key window at {width}px")
            state = json.loads(launch.stdout)
            require(state["ok"] and state["surface"] == "document" and state["path"] == str(doc)
                    and state["dialog"] == dialog and not state["dirty"] and state["zoomPct"] == 90
                    and state["saveCount"] == state["undoDepth"] == 0 and sha256_file(doc) == original,
                    f"{scenario} at {width}px: {state}")
            proofing.append(dict(width=width, phase=phase, dialog=state["dialog"], locale=locale))


def check_font_window(driver, stage, env, report):
    samples = report["word_font_search"] = []
    fixture = ROOT / "verification/fixtures/docx/doc_01.docx"
    original = document_text(fixture)
    ns = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
    for width in (320, 375, 420):
        path = stage / f"font-{width}.docx"
        shutil.copyfile(fixture, path)
        launch = run_driver([driver, "--gui", "--gui-max-frames", "125", "--width", str(width),
                             "--height", "720", "--open", path],
                            stage, dict(env, KOFFICE_APPKIT_SCENARIO="word-font"), 60)
        window = re.search(r"KOFFICE_APPKIT_READY window=(\d+)", launch.stderr)[1]
        require(re.findall(r"KOFFICE_FONT window=(\d+) width=(\d+)", launch.stderr) == [(window, str(width))],
                f"Font search missed the active {width}px window")
        state = json.loads(launch.stdout)
        require(state["ok"] and state["path"] == str(path) and not state["dirty"] and state["saveCount"] == 1
                and state["undoDepth"] == 1 and state["redoDepth"] == 0 and state["savedGen"] == 3
                and state["anchorByte"] > state["caretByte"] and 1 <= state["paragraph"] <= len(original),
                f"Font search lost selection or history: {state}")
        with ZipFile(path) as archive:
            xml = ET.fromstring(archive.read("word/document.xml"))
        # Formatting a suffix legitimately splits the original text node.
        # Preserve paragraph boundaries and require the exact expected split.
        paragraphs = xml.findall(".//" + ns + "p")
        require(["".join(p.itertext()) for p in paragraphs] == original, "Font search changed document text")
        index = state["paragraph"]-1
        source = original[index].encode()
        begin, finish = state["caretByte"], state["anchorByte"]
        require(0 <= begin < finish <= len(source), "Invalid font selection offsets")
        pieces = [piece.decode() for piece in (source[:begin], source[begin:finish], source[finish:]) if piece]
        require(document_text(path) == original[:index]+pieces+original[index+1:], "Unexpected text run split")
        fonts = xml.findall(".//" + ns + "rFonts")
        require(len(fonts) == 1, f"Unexpected font count: {len(fonts)}")
        family = fonts[0].get(ns+"ascii")
        require(family == "Noto Sans S Chinese" and all(fonts[0].get(ns+k) == family for k in ("hAnsi","eastAsia","cs")),
                "Font selection did not update all scripts")
        runs = paragraphs[index].findall(ns+"r")
        offset = 0
        selected = []
        for segment in runs:
            end = offset + len("".join(segment.itertext()).encode())
            if segment.find(ns+"rPr/"+ns+"rFonts") is not None:
                selected.append((offset, end))
            offset = end
        require(selected == [(state["caretByte"], state["anchorByte"])], f"Wrong font range: {selected}")
        reopened = json.loads(run([PRODUCTION, "--open", path], stage, env, 30).stdout)
        require(reopened["ok"] and reopened["surface"] == "document" and not reopened["dirty"]
                and reopened["path"] == str(path) and reopened["undoDepth"] == 0, "Font reopen failed")
        samples.append(dict(width=width, family=family, generation=state["savedGen"], reopened=True,
                            saves=state["saveCount"], rangeMatched=True))


def check_review_window(driver, stage, env, report):
    doc = stage / "review.docx"
    shutil.copyfile(ROOT / "verification/fixtures/docx/doc_01.docx", doc)
    initial_text = document_text(doc)
    out = stage / "review-state.json"
    launch = run_driver([driver, "--gui", "--gui-max-frames", "100", "--output-state", out,
                  "--width", "1280", "--height", "800", "--locale", "zh-CN", "--open", doc],
                 stage, dict(env, KOFFICE_APPKIT_SCENARIO="docx-review"), 60)
    windows = re.findall(r"KOFFICE_APPKIT_REVIEW window=(\d+)", launch.stderr)
    require(len(windows) == 1 and int(windows[0]) > 0, "Review driver did not reach a key window")
    state = json.loads(out.read_text(encoding="utf-8"))
    result = report["docx_review"] = {"window": int(windows[0]),
                                     "state": {k: v for k, v in state.items() if k != "path"}}
    require(state["ok"] and state["tabCount"] == 1 and state["path"] == str(doc)
            and state["surface"] == "document" and state["pane"] == 2, "Review pane did not open")
    require(state["saveCount"] == 1 and not state["dirty"] and state["undoDepth"] == 3
            and state["contentGen"] == state["savedGen"] == 3, "Native review edits were not saved")
    require(state["comments"] == state["replies"] == state["resolvedComments"] == 1,
            "Missing comment, reply or resolution in the native workspace")
    check_review_xml(doc, initial_text)
    result.update(saved_sha256=sha256_file(doc), anchor_paragraph=2, body_unchanged=True)

    # Start the shipping application in a separate process with no input driver.
    reopened = json.loads(run([PRODUCTION, "--gui", "--gui-max-frames", "6", "--open", doc],
                              stage, env, 60).stdout)
    require(reopened["ok"] and reopened["path"] == str(doc) and not reopened["dirty"]
            and reopened["saveCount"] == 0 and reopened["undoDepth"] == 0
            and reopened["comments"] == reopened["replies"] == reopened["resolvedComments"] == 1
            and sha256_file(doc) == result["saved_sha256"], "Production GUI lost the saved review thread")
    result["production_reopened"] = True


def check_live_notes(driver, stage, env, report):
    """The unmodified production window joins before AppKit drives a second user."""
    from gate_collaboration import ACTORS, Room, SYNC, verify_notes
    import time

    work = stage / "presentation"
    work.mkdir()
    room = Room(work, ROOT / "verification/fixtures/pptx/deck_01.pptx")
    viewer, editor = work / "viewer.pptx", work / "editor.pptx"
    for local in (viewer, editor):
        shutil.copyfile(room.seed, local)
    with room.serving():
        port = str(room.port)
        listener = subprocess.Popen(
            [PRODUCTION, "--gui", "--gui-max-frames", "1600", "--open", viewer, "--room-port", port],
            cwd=stage, env=dict(env, KOFFICE_ROOM_TOKEN=room.tokens["view"]),
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            deadline = time.monotonic() + 15
            attempt = 0
            while True:
                state, _ = room.client("owner", [SYNC], f"observe-{attempt}")
                if ACTORS["view"] in state["room"]["members"]:
                    break
                require(time.monotonic() < deadline and listener.poll() is None, "Viewer never joined")
                attempt += 1
                time.sleep(0.1)
            require(state["room"]["revision"] == 0, "Reader did not start on an unedited version")
            run_editor = run_driver([driver, "--gui", "--gui-max-frames", "100", "--open", editor,
                              "--room-port", port], stage, dict(env, KOFFICE_APPKIT_SCENARIO="pptx-notes",
                                                               KOFFICE_ROOM_TOKEN=room.tokens["edit"]), 60)
            require(listener.poll() is None, "Reader exited before editor finished")
            event = re.findall(r"KOFFICE_APPKIT_NOTES window=(\d+)", run_editor.stderr)
            require(len(event) == 1 and int(event[0]) > 0, "No native notes events")
            written = json.loads(run_editor.stdout)
            require(written["saveCount"] == 1 and not written["dirty"] and written["noteBytes"] == 2,
                    f"PPTX notes were not saved: focused={written['notesFocused']} bytes={written['noteBytes']} "
                    f"saves={written['saveCount']} dirty={written['dirty']} revision={written['room']['revision']}")
            received, _ = listener.communicate(timeout=60)
            require(listener.returncode == 0, "Reader process failed")
            reader = json.loads(received)
            require(reader["room"]["role"] == "view" and reader["room"]["revision"] == 2
                    and reader["room"]["versions"] == written["room"]["versions"]
                    and reader["noteBytes"] == 2 and reader["saveCount"] == 0,
                    "Open reader did not pull both live notes edits")
            require(sha256_file(viewer) == room.digest, "Passive reader wrote to disk")
            verify_notes(editor, expected="ok")
            report["live_pptx_notes"] = dict(window=int(event[0]), versions=2, receiver="production",
                                              viewer_disk_unchanged=True, editor_saved=True)
        finally:
            if listener.poll() is None:
                listener.kill()
                listener.wait(timeout=5)


def check_native_edits(driver, stage, env, report):
    from check_format_ranges import runs
    from gate_collaboration import Room

    fixtures = ROOT / "verification/fixtures"
    document = stage / "styled.docx"
    sheet = stage / "series.xlsx"
    shutil.copyfile(fixtures / "docx/doc_01.docx", document)
    shutil.copyfile(fixtures / "xlsx/sheet_01.xlsx", sheet)

    def execute(name, target, prepare):
        setup = stage / (name + ".json")
        setup.write_text(json.dumps(prepare), encoding="utf-8")
        proc = run_driver([driver, "--gui", "--gui-max-frames", "75", "--open", target, "--script", setup],
                   stage, dict(env, KOFFICE_APPKIT_SCENARIO=name), 60)
        state = json.loads(proc.stdout)
        require(not state["dirty"] and state["saveCount"] == 1, f"{name} did not save")
        return state

    state = execute("docx-format", document, [dict(action="select_text", paragraph=2, start=0, end=2)])
    require(state["selectionFormats"] == 15 and state["undoDepth"] == 4,
            f"Keyboard or ribbon formatting failed {state}")
    require(runs(document)[1][0] == ("中文", {"b", "i", "u", "strike"}), "Formatted XML does not match")
    report["native_format"] = dict(styles=4, graphemes=2, reopened=True)

    grid = execute("sheet-fill", sheet, [dict(action="set_cell", row=1, col=4, formula="10+5")])
    require(grid["rangeRow"] == 3 and grid["rangeCol"] == 4 and grid["undoDepth"] == 2,
            f"Native Shift selection or fill failed {grid}")
    with ZipFile(sheet) as book:
        data = ET.fromstring(book.read("xl/worksheets/sheet1.xml"))
        for ref in ("E2", "E3", "E4"):
            cell = data.find(f".//{{*}}c[@r='{ref}']")
            require(cell is not None and cell.findtext("{*}f") == "10+5" and cell.findtext("{*}v") == "15",
                    f"Missing formula or cached value at {ref}")
    report["native_fill"] = dict(cells=3, history_entries=2)

    work = stage / "history"
    work.mkdir()
    room = Room(work, fixtures / "docx/doc_01.docx")
    local = work / "owner.docx"
    shutil.copyfile(room.seed, local)
    with room.serving():
        room.client("edit", [dict(action="type_text", text="draft")], "draft")
        proc = run_driver([driver, "--gui", "--gui-max-frames", "80", "--open", local, "--room-port", str(room.port)],
                   stage, dict(env, KOFFICE_APPKIT_SCENARIO="room-history", KOFFICE_ROOM_TOKEN=room.tokens["owner"]), 60)
        result = json.loads(proc.stdout)
        require(result["room"]["revision"] == 2 and result["room"]["versions"][-1]["kind"] == 9
                and document_text(local) == document_text(room.seed), f"Native restore failed {result}")
        reader, copy = room.client("view", [dict(action="save")], "reader")
        require(reader["room"]["versions"] == result["room"]["versions"]
                and document_text(copy) == document_text(room.seed), "Reader missed the native restore")
    report["native_history"] = dict(restored=0, version=2, reader_synced=True)


def check_pdf_text(driver, stage, env, report):
    from test_pdf_desktop import fixture, inspect
    path = stage / "edit.pdf"
    source = fixture()
    path.write_bytes(source)
    proc = run_driver([driver, "--gui", "--gui-max-frames", "100", "--width", "1280",
                       "--height", "900", "--open", path], stage,
                      dict(env, KOFFICE_APPKIT_SCENARIO="pdf-text-edit"), 60)
    windows = re.findall(r"KOFFICE_PDF_TEXT window=(\d+)", proc.stderr)
    require(len(windows) == 1 and int(windows[0]) > 0, "Missing PDF annotation window")
    state = json.loads(proc.stdout)
    require(state["ok"] and state["path"] == str(path) and state["surface"] == "pdf"
            and state["saveCount"] == 2 and state["pdfEditing"] > 0 and not state["dirty"]
            and state["pdfTextBytes"] == 4 and state["pdfAnchorByte"] == state["pdfCaretByte"] == 3
            and state["undoDepth"] == 8 and not state["redoDepth"], f"PDF text editing failed: {state}")
    saved = path.read_bytes()
    pages = inspect(source)
    pages[0][2].append("acbd")
    require(saved.startswith(source) and inspect(saved) == pages, "PDF text or annotation owner changed")
    again = json.loads(run([PRODUCTION, "--open", path], stage, env, 30).stdout)
    require(again["ok"] and again["pdfAnnotations"] == 4 and not again["dirty"]
            and again["pdfEditing"] == again["saveCount"] == again["undoDepth"] == 0
            and "pdfCaretByte" not in again and path.read_bytes() == saved, "PDF reopen failed")
    report["native_pdf_text"] = dict(window=int(windows[0]), saves=state["saveCount"],
                                    caret=state["pdfCaretByte"], text=pages[0][2][-1],
                                    reopened=True, sha256=sha256_file(path))


def check_markdown_focus(driver, stage, env, report):
    from test_aster_markdown_interactions import EMPTY
    observations = {}
    for name, seed, letter, expected in (("md-selection", "Alpha", "Z", "**Z**"),
                                         ("md-cell", "", "X", EMPTY.replace("|  |", "| X |", 1))):
        path = stage / (name + ".md")
        path.write_bytes(seed.encode())
        proc = run_driver([driver, "--gui", "--gui-max-frames", "100", "--width", "1280", "--open", path],
                          stage, dict(env, KOFFICE_APPKIT_SCENARIO=name), 60)
        window = re.search(r"KOFFICE_APPKIT_READY window=(\d+)", proc.stderr)[1]
        dispatched = re.findall(r"KOFFICE_MD_FOCUS window=(\d+) letter=(\w)", proc.stderr)
        require(dispatched == [(window, letter)], f"Wrong first responder for {name}: {dispatched}")
        state = json.loads(proc.stdout)
        require(state["ok"] and state["path"] == str(path) and state["surface"] == "markdown"
                and state["mdMode"] == 0 and not state["mdPromptOpen"] and not state["mdInvalid"]
                and state["mdAnchor"] == state["mdHead"] == 3 and state["saveCount"] == 1
                and state["undoDepth"] == 2 and state["redoDepth"] == 0 and not state["dirty"]
                and state["contentGen"] == state["savedGen"] == 6 and path.read_bytes() == expected.encode(),
                f"Lost Markdown focus or history in {name}: {path.read_bytes()!r} {state}")
        reopened = json.loads(run([PRODUCTION, "--open", path], stage, env, 30).stdout)
        require(reopened["ok"] and reopened["surface"] == "markdown" and reopened["path"] == str(path)
                and not reopened["dirty"] and reopened["undoDepth"] == reopened["redoDepth"] == 0
                and reopened["mdBytes"] == len(expected.encode()) and path.read_bytes() == expected.encode(),
                f"Markdown focus reopen failed: {name}")
        observations[name] = dict(window=int(window), responder=int(dispatched[0][0]), key=dispatched[0][1],
                                  caret=state["mdHead"], generation=state["savedGen"], saves=state["saveCount"],
                                  sha256=sha256_file(path), reopened=True)
    report["native_markdown_focus"] = observations


def check_markdown_window(driver, stage, env, report):
    original = "合同📋审阅"
    selected_units = len(original.encode("utf-16-le")) // 2

    def launch(name):
        path = stage / f"{name}.md"
        path.write_bytes(original.encode("utf-8"))
        proc = run_driver([driver, "--gui", "--gui-max-frames", "75", "--open", path],
                   stage, dict(env, KOFFICE_APPKIT_SCENARIO=name), 60)
        windows = re.findall(r"KOFFICE_APPKIT_MARKDOWN window=(\d+)", proc.stderr)
        require(len(windows) == 1 and int(windows[0]) > 0, f"No native input for {name}")
        state = json.loads(proc.stdout)
        require(state["ok"] and state["path"] == str(path) and state["surface"] == "markdown"
                and state["mdMode"] == 1 and not state["mdPromptOpen"] and not state["mdInvalid"]
                and state["mdHead"] - state["mdAnchor"] == selected_units,
                f"Unexpected source mode, prompt or UTF-16 selection for {name}: {state}")
        return path, state, int(windows[0])

    path, state, window = launch("md-format")
    expected = f"**~~{original}~~**".encode("utf-8")
    require(state["saveCount"] == 1 and not state["dirty"] and state["undoDepth"] == 2
            and state["redoDepth"] == 0 and state["contentGen"] == state["savedGen"] == 4
            and state["mdAnchor"] == 4 and state["mdBytes"] == len(expected)
            and path.read_bytes() == expected, f"Markdown formatting or history failed: {state}")
    reopened = json.loads(run([PRODUCTION, "--open", path], stage, env, 30).stdout)
    require(reopened["ok"] and reopened["path"] == str(path) and reopened["surface"] == "markdown"
            and reopened["mdBytes"] == len(expected) and not reopened["dirty"]
            and reopened["undoDepth"] == reopened["redoDepth"] == reopened["saveCount"] == 0
            and path.read_bytes() == expected, f"Markdown production reopen failed: {reopened}")
    report["native_markdown"] = dict(window=window, saves=state["saveCount"], reopened=True,
                                     utf16_selection=[state["mdAnchor"], state["mdHead"]],
                                     sha256=sha256_file(path), bytes=reopened["mdBytes"])

    path, state, window = launch("md-link-edit")
    expected = f"[{original}](acb)".encode("utf-8")
    require(state["saveCount"] == state["undoDepth"] == state["mdAnchor"] == 1
            and state["contentGen"] == state["savedGen"] == 3 and state["redoDepth"] == 0
            and not state["dirty"] and path.read_bytes() == expected, f"Markdown link edit failed: {state}")
    reopened = json.loads(run([PRODUCTION, "--open", path], stage, env, 30).stdout)
    require(reopened["ok"] and reopened["surface"] == "markdown" and reopened["path"] == str(path)
            and not reopened["mdPromptOpen"] and not reopened["dirty"] and reopened["mdBytes"] == len(expected)
            and reopened["undoDepth"] == reopened["saveCount"] == 0 and path.read_bytes() == expected,
            f"Link reopen failed: {reopened}")
    report["native_markdown_link"] = dict(window=window, saves=state["saveCount"], reopened=True,
                                          utf16_selection=[state["mdAnchor"], state["mdHead"]],
                                          sha256=sha256_file(path))

    path, state, window = launch("md-modal")
    require(state["dirty"] and state["saveCount"] == state["savedGen"] == 0
            and state["undoDepth"] == state["contentGen"] == 1 and state["mdAnchor"] == 2
            and state["mdBytes"] == len(original.encode("utf-8")) + 4
            and path.read_bytes() == original.encode("utf-8"),
            f"Link prompt leaked input or saved the underlying Markdown file: {state}")
    report["native_markdown_modal"] = dict(window=window, saves=state["saveCount"],
                                           escaped=True, disk_unchanged=True, dirty=state["dirty"])


def check_window(stage, env, report):
    first, second = stage / "文档 A.md", stage / "文档 B.md"
    doc, sheet = stage / "letter.docx", stage / "budget.xlsx"
    first.write_bytes(b"# A\n")
    second.write_bytes(b"# B\n")
    fixtures = ROOT / "verification/fixtures"
    shutil.copyfile(fixtures / "docx/doc_01.docx", doc)
    shutil.copyfile(fixtures / "xlsx/sheet_01.xlsx", sheet)
    initial_doc = document_text(doc)
    initial_cells = worksheet(sheet)
    # A separate launch proves the production binary itself can create,
    # present and close a native window without the driver.
    bare = run([PRODUCTION, "--gui", "--gui-max-frames", "6", "--open", first], stage, env, 60)
    bare_state = json.loads(bare.stdout)
    require(bare_state["ok"] and not bare_state["dirty"] and first.read_bytes() == b"# A\n",
            "Production GUI smoke failed")
    report["production_window"] = True

    driver = build_driver(stage, env)
    report["driver_sha256"] = sha256_file(driver)
    out = stage / "window-state.json"
    launch = run_driver([driver, "--gui", "--gui-max-frames", "100", "--output-state", out,
                  "--open", first, "--open", second, "--open", sheet, "--open", doc], stage, env, 60)
    windows = re.findall(r"KOFFICE_APPKIT_QUEUE window=(\d+)", launch.stderr)
    require(len(windows) == 1 and int(windows[0]) > 0,
            f"Expected a visible key window in a logged-in macOS GUI session. {launch.stderr[-500:]}")
    state = json.loads(out.read_text(encoding="utf-8"))
    report["window"] = int(windows[0])
    report["state"] = {k: v for k, v in state.items() if k != "path"}
    require(state["ok"] and state["tabCount"] == 4 and state["activeTab"] == 0
            and state["path"] == str(first), "Mouse selection did not return to first file")
    require(state["saveCount"] == 1 and not state["dirty"] and state["savedGen"] == 3
            and state["contentGen"] == 3 and state["undoDepth"] == 1 and state["redoDepth"] == 0,
            "Native type, undo, redo or save failed")
    require(first.read_bytes() == b"# A\na\n" and second.read_bytes() == b"# B\nb\n",
            "Markdown tabs did not persist their distinct edits")
    require(document_text(doc) == [*initial_doc, "d"], "DOCX did not persist its paragraph")
    require(worksheet(sheet) == {**initial_cells, "B2": "7"}, "Spreadsheet B2 edit or isolation failed")
    report["saved_files"] = {p.name: sha256_file(p) for p in (first, second, doc, sheet)}
    for file in (first, second, sheet, doc):
        reopened = json.loads(run([PRODUCTION, "--open", file], stage, env, 30).stdout)
        require(reopened["ok"] and not reopened["dirty"] and reopened["path"] == str(file),
                f"Production reopen failed for {file.name}")
    check_narrow_word(driver, stage, env, report)
    check_font_window(driver, stage, env, report)
    check_sheet_format(driver, stage, env, report)
    check_review_window(driver, stage, env, report)
    check_live_notes(driver, stage, env, report)
    check_native_edits(driver, stage, env, report)
    check_markdown_window(driver, stage, env, report)
    check_markdown_focus(driver, stage, env, report)
    check_pdf_text(driver, stage, env, report)
    require(report["production_sha256"] == sha256_file(PRODUCTION), "Production binary changed during gate")


def main():
    require_current_build()
    OUT.mkdir(parents=True, exist_ok=True)
    report = {"gate": "native-e2e", "ok": False, "system": platform.platform(),
              "input": "AppKit NSEvent", "driver_source_sha256": sha256_file(DRIVER)}
    try:
        require(sys.platform == "darwin", "No native event driver for this platform")
        require(PRODUCTION.is_file(), "Run just build before native E2E")
        report["production_sha256"] = sha256_file(PRODUCTION)
        with tempfile.TemporaryDirectory(dir=OUT, prefix="workspace-") as folder:
            stage = Path(folder)
            env = tool_env()
            env.pop("KOFFICE_APPKIT_SCENARIO", None)
            env["K_HOME"] = str(OUT / "k-cache")
            env["HOME"] = env["CFFIXED_USER_HOME"] = str(stage)
            shutil.copytree(ROOT / "assets", stage / "assets")
            check_window(stage, env, report)
            # The external Bombadil driver can reuse this exact AppKit build.
            # Keep no copies of test documents or room credentials.
            report["build_manifest"] = sha256_file(ROOT / "target/bin/build.json")
            report["driver_builder"] = sha256_file(Path(__file__))
            shutil.copy2(stage / "koffice", OUT / "appkit-driver")
        report["ok"] = True
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError, BadZipFile, ET.ParseError, KeyError) as exc:
        report["error"] = str(exc)
        raise SystemExit(f"Native E2E failed: {exc}") from exc
    finally:
        dump_json(OUT / "report.json", report)
    print("Native Cocoa E2E passed (two Markdown tabs, XLSX B2, DOCX review, live PPTX notes, disk checks and reopen)")


if __name__ == "__main__":
    main()
