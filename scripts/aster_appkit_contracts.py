"""Run reviewed editor actions through the disposable AppKit driver's NSEvent queue."""
import json
from pathlib import Path
import re
import shutil
import subprocess
import aster_studio
import aster_inspector
import tempfile

import aster_functional as functional
import aster_journeys as journeys
from aster_local_contracts import write
from aster_pdf_journeys import reference_pdf
from bombadil_native import environment
import gate_ga as ga
from gate_native_e2e import OUT, DRIVER, run_driver, worksheet
from toolchain import ROOT

TEST = "scripts/aster_appkit_contracts.py"
EXE = OUT / "appkit-driver"
STUDIO = ('word-tracking-off-and-real-file-reopen', 'word-hidden-tab-and-refused-save-recovery', 'spreadsheet-tab-isolation-history-and-real-file-reopen', 'presentation-native-notes-save-and-reopen')
STUDIO_SOURCE = ROOT / "scripts/native/studio.m"
PHONE = "narrow-search-and-save-failure-feedback"
CASES = ("presentation-names-notes-pptx", "spreadsheet-remains-editable-after-xlsx",
         "rotation-undo-redo-file-fidelity", "page-deletion-and-undo",
         "text-undo-redo-preserves-annotation", "saving-does-not-add-undo-step",
         "page-reorder-file-fidelity", "blank-page-insertion-and-undo",
         "page-extraction-file-fidelity", "page-splitting-file-fidelity",
         "search-navigation-and-clear", "backspace-edits-text",
         "keyboard-save-keeps-text-editing", "new-text-annotation-save-reopen",
         "text-edit-after-toolbar-focus",
         "visual-to-source-history",
         "source-to-visual-history",
         "unicode-history-and-save",
         "table-history-keeps-cell-selection",
         "split-task-checkbox-history",
         "navigation-save-reopen",
         "proofing-pointer-close",
         "proofing-keyboard-without-query",
         "proofing-custom-draft-and-tab",
         "narrow-proofing-layout",
         "recalculated-results-reach-the-existing-change-callback",
         "read-only-pdf",
         "shortcuts-stay-inside-editor",
         "prompt-escape-stays-closed",
         "localized-dialog-close",
         "dialog-motion-lifetime",
         "dialog-reduced-motion-lifetime",
         "source-failure-retry",
         "rotation-save-refused-recovery",
         "rotation-save-rejection-recovery", PHONE, *STUDIO, *aster_inspector.CASES)


def click(x, y=15):
    return dict(type="click", x=x, y=y)


def key(name, mods=0):
    return dict(type="key", key=name, mods=mods)


SAVE = key("s", 1)
UNDO = key("z", 1)
REDO = key("z", 5)


def launch(path, events, *, width=1280, height=None, setup=None, capture=None, flags=()):
    env = environment(path.parent)
    env.setdefault("KOFFICE_NATIVE_WAIT_FOR_IDLE", "1")
    env.update(KOFFICE_APPKIT_SCENARIO="aster-events", KOFFICE_ASTER_EVENTS=json.dumps(events))
    args = [EXE, "--gui", "--gui-max-frames", "80", "--open", path, "--width", str(width),
            "--height", str(height or (800 if path.suffix == ".pptx" else 900))]
    args.extend(flags)
    if setup:
        args.extend(["--script", setup])
    if capture:
        args.extend(["--headless-capture", capture])
    process = run_driver(args, path.parent, env, 90)
    window = re.search(r"KOFFICE_APPKIT_READY window=(\d+)", process.stderr)[1]
    marker = f"KOFFICE_ASTER_EVENTS window={window} count={len(events)}"
    ga.require(marker in process.stderr, "incomplete native input")
    if events and events[0]["type"] == "outside":
        keys = re.findall(rf"KOFFICE_HOST_FIELD window={window} code=(\d+)", process.stderr)
        ga.require(keys == ["11", "40", "1"], f"outside field did not receive shortcuts: {keys}")
    state = json.loads(process.stdout)
    ga.require(state["ok"] and state["path"] == str(path), "wrong native file")
    return state


def reopen(path):
    before = ga.hash_file(path)
    state = launch(path, [])
    ga.require(before == ga.hash_file(path) and not state["dirty"]
               and state["saveCount"] == state["undoDepth"] == state["redoDepth"] == 0, "dirty reopen")
    return state


def presentation(row, root):
    path = root / "notes.pptx"
    journeys.fixtures.make_pptx(path, journeys.TITLES)
    parts = journeys.parts(path)
    for i, title in enumerate(journeys.TITLES, 1):
        name = f"ppt/slides/slide{i}.xml"
        parts[name] = parts[name].replace("<p:cSld>", f'<p:cSld name="{title}">')
    journeys.fixtures.write_zip(path, parts)
    note = journeys.value(row, "edit-notes")
    state = launch(path, [click(400, 748), dict(type="text", text=note), SAVE])
    ga.require(state["saveCount"] == 1 and not state["dirty"], f"notes not saved {state}")
    fresh = reopen(path)
    journeys.verify_notes(path, note)
    ga.require(fresh["deckSlides"] == 3 and fresh["noteBytes"] == len(note.encode()), "notes not reopened")
    result = {"notes-preserved": note}
    for i, label in enumerate(("cover", "second", "third"), 1):
        node = journeys.xml(path, f"ppt/slides/slide{i}.xml").find("{*}cSld")
        result[label + "-name-preserved"] = node.get("name") == journeys.TITLES[i-1]
    return result


def spreadsheet(row, root):
    path = root / "book.xlsx"
    journeys.workbook(path)
    result = {}
    clear = [click(210, 125), key("a", 1), key("Backspace")]
    for step, blank, saved in (("edit-cell", "cell-cleared", "xlsx-text-preserved"),
                               ("edit-again", "reopened-cell-editable", "second-edit-preserved")):
        # Commit the cleared prefix on a separate copy so the empty value can
        # be inspected without consuming the real edit's selection or history.
        copy = root / "prefix.xlsx"
        shutil.copyfile(path, copy)
        state = launch(copy, clear + [key("Enter"), SAVE])
        ga.require(state["saveCount"] == 1, "missing clear commit")
        result[blank] = worksheet(copy).get("A1", "")
        text = journeys.value(row, step)
        state = launch(path, clear + [dict(type="text", text=c) for c in text] + [key("Enter"), SAVE])
        ga.require(state["saveCount"] == 1 and not state["dirty"], f"missing sheet save {state}")
        reopen(path)
        sheet = journeys.sheet_summary(path)
        result[saved] = sheet["firstCell"]
    result["sheet-name-preserved"] = sheet["sheetNames"] == ["执行看板"]
    return result


def launch_draft(path, original, events, continued):
    path.write_bytes(original)
    state = launch(path, events)
    ga.require(state["dirty"] and state["pdfEditing"] > 0 and state["saveCount"] == int(continued)
               and state["pdfAnchorByte"] == state["pdfCaretByte"] == state["pdfTextBytes"] > 0,
               "annotation draft lost selection, focus or history")
    if not continued:
        ga.require(path.read_bytes() == original, "uncommitted draft changed the file")
    return state


def pdf(row, root):
    path = root / "quality.pdf"
    original, structure = reference_pdf(row, path)
    name = row["name"]

    def replay(events):
        path.write_bytes(original)
        state = launch(path, events)
        ga.require(not state["dirty"] and state["saveCount"] == events.count(SAVE), f"PDF save {state}")
        return state

    def series(field):
        return ",".join(str(page[field]) for page in structure())

    if name == "navigation-save-reopen":
        from aster_pdf_journeys import rail_frame
        from PIL import Image
        capture = root / "pdf-reopened.png"
        loads = []
        for events in ([click(1040), click(98)], []):
            state = launch(path, events, capture=None if events else capture)
            ga.require(state["pdfPages"] == 3 and not state["dirty"] and path.read_bytes() == original,
                       "PDF navigation changed source")
            loads.append(state)
        first, second = loads
        ga.require(first["saveCount"] == 1 and not second["saveCount"] and not second["undoDepth"]
                   and series("rotation") == "0,90,180", "PDF save or load")
        with Image.open(capture) as image:
            rail_frame(image, 3, 1, ga.require)
        return {"page-two": str(first["pdfPage"]), "source-widths": series("width"),
                "loaded-twice": str(len(loads)), "all-pages": second["pdfPages"] == 3}

    if name in ("rotation-undo-redo-file-fidelity", "page-deletion-and-undo"):
        ga.require(launch(path, [click(234)])["pdfOrganizer"], "organizer not open")
        if name.startswith("rotation"):
            rotate = [click(234), click(630, 180), SAVE]
            replay(rotate)
            ga.require(series("rotation") == "90,90,180", "rotation")
            replay(rotate + [UNDO, SAVE])
            ga.require(path.read_bytes() == original, "rotation undo")
            final = replay(rotate + [UNDO, SAVE, REDO, SAVE])
            ga.require(series("rotation") == "90,90,180", "rotation redo")
            return {"page-order-and-sizes": series("width"), "three-real-saves": str(final["saveCount"])}
        delete = [click(234), click(742, 100), click(744, 142), key("Enter"), SAVE]
        replay(delete)
        surviving = series("rotation")
        replay(delete + [UNDO, SAVE])
        ga.require(path.read_bytes() == original, "page deletion undo")
        return {"surviving-rotations": surviving, "all-rotations-restored": series("rotation")}

    if name == "page-reorder-file-fidelity":
        from aster_pdf_journeys import reference_resave
        first = replay([click(234), click(641, 141), SAVE])
        ga.require(series("width") == "421,420,422", "wrong physical page order")
        rotations = series("rotation")
        widths = reference_resave(path, structure)
        second = launch(path, [SAVE])
        ga.require(not second["dirty"] and series("width") == widths and
                   series("rotation") == rotations, "reopened page order changed")
        return {"rotations-follow-pages": rotations, "two-saves": str(first["saveCount"]+second["saveCount"]),
                "order-survives-pdfium-reopen": widths}

    if name in ("blank-page-insertion-and-undo", "page-extraction-file-fidelity", "page-splitting-file-fidelity"):
        insert = name.startswith("blank-")
        split = name.startswith("page-splitting")
        action = [click(234), click(640,222) if insert else click(640 if split else 540,265)]
        if insert:
            action.append(SAVE)
        state = replay(action)
        ga.require(not state["pdfOrganizer"] and state["pdfPages"] == (4 if insert else 3)
                   and state["pdfPage"] == (2 if insert else 1), "incorrect organizer state")
        saved = path.read_bytes()
        pages = structure()
        if insert:
            ga.require(len(pages) == 4 and round(pages[1]["width"]) == 595 and round(pages[1]["height"]) == 842,
                       "incorrect blank page")
            rotations = series("rotation")
        else:
            outputs = sorted(root.glob("quality-*.pdf"))
            ga.require(saved == original and len(outputs) == (2 if split else 1), "unexpected export or source change")
            ga.require({str(f) for f in outputs} == {r["path"] for r in state["lastPdfExports"]}, "output paths")
            records = [dict(name=f.name, pages=structure(f)) for f in outputs]
            for f, record in zip(outputs, records):
                ga.require(reopen(f)["pdfPages"] == len(record["pages"]), "cannot reopen exported file")
            if split:
                return {"both-physical-output-files": records, "source-untouched": str(state["saveCount"])}
        # Check the final thumbnail by actually selecting it in the reopened file.
        last = launch(path, [click(60,74+182*(len(pages)-1))])
        visible = (not last["dirty"] and last["pdfPage"] == last["pdfPages"] == len(pages)
                   and path.read_bytes() == saved)
        if not insert:
            return {"physical-extracted-page": records, "original-source-untouched": str(state["saveCount"]),
                    "all-original-pages": visible}
        replay(action+[UNDO,SAVE])
        ga.require(path.read_bytes() == original, "blank page undo lost original")
        return {"four-pages": visible, "rotations-preserved": rotations, "original-rotations": series("rotation")}

    if name == "search-navigation-and-clear":
        actions = [key("f",1), dict(type="text",text="Alpha"), key("Enter")]
        result = {}
        for label, x in (("second-page",847), ("first-page",825), ("last-page",825)):
            actions.append(click(x))
            state = replay(actions)
            ga.require(state["pdfMatches"] == 3 and path.read_bytes() == original, "search changed file")
            result[label] = str(state["pdfPage"])
        clear = actions + [click(800)]
        state = replay(clear)
        ga.require(state["pdfQueryBytes"] == state["pdfMatches"] == state["pdfResult"] == 0
                   and state["pdfPage"] == 3, "search did not clear")
        again = replay(clear + actions[1:3])
        idle = replay(clear + [click(847)])
        ga.require(all(s["undoDepth"] == s["saveCount"] == 0 for s in (idle,again,state))
                   and path.read_bytes() == original, "search changed history")
        return {**result, "query-cleared": "", "no-write": str(state["saveCount"]),
                "search-focus-returned": state["pdfSearchFocused"] and again["pdfMatches"] == 3
                   and again["pdfResult"] == again["pdfPage"] == 1,
                "results-disabled": all(state[k] == idle[k] for k in ("pdfPage","pdfMatches","pdfQueryBytes","pdfResult"))}

    place = [click(434), click(610, 260), dict(type="text", text="Reviewed")]
    if name in ("backspace-edits-text", "keyboard-save-keeps-text-editing",
                "new-text-annotation-save-reopen", "text-edit-after-toolbar-focus"):
        continued = name == "keyboard-save-keeps-text-editing"
        if name == "backspace-edits-text":
            place.append(key("Backspace"))
        elif name == "text-edit-after-toolbar-focus":
            place[2:2] = [click(274), click(617,270), click(617,270)]
        elif continued:
            replay(place + [SAVE])
            initial = structure()
            place.extend([SAVE, dict(type="text", text=" again")])
        draft = launch_draft(path, original, place, continued)
        if continued:
            ga.require(structure() == initial, "continued text reached disk before save")
        state = replay(place + [SAVE])
        pages = structure()
        live = pages[0]["annotations"][0]["contents"]
        ga.require(len(live.encode()) == draft["pdfTextBytes"], "saved text differs from draft length")
        if continued:
            return {"current-draft-saved": initial, "continued-text-saved": pages,
                    "caret-and-focus-retained": live, "second-save-accepted": str(state["saveCount"])}
        if name == "backspace-edits-text":
            return {"native-text-edited": live, "annotation-retained": pages}
        result = {"real-input-observed": live, "actual-annotation-contents": pages}
        if name == "new-text-annotation-save-reopen":
            second = launch(path, [SAVE])
            ga.require(not second["dirty"], "dirty reopen")
            result.update({"second-save": str(state["saveCount"]+second["saveCount"]),
                           "text-survives-reopen": structure()})
        return result
    if name == "text-undo-redo-preserves-annotation":
        replay(place + [UNDO, REDO, SAVE])
        return {"text-history-preserves-annotation": structure()}
    ga.require(name == "saving-does-not-add-undo-step", name)
    replay(place + [SAVE])
    ga.require(structure()[0]["annotations"][0]["contents"] == "Reviewed", "initial text")
    final = replay(place + [SAVE, click(162), SAVE])
    return {"second-save-accepted": str(final["saveCount"]), "one-undo-reverts-one-change": structure()}


def markdown(row, root):
    """Replay native ACL prefixes. Use a diagnostic save on a separate file for text snapshots."""
    from urllib.parse import parse_qs, urlsplit
    from test_aster_markdown_journeys import observe

    path = root / "history.md"
    url = re.search(r'url = "([^"]+)"', row["steps"][0]["acl"])[1]
    original = parse_qs(urlsplit(url).query, keep_blank_values=True)["markdown"][0]
    targets = {"source": 1190, "split": 1242, "visual": 1136, "back-to-visual": 1136,
               "bold": 215, "undo": 23, "redo": 52, "table": 785}
    events = [click(1136)]
    mode = 0
    result = {}
    sampled = -1
    for step in row["steps"][1:]:
        label, action = step["id"], step["action"]
        if action == "wait" and label == "ready":
            path.write_text(original, encoding="utf-8")
            initial = launch(path, events)
            ga.require(initial["mdMode"] == 0 and initial["mdEditorFocused"], "visual editor unavailable")
        elif action == "click":
            if label in ("focus", "source-focus", "save-focus"):
                events.append(click(105, 110))
            elif label == "complete-task":
                events.append(click(704, 124))
            else:
                events.append(click(targets[label]))
                mode = {"source": 1, "split": 2, "visual": 0, "back-to-visual": 0}.get(label, mode)
        elif action == "type":
            events.append(dict(type="text", text=journeys.value(row, label)))
        elif action == "press":
            command = re.search(r'key = "([^"]+)"', step["acl"])[1]
            *prefix, letter = command.split("+")
            if not prefix and len(letter) == 1:
                events.append(dict(type="text", text=letter))
            else:
                mods = sum({"Meta": 1, "Control": 2, "Shift": 4}[flag] for flag in prefix)
                events.append(key(letter.lower() if len(letter) == 1 else letter, mods))
        elif action == "expect":
            if sampled != len(events):
                path.write_text(original, encoding="utf-8")
                saving = label == "saved"
                state = launch(path, events if saving else events + [SAVE])
                ga.require(state["mdMode"] == mode and state["saveCount"] == 1
                           and not state["dirty"], f"mode/save at {label}: {state}")
                saved = path.read_text(encoding="utf-8")
                ga.require(len(saved.encode()) == state["mdBytes"], "Markdown byte count")
                sampled = len(events)
            if label in ("history-retained", "cell-focus", "editing-focus", "undo-available"):
                path.write_text(original, encoding="utf-8")
                live = launch(path, events)
                ga.require(live["mdMode"] == mode and live["saveCount"] == 0
                           and path.read_text(encoding="utf-8") == original, "early write")
                if label.endswith("focus"):
                    result[label] = live["mdEditorFocused"] and not live["mdPromptOpen"]
                else:
                    result[label] = live["dirty"] and live["undoDepth"] == 1 and live["redoDepth"] == 0
            elif row["name"].startswith("table-"):
                result[label] = observe(row, step, state, saved)["observed"]
            else:
                result[label] = saved
        else:
            raise ValueError(step)
    ga.require(reopen(path)["mdBytes"] == len(saved.encode()), "reopened Markdown differs")
    return result


def proofing(row, root, probe):
    """Check the native commit against both the rendered picker and the actual run ranges."""
    path = root / "Proofing.docx"
    name = row["name"]
    narrow = name == "narrow-proofing-layout"
    width = 420 if narrow else 1280
    select = root / "select.json"
    select.write_text(json.dumps([dict(action="select_text", paragraph=1, start=1, end=5)]))
    journeys.fixtures.make_docx(path, ["ABCDEF"])
    original = path.read_bytes()
    trigger = click(56, 709) if narrow else click(1038, 705)
    apply = click(340, 550) if narrow else click(780, 550)
    if name == "proofing-keyboard-without-query":
        edit = [key("ArrowDown"), key("Enter")]
    elif name == "proofing-custom-draft-and-tab":
        edit = [dict(type="text", text=journeys.value(row, "custom-language")), key("Tab")]
    else:
        edit = [click(180 if narrow else 640, 274)]

    def window(events):
        return launch(path, [trigger, *events], width=width, height=720, setup=select)

    before = window(edit)
    ga.require(before["dialog"] and not before["dirty"] and path.read_bytes() == original, "draft leaked")
    ga.require(not before["proofingExpanded"], "suggestions did not collapse")
    if name in ("proofing-pointer-close", "proofing-custom-draft-and-tab"):
        ga.require(before["proofingFocus"] == int(name == "proofing-custom-draft-and-tab"), "wrong focus")
    dismissed = window([*edit, key("Escape")])
    ga.require(not dismissed["dialog"] and path.read_bytes() == original, "suggestions still open")
    state = window([*edit, apply, SAVE])
    ga.require(not state["dialog"] and not state["dirty"] and state["saveCount"] == state["undoDepth"] == 1,
               "native proofing commit")
    runs = journeys.xml(path, "word/document.xml").findall(".//{*}p/{*}r")
    ga.require([run.findtext("{*}t") for run in runs] == ["A", "BCDE", "F"] and
               all(r.find("{*}rPr/{*}lang") is None for r in (runs[0], runs[-1])), "language outside selection")
    language = runs[1].find("{*}rPr/{*}lang").get("{" + journeys.fixtures.W_NS + "}val")
    reopen(path)
    other = root / "raster"
    other.mkdir()
    result = journeys.proofing_events(row, other, exe=probe)
    if narrow:
        ga.require(language == "en-GB", "inaccessible Apply")
    else:
        ga.require(result["exact-editor-patch"] == {"languages": {"latin": language}}, "different native language")
    result["input-collapsed"] = not dismissed["dialog"]
    return result


def derived(row, root):
    # The host callback must fill the cache before a save can populate it.
    results = journeys.derived_import(row, root)
    snapshot = root / "received.xlsx"
    original = root / "original.xlsx"
    before = journeys.sheet_summary(snapshot)
    state = launch(snapshot, [click(1233, 15)])
    ga.require(state["saveCount"] == 1 and not state["dirty"] and not state["undoDepth"],
               "derived workbook acquired edit history")
    second = reopen(snapshot)
    after = journeys.sheet_summary(snapshot)
    ga.require(after == before == journeys.sheet_summary(original) and second["undoDepth"] == 0,
               "formula, cache or merge changed after native save")
    results["result-preserved"] = journeys.xml(snapshot, journeys.SHEET).findtext(".//{*}c[@r='F4']/{*}v")
    results["formula-preserved"] = after["formula"]
    return results


def motion(row, root):
    path = root / "motion.xlsx"
    journeys.workbook(path)
    original = path.read_bytes()
    reduced = row["suite"] == "controls-reduced-motion"
    flags = ["--reduce-motion"] if reduced else []
    trigger = click(970, 96)
    shown = launch(path, [trigger], height=468, flags=flags)
    setup = root / "open.json"
    setup.write_text(json.dumps([dict(action="input", **trigger)]))
    closed = launch(path, [click(790, 163)], height=468, flags=flags, setup=setup)
    ga.require(shown["dialog"] == 5 and closed["dialog"] == 0 and path.read_bytes() == original,
               "format dialog lifetime")
    for state in (shown, closed):
        ga.require(not state["transitionActive"] and not state["dirty"] and state["reducedMotion"] == reduced,
                   "effective motion preference or transition completion")
    durations = (shown["lastTransitionMs"], closed["lastTransitionMs"])
    ga.require(durations == ((0, 0) if reduced else (160, 200)), f"transition durations {durations}")
    result = {"removed": not closed["dialog"], "invoker-focus": closed["formatFocus"]}
    preference = "reduce" if shown["reducedMotion"] else "no-preference"
    if reduced:
        result.update({"platform-preference": preference, "shown": shown["dialog"] == 5,
                       "no-dialog-animation": "" if not any(durations) else "animated"})
    else:
        result["normal-motion"] = preference
    return result


def prompt(row, root, probe):
    localized = row["name"] == "localized-dialog-close"
    flags = ["--locale", "en-US"] if localized else []
    path = root / "prompt.md"
    path.write_bytes(b"Alpha")
    trigger = [click(625, 18)]
    if localized:
        trigger.append(dict(type="text", text="https://example.org"))
    opened = launch(path, trigger, flags=flags, height=800)
    closed = launch(path, trigger + [key("Escape")], flags=flags, height=800)
    ga.require(opened["mdPromptOpen"] and opened["mdPromptFocus"] == "url" and
               not closed["mdPromptOpen"] and closed["mdPromptCancelled"] and closed["mdInvoker"] == 12
               and not closed["dirty"] and not closed["saveCount"] and path.read_bytes() == b"Alpha",
               "prompt focus or cancellation")
    if not localized:
        result = journeys.prompt_escape(row, root)
        result["cancel-result"] = "cancelled" if closed["mdPromptCancelled"] else "accepted"
        return result
    ga.require(opened["mdPromptAddEnabled"], "English prompt disabled")
    doc = root / "Language.docx"
    journeys.fixtures.make_docx(doc, ["ABCDEF"])
    setup = root / "select.json"
    setup.write_text(json.dumps([dict(action="select_text", paragraph=1, start=1, end=5)]))
    dismissed = launch(doc, [click(1038, 705), click(794, 154)], flags=flags, setup=setup, height=720)
    ga.require(not dismissed["dialog"] and dismissed["proofingOwner"] == 1, "English close button")
    return journeys.proofing_events(row, root, exe=probe)


def outside_shortcuts(row, root):
    path = root / "outside.md"
    path.write_bytes(b"Alpha")
    initial = path.stat()
    events = [dict(type="outside"), key("b", 1), key("k", 1), SAVE]
    state = launch(path, events)
    ga.require(not state["dirty"] and not state["undoDepth"] and state["mdBytes"] == 5
               and path.stat().st_ino == initial.st_ino and path.stat().st_mtime_ns == initial.st_mtime_ns,
               "outside shortcut modified document")
    return {"no-link-dialog": not state["mdPromptOpen"], "no-format": path.read_text(),
            "no-save": state["saveCount"]}


def readonly_pdf(row, root):
    from PIL import Image
    from aster_pdf_journeys import rail_frame
    path = root / "viewer.pdf"
    source, _ = reference_pdf(row, path)
    capture = root / "viewer.png"
    initial = path.stat()
    flags = ["--pdf-read-only"]
    state = launch(path, [click(1046, 18)], flags=flags, capture=capture)
    with Image.open(capture) as frame:
        rail_frame(frame, 3, 1, ga.require)
        for left, right in ((67, 134), (224, 252), (422, 452)):
            ga.require(frame.crop((left, 3, right, 36)).getcolors() == [((right-left)*33, frame.getpixel((0, 0)))],
                       "editing control in viewer")
    blocked = launch(path, [click(98), click(234), click(434), click(610, 260),
                            dict(type="text", text="blocked"), SAVE], flags=flags)
    ga.require(all(s["pdfReadOnly"] and not s["pdfOrganizer"] and not s["dirty"] and
                   s["undoDepth"] == s["saveCount"] == 0 for s in (state, blocked))
               and path.stat().st_ino == initial.st_ino and path.stat().st_mtime_ns == initial.st_mtime_ns
               and path.read_bytes() == source, "read-only write or edit")
    # Compare with editable controls and independently check the SDK host write count.
    other = root / "sdk"
    other.mkdir()
    result = journeys.pdf_host(row, other)
    ga.require(result["navigation-allowed"] == str(state["pdfPage"]), "SDK and native navigation disagree")
    return result


RECOVERY = {PHONE: "phone", "source-failure-retry": "retry", "rotation-save-refused-recovery": "refuse",
            "rotation-save-rejection-recovery": "reject"}
HOST_SOURCE = ROOT / "scripts/native/pdf_recovery.m"


def build_recovery_host(folder):
    import subprocess
    from sdk_walk import SDK
    exe = folder / "pdf-recovery"
    subprocess.run(["clang", "-Wall", "-Wextra", "-Werror", "-Wno-unused-parameter", "-fobjc-arc",
                    "-framework", "Cocoa", HOST_SOURCE, "-Iinclude", "-Llib", "-lkoffice",
                    f"-Wl,-rpath,{SDK / 'lib'}", "-o", exe], cwd=SDK, check=True, timeout=60)
    return exe


def recover_pdf(row, root, host):
    import subprocess
    from PIL import Image
    from aster_pdf_journeys import rail_frame
    from gate_native_e2e import wait_for_idle_desktop
    from pdf_save_labels import read_label
    from sdk_walk import SDK
    path = root / "input.pdf"
    source, structure = reference_pdf(row, path)
    mode = RECOVERY[row["name"]]
    if mode == "phone":
        state = launch(path, [click(43, 52), dict(type="text", text=journeys.value(row, "query")), key("Enter")],
                       width=375, height=812)
        ga.require(state["pdfMatches"] == 3 and state["pdfResult"] == 1, "narrow search")
    wait_for_idle_desktop(15)
    process = subprocess.run([host, mode, SDK / "assets/fonts"], cwd=root, env=environment(root),
                             capture_output=True, timeout=45)
    ga.require(not process.returncode, process.stderr[-500:])
    host_state = json.loads(process.stdout)
    ga.require(host_state["window"] > 0 and path.read_bytes() == source, "host altered source")
    saved = root / "saved.pdf"
    pages = structure(saved)
    rotations = [p["rotation"] for p in pages]
    ga.require(rotations == ([0, 90, 180] if mode == "retry" else [90, 90, 180]), "wrong saved rotation")
    if mode == "phone":
        def phone_label(name):
            frame = (root / (name + ".rgba")).read_bytes()
            ga.require(len(frame) == 375*812*4, "incomplete narrow frame")
            return read_label(frame[:375*400*4], 375)
        result = journeys.pdf_phone(row, root)
        ga.require(phone_label("manual") == result["failure-visible"] and phone_label("success") == "Saved",
                   "narrow save or retry")
        return {**result, "toolbar-inside-dialog": host_state["inside"],
                "automatic-failure-visible": phone_label("failure")}
    if mode != "refuse":
        frame = Image.frombytes("RGBA", (1280, 900), (root / "recovered.rgba").read_bytes())
        rail_frame(frame, 3, 1, ga.require)
    if mode == "retry":
        ga.require(saved.read_bytes() == source, "source changed during recovery")
        return {"retry-available": host_state["retry-available"], "all-pages": len(pages) == 3,
                "retried-source": str(host_state["loads"])}

    def label(phase):
        raw = (root / (phase + ".rgba")).read_bytes()
        ga.require(len(raw) == 1280*900*4, "incomplete SDK frame")
        return read_label(raw[:1280*400*4], 1280)

    result = {"failure-visible": label("failure"), "saved-status": label("success"),
              "last-saved-file-retained": host_state["last-saved-file-retained"]}
    if mode == "reject":
        result.update({"undo-available": host_state["undo-available"],
                       "correct-pages": ",".join(str(p["width"]) for p in pages),
                       "source-loaded-twice": str(host_state["loads"])})
    return result


def exercise(row, probe=None, host=None, studio=None, inspector=None):
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        root = Path(tmp)
        shutil.copytree(ROOT / "assets", root / "assets")
        if row["name"] in aster_inspector.CASES:
            return aster_inspector.exercise(row, root, inspector)
        if row["name"] in STUDIO:
            return aster_studio.exercise(row, root, studio)
        if row["name"] in RECOVERY:
            return recover_pdf(row, root, host)
        if row["name"] == "read-only-pdf":
            return readonly_pdf(row, root)
        if row["name"] == "shortcuts-stay-inside-editor":
            return outside_shortcuts(row, root)
        if row["name"] in ("prompt-escape-stays-closed", "localized-dialog-close"):
            return prompt(row, root, probe)
        if row["name"] in ("dialog-motion-lifetime", "dialog-reduced-motion-lifetime"):
            return motion(row, root)
        if row["suite"] == "spreadsheet-derived-journeys":
            return derived(row, root)
        if row["suite"] == "controls-journeys":
            return proofing(row, root, probe)
        if row["suite"] == "markdown-journeys":
            return markdown(row, root)
        probes = {"presentation-names-notes-pptx": presentation, "spreadsheet-remains-editable-after-xlsx": spreadsheet}
        return probes.get(row["name"], pdf)(row, root)


def main():
    scope = functional.host_scope()
    ga.require(scope == "macos", "AppKit requires macOS")
    files = ga.sources(ROOT)
    source = ga.canonical(files)
    candidate = functional.identity(scope, source)
    registry = ga.inventory(ROOT)
    rows = {row["name"]: row for row in journeys.reference()[0]}
    base = ROOT / functional.OUT / "evidence" / scope
    exe_hash = ga.hash_file(EXE)
    host = build_recovery_host(OUT) if RECOVERY.keys() & set(CASES) else None
    if host:
        host_hash = ga.hash_file(host)
    inspector = None
    if set(aster_inspector.CASES).intersection(CASES):
        inspector = OUT / "inspector-host"
        subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Werror", "-framework", "Cocoa",
                        aster_inspector.SOURCE, "-o", inspector], check=True, timeout=60)
        inspector_hash = ga.hash_file(inspector)
    studio = None
    if set(STUDIO).intersection(CASES):
        studio = OUT / "studio-host"
        subprocess.run(["clang", "-fobjc-arc", "-Wall", "-Werror", "-framework", "Cocoa",
                        STUDIO_SOURCE, "-o", studio], check=True, timeout=60)
        studio_hash = ga.hash_file(studio)
    probe = None
    if any(rows[name]["suite"] == "controls-journeys" for name in CASES):
        probe = journeys.build_probe(journeys.PROOFING_PROBE, OUT)
    failures = []
    for name in CASES:
        row = rows[name]
        key_id = row["id"]
        binding = registry[key_id]["binding"]
        try:
            actual = exercise(row, probe, host, studio, inspector)
            ga.require(set(actual) == set(row["assertions"]), "incomplete observations")
            assertions = []
            for i, oracle in enumerate(binding["assertions"], 1):
                label = oracle["name"]
                value = dict(value=actual[label], acl_body=row["body_sha256"])
                ga.require(value == oracle["expected"], f"{label}: {value}")
                digest = write(base / "observations" / key_id / str(i), value)
                assertions.append(dict(name=label, observed_sha256=digest))
            ga.require(ga.hash_file(EXE) == exe_hash and ga.sources(ROOT) == files, "changed native inputs")
            trace = dict(id=key_id, scope=scope, source=source, candidate=candidate["id"],
                         artifact=candidate["builds"][scope]["artifact"], status="passed",
                         test=TEST, test_sha256=files[TEST], binding_sha256=ga.canonical(binding),
                         driver="native", real_window=True, driver_sha256=exe_hash,
                         driver_source_sha256=ga.hash_file(DRIVER),
                         steps=[step["id"] for step in row["steps"]], assertions=assertions)
            if name in aster_inspector.CASES:
                ga.require(ga.hash_file(inspector) == inspector_hash, "Inspector changed")
                trace.update(driver_sha256=inspector_hash, driver_source_sha256=ga.hash_file(aster_inspector.SOURCE))
            if name in STUDIO:
                ga.require(ga.hash_file(studio) == studio_hash, "Studio host changed")
                trace.update(driver_sha256=studio_hash, driver_source_sha256=ga.hash_file(STUDIO_SOURCE))
            if name in RECOVERY:
                ga.require(ga.hash_file(host) == host_hash, "PDF host changed")
                trace.update(driver_sha256=host_hash, driver_source_sha256=ga.hash_file(HOST_SOURCE))
            record = write(base / "traces" / (key_id + ".json"), trace)
            ga.check_case(ROOT, scope, registry[key_id], record, source, candidate, files, base=base)
            print(name, "passed", flush=True)
        except (RuntimeError, AssertionError, *ga.ERRORS) as error:
            failures.append(name)
            print(name, str(error)[:600], flush=True)
    ga.require(not failures, str(failures))


if __name__ == "__main__":
    main()
