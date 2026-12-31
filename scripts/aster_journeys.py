"""Pinned Aster journeys beyond markdown-matrix. Functional probes are partial evidence."""
import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from zipfile import ZipFile

import generate_fixtures as fixtures
from gate_collaboration import verify_notes
from sdk_build import LIBRARY, SDK
from sdk_walk import Library
from toolchain import ASTER_ROOT, ROOT, dump_json, k_compiler, sha256_file, tool_env

BASELINE = ROOT / "verification/baseline/office.json"
APP = ROOT / "target/bin/koffice"
OUT = ROOT / "target/verification/aster-journeys"
SAVE = dict(action="save")
UNDO = dict(action="shortcut", key="z")
REDO = dict(action="shortcut", key="z", mods=3)
SHEET = "xl/worksheets/sheet1.xml"
TITLES = ["封面", "核心判断", "下一步"]


def require(ok, msg):
    if not ok:
        raise ValueError(msg)


DERIVED_PROBE = ROOT / "verification/aster/derived.k"
PROOFING_PROBE = ROOT / "verification/aster/proofing.k"
PDF_TEXT_PROBE = ROOT / "verification/aster/pdf_text.k"
PHONE_PROBE = ROOT / "verification/aster/pdf_narrow.k"
PROMPT_PROBE = ROOT / "verification/aster/prompt.k"
MOTION_PROBE = ROOT / "verification/aster/sheet_motion.k"


FOCUS = {"visual-to-source-history": ("editing-focus", "md-selection", "replace-original-selection", "Z"),
         "table-history-keeps-cell-selection": ("cell-focus", "md-cell", "type-in-restored-cell", "X")}
NATIVE = ROOT / "target/verification/native-e2e/report.json"


def native_focus():
    from package_release import check_markdown_focus
    native = json.loads(NATIVE.read_bytes())
    require(native.get("ok") is True and native.get("gate") == "native-e2e"
            and native.get("input") == "AppKit NSEvent"
            and native.get("production_sha256") == sha256_file(APP)
            and native.get("build_manifest") == sha256_file(ROOT / "target/bin/build.json")
            and native.get("driver_source_sha256") == sha256_file(ROOT / "scripts/native/workspace_events.m")
            and native.get("driver_builder") == sha256_file(ROOT / "scripts/gate_native_e2e.py"),
            "Missing or stale native Markdown input evidence")
    return check_markdown_focus(native)


def inputs():
    native_focus()
    paths = [NATIVE, ROOT / "scripts/native/workspace_events.m", ROOT / "target/bin/build.json",
             ROOT / "verification/aster/pdf_status.k", BASELINE, PDF_TEXT_PROBE, DERIVED_PROBE, MOTION_PROBE, PROOFING_PROBE, PROMPT_PROBE, PHONE_PROBE, ROOT / "k.lock", APP, SDK / LIBRARY, SDK / "sdk.json", Path(__file__).resolve()]
    paths.extend(ROOT / "scripts" / (name + ".py") for name in
                 ("generate_fixtures", "gate_collaboration", "gate_native_e2e", "package_release", "sdk_walk", "sdk_build", "toolchain",
                  "test_aster_markdown_journeys", "test_aster_markdown_interactions",
                  "aster_pdf_journeys", "aster_sheet_host", "pdf_save_labels", "test_pdf_desktop", "test_word_desktop_proofing", "test_word_fonts", "test_word_desktop"))
    from aster_pdf_journeys import reader_inputs
    return {**{str(path.relative_to(ROOT)): sha256_file(path) for path in paths}, **reader_inputs()}


def reference():
    lock = json.loads(BASELINE.read_bytes())
    rows = []
    for suite, names in lock["suites"].items():
        if suite == "markdown-matrix":
            continue
        path = ("apps/studio/tests/e2e/office/host-journeys.acl" if suite == "studio-host"
                else f"packages/office/tests/e2e/{suite}.acl")
        studio = suite == "studio-host"
        root = ASTER_ROOT / "apps/studio" if studio else ASTER_ROOT
        revision = lock["trees"]["apps/studio"] if studio else lock["revision"]
        blob = subprocess.check_output(["git", "--no-optional-locks", "-C", root, "show",
                                        revision + ":" + path.removeprefix("apps/studio/")], timeout=30)
        blocks = re.findall(r'^    scenario "([^"]+)" \{\n(.*?)^    \}', blob.decode(), re.M | re.S)
        require([k for k, _ in blocks] == names, f"{path} inventory drift")
        for name, raw in blocks:
            steps = []
            body = re.sub(r"^        (?:surface|timeout_ms) = .*\n", "", raw, flags=re.M)
            pattern = r'^        (\w+) "([^"]+)" \{(?: [^\n]* \}|\n.*?^        \})$'
            for match in re.finditer(pattern, body, re.M | re.S):
                steps.append(dict(action=match[1], id=match[2], acl=match[0]))
            require("\n".join(s["acl"] for s in steps).strip() == body.strip(), f"Lost step in {name}")
            require(len(steps) == len({s["id"] for s in steps}), f"Duplicate step in {name}")
            assertions = [s["id"] for s in steps if s["action"] == "expect"]
            require(assertions, f"No assertions in {name}")
            rows.append(dict(id=f"scenario.{suite}.{name}", suite=suite, name=name, source=path,
                             source_revision=revision, source_sha256=sha256(blob).hexdigest(), body_sha256=sha256(raw.encode()).hexdigest(),
                             steps=steps, assertions=assertions))
    require(len(rows) == 44 and sum(len(r["steps"]) for r in rows) == 664
            and sum(len(r["assertions"]) for r in rows) == 213, "ACL count drift")
    return rows, lock["revision"]


def value(row, step):
    acl = next(s["acl"] for s in row["steps"] if s["id"] == step)
    match = re.search(r' (?:value|rendered_text) = (".*") \}$', acl)
    require(match, f"Missing scalar for {step}")
    return json.loads(match[1])


def desktop(paths, actions, *, width=1280, capture=None):
    root = paths[0].parent
    script = root / "inputs.json"
    script.write_text(json.dumps(actions, ensure_ascii=False), encoding="utf-8")
    args = [APP]
    if capture is not None:
        capture.unlink(missing_ok=True)
        args.extend(["--headless-capture", capture, "--dpr", "1", "--theme", "light"])
    for path in paths:
        args.extend(["--open", path])
    run = subprocess.run([*args, "--script", script, "--width", str(width), "--height", "900"],
                         cwd=root, capture_output=True, timeout=30)
    require(run.returncode == 0, f"desktop rejected {actions}: {run.stderr[:200]}")
    state = json.loads(run.stdout)
    require(state["ok"] and state["eventsProcessed"] == len(actions)
            and state["tabCount"] == len(paths) and state["path"] == str(paths[state["activeTab"]]),
            "unexpected desktop state")
    return state


def reopen(path):
    before = path.read_bytes()
    s = desktop([path], [])
    require(s["saveCount"] == s["undoDepth"] == s["redoDepth"] == 0 and not s["dirty"]
            and path.read_bytes() == before, "reopen changed file or retained history")
    return s


def xml(path, part):
    with ZipFile(path) as book:
        return ET.fromstring(book.read(part))


def parts(path):
    with ZipFile(path) as book:
        return {name: book.read(name).decode() for name in book.namelist()}


def document(row, directory):
    path = directory / "plan.docx"
    initial = "新项目方案"
    actions = [dict(action="select_text", paragraph=1, start=0, end=len(initial)),
               dict(action="ime_commit", text=value(row, "replace-document"))]
    result = {}
    for key, extra in (("edited", []), ("original-restored", [UNDO]), ("edit-restored", [UNDO, REDO])):
        fixtures.make_docx(path, [initial])
        state = desktop([path], actions + extra + [SAVE])
        require(not state["dirty"] and state["saveCount"] == 1, "DOCX save")
        result[key] = "".join(xml(path, "word/document.xml").itertext())
    reopen(path)
    result["docx-text-preserved"] = "".join(xml(path, "word/document.xml").itertext())
    return result


def workbook(path):
    fixtures.make_xlsx(path, [["季度执行计划"], [], [], ["", "", 1, 1, 0]], sheet_name="执行看板")
    data = parts(path)
    data[SHEET] = data[SHEET].replace('</row></sheetData>',
        '<c r="F4"><f>SUM(C4:E4)/3</f></c></row></sheetData>'
        '<mergeCells count="1"><mergeCell ref="A1:G1"/></mergeCells>')
    fixtures.write_zip(path, data)


def sheet_summary(path):
    sheet = xml(path, SHEET)
    names = [s.get("name") for s in xml(path, "xl/workbook.xml").findall(".//{*}sheet")]
    first = sheet.find(".//{*}c[@r='A1']")
    formula = sheet.find(".//{*}c[@r='F4']")
    cached = formula.findtext("{*}v")
    return dict(sheetNames=names, firstCell="".join(first.itertext()), sheets=len(names),
                formula="=" + formula.findtext("{*}f"), formulaValue=float(cached) if cached else None,
                mergedHeading=dict(r=0, c=0, rs=1, cs=7) if sheet.find(".//{*}mergeCell[@ref='A1:G1']") is not None else None)


def tab_snapshot(a, b, actions):
    """Read tab identities from state, then independently count the two rendered dirty indicators."""
    from PIL import Image
    root = a.parent
    script, state, capture = (root / name for name in ("tabs.json", "state.json", "frame.png"))
    script.write_text(json.dumps(actions), encoding="utf-8")
    for path in (state, capture):
        path.unlink(missing_ok=True)
    subprocess.run([APP, "--open", b, "--open", a, "--width", "1280", "--height", "900",
                    "--dpr", "1", "--script", script, "--output-state", state, "--headless-capture", capture],
                   cwd=root, check=True, stdout=subprocess.DEVNULL, timeout=30)
    data = json.loads(state.read_bytes())
    require(data["ok"] and data["eventsProcessed"] == len(actions) and data["activeTab"] == 1
            and [t["path"] for t in data["tabs"]] == [str(b), str(a)], "Wrong tab order")
    with Image.open(capture) as frame:
        require(frame.size == (1280, 900), "Wrong capture dimensions")
        # Both files belong to one editor. Sample the selected tab underline
        # for its accent and check the badge against the tab background.
        color = frame.getpixel((270, 866))
        counts = []
        for index, tab in enumerate(data["tabs"]):
            left = index * 180
            bg = frame.getpixel((left + 140, 883))
            require(bg != color and type(tab["dirty"]) is bool, "Indistinguishable badge color")
            pixels = [frame.getpixel((left+x, y)) for y in range(880, 887) for x in range(152, 159)]
            count = int(pixels.count(color) >= 25)
            require(count == int(tab["dirty"]) and (count or all(pixel == bg for pixel in pixels)),
                    "Dirty indicator disagrees with the document")
            counts.append(count)
    return data["tabs"], counts


def check_formula_entry(frame, *, selected):
    from PIL import Image
    with Image.open(frame) as image:
        require(image.size == (1280, 900), "Unexpected spreadsheet viewport")
        rgb = image.convert("RGB")
        background = rgb.getpixel((1272, 130))
        occupied = {x for x in range(130, 1276)
                    if any(rgb.getpixel((x, y)) != background for y in range(113, 138))}
        if selected:
            # Both the formula bar and active cell must display the selection.
            for y in (116, 179):
                count = sum(rgb.getpixel((x, y)) == (23, 100, 188) for x in range(1280))
                require(count >= 20, f"Missing cell selection at y={y}")
        else:
            require(occupied == {133} and all(rgb.getpixel((133, y)) != background for y in range(116, 130)),
                    "Cleared formula bar should contain only the caret")


def edit_formula_entry(row, path, step, cleared, result):
    steps = {s["id"]: s["acl"] for s in row["steps"]}
    first = step == "edit-cell"
    for key, expected_key in (("select-cell-text" if first else "select-reopened-text", "Meta+A"),
                              ("clear-cell" if first else "clear-reopened-cell", "Backspace"),
                              ("commit-cell" if first else "commit-again", "Enter")):
        require(f'key = "{expected_key}"' in steps[key], "Changed spreadsheet shortcut")
    before = path.read_bytes()
    frame = path.with_suffix(".png")
    select = [dict(action="input", type="click", x=210, y=125),
              dict(action="input", type="key", key="a", mods=1)]
    clear = [*select, dict(action="input", type="key", key="Backspace")]
    for actions, active in ((select, True), (clear, False)):
        state = desktop([path], actions, capture=frame)
        require(state["dirty"] is (not active) and state["undoDepth"] == state["saveCount"] == 0
                and path.read_bytes() == before, "Draft reached storage or history")
        check_formula_entry(frame, selected=active)
    result[cleared] = ""
    actions = clear + [dict(action="input", type="text", text=char) for char in value(row, step)]
    state = desktop([path], [*actions, dict(action="input", type="key", key="Enter"), SAVE])
    require(state["saveCount"] == state["undoDepth"] == 1 and not state["dirty"], "sheet save failed")


def check_isolated_sheet_save(state, hidden, visible, original):
    # saveCount records successful saves on the active tab, not host write attempts.
    require(state["activeTab"] == 0 and state["saveCount"] == 1
            and [t["dirty"] for t in state["tabs"]] == [False, True]
            and [t["undoDepth"] for t in state["tabs"]] == [0, 1]
            and [t["redoDepth"] for t in state["tabs"]] == [0, 0]
            and hidden == original and visible != original, "Saving B failed to isolate A")


def derived_import(row, directory):
    original = directory / "original.xlsx"
    snapshot = directory / "received.xlsx"
    workbook(original)
    before = original.read_bytes()
    initial = sheet_summary(original)
    require(initial["formulaValue"] is None and not snapshot.exists(), "Expected a missing cache")
    host = build_probe(DERIVED_PROBE, directory)
    subprocess.run([host, original, snapshot], cwd=ROOT, env=tool_env(), check=True, timeout=60)
    require(original.read_bytes() == before, "Derived callback modified original file")
    observed = xml(snapshot, SHEET).findtext(".//{*}c[@r='F4']/{*}v")
    require(observed and sheet_summary(snapshot) == {**initial, "formulaValue": float(observed)},
            "Callback lost formula, title, merged cells or sheet identity")
    opened = reopen(snapshot)
    saved = desktop([snapshot], [SAVE])
    require(saved["saveCount"] == 1 and not saved["dirty"], "Host snapshot save failed")
    reopen(snapshot)
    # Retain the independent desktop missing-cache path as a cross-check.
    direct = desktop([original], [SAVE])
    reopen(original)
    sheet = sheet_summary(snapshot)
    require(sheet == sheet_summary(original) and direct["saveCount"] == 1 and not direct["dirty"],
            "Desktop cache and imported snapshot disagree")
    return {"controlled-result": observed,
            "no-initial-history": opened["undoDepth"] == saved["undoDepth"] == direct["undoDepth"] == 0,
            "formula-preserved": sheet["formula"],
            "result-preserved": xml(snapshot, SHEET).findtext(".//{*}c[@r='F4']/{*}v")}


def spreadsheet(row, directory):
    a, b = directory / "A.xlsx", directory / "B.xlsx"
    workbook(a)
    if row["suite"] == "editors-journeys":
        result = {}
        for step, cleared, assertion in (("edit-cell", "cell-cleared", "xlsx-text-preserved"),
                                        ("edit-again", "reopened-cell-editable", "second-edit-preserved")):
            edit_formula_entry(row, a, step, cleared, result)
            reopen(a)
            sheet = sheet_summary(a)
            result[assertion] = sheet["firstCell"]
        result["sheet-name-preserved"] = sheet["sheetNames"] == ["执行看板"]
        return result
    result = {"initial-file": sheet_summary(a), "no-initial-history": reopen(a)["undoDepth"] == 0}
    commands = {s["id"]: s["acl"] for s in row["steps"]}
    for step, shortcut in (("select", "Meta+A"), ("commit", "Enter"), ("save-b", "Meta+s")):
        require(f'key = "{shortcut}"' in commands[step], f"Changed spreadsheet shortcut {step}")
    edit = [dict(action="input", type="click", x=210, y=125),
            dict(action="input", type="key", key="a", mods=1),
            *(dict(action="input", type="text", text=char) for char in value(row, "edit")),
            dict(action="input", type="key", key="Enter")]
    save_b = [*edit, dict(action="input", type="click", x=70, y=882),
              dict(action="input", type="key", key="s", mods=1)]
    original = a.read_bytes()
    shutil.copyfile(a, b)
    # Observe host requests separately. The desktop save counter only records successes.
    host = directory / "sdk"
    host.mkdir()
    for path in (a, b):
        shutil.copyfile(path, host / path.name)
    result["only-one-attempt"] = subprocess.check_output(
        [sys.executable, "-B", ROOT / "scripts/aster_sheet_host.py"], cwd=host,
        input=value(row, "edit"), text=True, timeout=40).strip()
    tabs, clean = tab_snapshot(a, b, [])
    committed, changed = tab_snapshot(a, b, edit)
    require([t["undoDepth"] for t in committed] == [0, 1] and a.read_bytes() == b.read_bytes() == original,
            "Committing A changed B history or wrote either file")
    state = desktop([b, a], save_b)
    check_isolated_sheet_save(state, a.read_bytes(), b.read_bytes(), original)
    result["b-unchanged"] = sheet_summary(b)
    result.update({"a-initial-label": tabs[1]["name"], "b-initial-label": tabs[0]["name"],
                   "a-initially-clean": clean[1], "b-initially-clean": clean[0],
                   "a-dirty": changed[1], "b-clean": changed[0]})
    for key, extra in (("a-file", []), ("undo-file", [UNDO, SAVE]), ("redo-file", [UNDO, SAVE, REDO, SAVE])):
        workbook(a)
        shutil.copyfile(a, b)
        actions = [*save_b, dict(action="input", type="click", x=255, y=882), SAVE]
        state = desktop([b, a], actions + extra)
        require(state["saveCount"] == 1 + len(extra)//2 and not state["dirty"], "wrong A save count")
        result[key] = sheet_summary(a)
        require(state["activeTab"] == 1 and sheet_summary(b) == result["b-unchanged"]
                and not state["tabs"][0]["dirty"] and state["tabs"][0]["undoDepth"] == 0,
                "A history changed B")
    result["reopened-no-history"] = reopen(a)["undoDepth"] == 0
    result["reopened-cell"] = sheet_summary(a)["firstCell"]
    return result


def presentation(row, directory):
    host = row["suite"] == "studio-host"
    note = value(row, "edit-note" if host else "edit-notes")
    a, b = directory / "A.pptx", directory / "B.pptx"
    fixtures.make_pptx(a, TITLES)
    data = parts(a)
    for i, name in enumerate(TITLES, 1):
        key = f"ppt/slides/slide{i}.xml"
        data[key] = data[key].replace("<p:cSld>", f'<p:cSld name="{name}">')
    fixtures.write_zip(a, data)
    shutil.copyfile(a, b)
    before = b.read_bytes()
    edit = dict(action="set_notes", index=0, text=note)
    if host:
        _, changed = tab_snapshot(a, b, [edit])
        _, clean = tab_snapshot(a, b, [edit, SAVE])
        badges = {"a-dirty": changed[1], "b-clean": changed[0], "clean": sum(clean)}
        # Reset the source for the independent save-count and reopen check.
        shutil.copyfile(b, a)
    state = desktop([b, a] if host else [a], [edit, SAVE])
    require(state["saveCount"] == 1 and not state["dirty"] and b.read_bytes() == before, "notes save")
    fresh = reopen(a)
    require(fresh["deckSlides"] == 3 and fresh["noteBytes"] == len(note.encode()), "notes reopen")
    verify_notes(a, note)
    names = [xml(a, f"ppt/slides/slide{i}.xml").find("{*}cSld").get("name") for i in range(1, 4)]
    if host:
        return {**badges, "actual-pptx": [dict(name=name, **({"notes": note} if i == 0 else {}))
                                for i, name in enumerate(names)], "notes-preserved": note,
                "names-preserved": names == TITLES, "no-reopened-history": fresh["undoDepth"] == 0}
    return {"notes-preserved": note, **{k+"-name-preserved": names[i] == TITLES[i]
                                         for i, k in enumerate(("cover", "second", "third"))}}


def tracked_document(path):
    fixtures.make_docx(path, ["Original"])
    data = parts(path)
    data["word/document.xml"] = data["word/document.xml"].replace("</w:p>",
        '<w:ins w:id="1" w:author="Reviewer"><w:r><w:t>Reviewed</w:t></w:r></w:ins></w:p>')
    data["word/settings.xml"] = (f'<w:settings xmlns:w="{fixtures.W_NS}">'
                                 '<w:trackRevisions w:val="false"/></w:settings>')
    data["word/_rels/document.xml.rels"] = (
        f'<Relationships xmlns="{fixtures.REL_NS}"><Relationship Id="rId1" '
        f'Type="{fixtures.DOC_REL}/settings" Target="settings.xml"/></Relationships>')
    data["[Content_Types].xml"] = data["[Content_Types].xml"].replace("</Types>",
        '<Override PartName="/word/settings.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml"/></Types>')
    fixtures.write_zip(path, data)


def word_summary(path):
    ns = "{" + fixtures.W_NS + "}"
    body = xml(path, "word/document.xml")
    ins = list(body.iter(ns+"ins"))
    tracking = xml(path, "word/settings.xml").find(ns+"trackRevisions").get(ns+"val")
    return dict(tracking=tracking != "false", trackingXml=tracking, insertions=len(ins),
                revisionText="".join(t.text or "" for node in ins for t in node.iter(ns+"t")),
                revisionAuthors=[node.get(ns+"author") for node in ins],
                text="".join(t.text or "" for t in body.iter(ns+"t")))


def word_host(row, directory, lib):
    a, b = directory / "A.docx", directory / "B.docx"
    tracked_document(a)
    shutil.copyfile(a, b)
    versions, attempts = {}, []

    def load(path):
        doc = lib.call("session_open", lib.runtime, b"docx", path.read_bytes(), 0)
        require(doc > 0, f"DOCX open status {doc}")
        versions[doc] = b"v0"
        require(lib.call("storage_bind", doc, b"v0") == 0, "storage bind")
        return doc

    def edit(doc, step):
        command = json.dumps(dict(action="type_text", text=value(row, step)), ensure_ascii=False).encode()
        require(lib.call("session_execute", doc, 0, command) == 1, "tracked DOCX edit rejected")

    def dirty(doc):
        return json.loads(lib.read("session_snapshot", doc))["dirty"]

    def save(doc, file, status=0):
        rev = lib.call("session_revision", doc)
        ticket = lib.call("storage_begin", doc, rev, versions[doc])
        require(ticket > 0, f"begin save {ticket}")
        content = lib.read("storage_export", doc, ticket)
        attempts.append(status)
        version = b"" if status else f"v{len(attempts)}".encode()
        if not status:
            file.write_bytes(content)
            versions[doc] = version
        require(lib.call("storage_finish", doc, ticket, status, version) == status, "save response")
        require(lib.read("storage_version", doc) == versions[doc], "wrong external version")
        if not status:
            require(not dirty(doc), "successful write left document dirty")

    first = load(a)
    if row["name"].startswith("word-tracking"):
        edit(first, "plain-edit")
        save(first, a)
        one = word_summary(a)
        require(lib.call("session_close", first, 0) == 0, "reopen close")
        first = load(a)
        edit(first, "second-edit")
        save(first, a)
        return {"file-one": one, "file-two": word_summary(a)}
    original = a.read_bytes()
    second = load(b)
    edit(first, "draft-a")
    save(second, b)
    result = {"one-attempt": str(len(attempts))}
    require(dirty(first) and not dirty(second), "session isolation")
    save(first, a, -8)
    require(a.read_bytes() == original and lib.call("session_close", first, 0) == -6,
            "rejected write changed disk or allowed clean close")
    result.update({"still-one-write": str(attempts.count(0)), "draft-remains-dirty": dirty(first),
                   "disk-unchanged": word_summary(a)})
    save(first, a)
    return {**result, "draft-saved": word_summary(a), "three-attempts": str(len(attempts))}


def word(row, directory):
    # A dedicated process prevents the singleton K runtime from affecting other probes.
    run = subprocess.run([sys.executable, "-B", Path(__file__).resolve(), "--word-host"],
                         cwd=directory, input=json.dumps(row), text=True, capture_output=True, timeout=40)
    require(run.returncode == 0, run.stderr[-600:] or f"word host exit {run.returncode}")
    return json.loads(run.stdout)


def markdown(row, directory):
    path = directory / "history.md"
    name = row["name"]
    visual, source, split = (dict(action="input", type="click", x=x, y=18) for x in (1136, 1190, 1242))
    bold = dict(action="input", type="click", x=215, y=18)

    def key(k, mods=1):
        return dict(action="input", type="key", key=k, mods=mods)

    actions, result = [], {}

    def snapshot(assertion, mode, *steps):
        actions.extend(steps)
        path.write_text("" if name.startswith("unicode") else "Alpha", encoding="utf-8")
        state = desktop([path], actions + [key("s", 2)])
        require(state["mdMode"] == mode and not state["dirty"] and state["saveCount"] == 1,
                f"Markdown save or mode {assertion}")
        result[assertion] = path.read_text("utf-8")

    if name.startswith("unicode"):
        snapshot("typed", 0, visual, key("a"), dict(action="input", type="text", text=value(row, "unicode")))
        snapshot("undone", 0, key("z"))
        snapshot("redone", 0, key("z", 5))
        snapshot("source-undone", 1, source, key("z", 2))
        snapshot("source-redone", 1, key("y", 2))
        snapshot("source-intact", 2, split)
        result["saved"] = path.read_text("utf-8")
    else:
        forward = name.startswith("visual")
        select = [key("a")] if forward else [key("ArrowLeft", 0)]*5 + [key("ArrowRight", 4)]*5
        snapshot("formatted", int(not forward), visual if forward else source, *select, bold)
        actions.append(source if forward else visual)
        path.write_text("Alpha", encoding="utf-8")
        switched = desktop([path], actions)
        require(switched["mdMode"] == int(forward) and switched["saveCount"] == 0
                and path.read_bytes() == b"Alpha", "Unexpected mode or early Markdown write")
        snapshot("undone", int(forward), key("z"))
        result["history-retained"] = (switched["undoDepth"] == 1 and switched["redoDepth"] == 0
                                      and switched["dirty"] and result["undone"] == "Alpha")
        snapshot("redone", int(forward), key("z", 5))
        if forward:
            snapshot("selection-and-bold-retained", 0, visual, dict(action="input", type="text", text="Z"))
            snapshot("typing-undone", 0, key("z"))
            snapshot("typing-redone", 0, key("z", 5))
    reopen(path)
    return result


def pdf_host(row, directory):
    run = subprocess.run([sys.executable, "-B", Path(__file__).resolve(), "--pdf-host"],
                         cwd=directory, input=json.dumps(row), text=True, capture_output=True, timeout=40)
    require(run.returncode == 0, run.stderr[-600:] or f"PDF host exit {run.returncode}")
    return json.loads(run.stdout)


def run_pdf_host():
    from aster_pdf_journeys import host_project
    lib = Library()
    try:
        result = host_project(json.load(sys.stdin), Path.cwd(), lib, require)
        require(lib.call("runtime_destroy", lib.runtime) == 0, "PDF host session leak")
        print(json.dumps(result))
    finally:
        lib.lib.k_exit()


def run_word_host():
    row = json.load(sys.stdin)
    lib = Library()
    try:
        print(json.dumps(word_host(row, Path.cwd(), lib), ensure_ascii=False))
    finally:
        lib.lib.k_exit()


def build_probe(source, directory):
    exe = directory / source.stem
    subprocess.run([k_compiler(), "build", source, "--offline", "--locked", "--debug", "-o", exe],
                   cwd=ROOT, check=True, env=tool_env(), timeout=300, stdout=sys.stderr)
    return exe


def raster_probe(source, directory, *args, exe=None):
    if exe is None:
        exe = build_probe(source, directory)
    return subprocess.check_output([exe, *args], cwd=ROOT, env=tool_env(), text=True, timeout=60).strip()


def format_motion(row, directory, *, exe=None):
    reduced = row["suite"] == "controls-reduced-motion"
    steps = {s["id"]: s["acl"] for s in row["steps"]}
    require('role("button", "Format")' in steps["open-dialog"] and
            'role("button", "关闭")' in steps["close-dialog"], "Changed dialog actions")
    if not reduced:
        require("aster-dialog-in:end:0.16" in steps["entrance-complete"] and
                "aster-dialog-out:end:0.2" in steps["exit-complete"], "Changed dialog durations")
    result = raster_probe(MOTION_PROBE, directory, "reduce" if reduced else "normal", exe=exe)
    enter, leave, frames, shown, removed, focus = map(int, result.split("|"))
    require(all(bit in (0, 1) for bit in (shown, removed, focus)) and frames >= 0, "Invalid format sample")
    observed = {"removed": bool(removed), "invoker-focus": bool(focus)}
    if reduced:
        observed.update({"shown": bool(shown), "no-dialog-animation": "" if enter == leave == frames == 0 else "animated"})
    else:
        require(shown and (enter, leave) == (160, 200) and frames >= 2, "Missing dialog transition")
    return observed


def prompt_escape(row, directory, *, exe=None):
    steps = {s["id"]: s["acl"] for s in row["steps"]}
    require('key = "Escape"' in steps["cancel-prompt"] and "stable_for_ms = 300" in steps["stays-closed"]
            and "sample_interval_ms = 25" in steps["stays-closed"], "Prompt timing or key changed")
    field, state, samples, owner = raster_probe(PROMPT_PROBE, directory, exe=exe).split("|")
    return {"field-focus": field == "url", "stays-closed": state == "closed" and samples == "13",
            "invoker-focus": owner == "returned"}


def pdf_phone(row, directory):
    from aster_pdf_journeys import reference_pdf
    phone = next(s["acl"] for s in row["steps"] if s["id"] == "phone")
    require("width = 375 height = 812" in " ".join(phone.split()) and value(row, "query") == "Alpha",
            "Narrow PDF input changed")
    path = directory / "feedback.pdf"
    source, _ = reference_pdf(row, path)
    count, status, retry = raster_probe(PHONE_PROBE, directory, path).split("|")
    require(count == "1 / 3" and retry == "retry" and path.read_bytes() == source,
            "Missing search count, retry or unchanged reference")
    # The K probe checks all ink pixels of uncut reference labels against
    # the rendered toolbar before emitting either observation.
    return {"search-result-inside-toolbar": True, "search-result-in-viewport": True,
            "failure-visible": status, "failure-inside-toolbar": True, "failure-in-viewport": True}


PDF_DRAFTS = {
    "new-text-annotation-save-reopen": "real-input-observed",
    "text-edit-after-toolbar-focus": "real-input-observed",
    "keyboard-save-keeps-text-editing": "caret-and-focus-retained",
    "backspace-edits-text": "native-text-edited",
}


def pdf_events(row, directory, *, pdf_text=None):
    from aster_pdf_journeys import project

    def observe(path, actions, continued):
        script = directory / "pdf-input.json"
        script.write_text(json.dumps(actions))
        return raster_probe(PDF_TEXT_PROBE, directory, path, script,
                            "continued" if continued else "initial", exe=pdf_text)

    result = project(row, directory, desktop, reopen, require, observe)
    if row["name"] == "navigation-save-reopen":
        host = directory / "sdk"
        host.mkdir()
        result.update(pdf_host(row, host))
    return result


def proofing_events(row, directory, *, exe=None, prompt=None):
    from test_word_desktop_proofing import desktop as drive, key, click, text, SAVE
    name = row["name"]
    path = directory / "Proofing.docx"
    fixtures.make_docx(path, ["ABCDEF"])
    original = path.read_bytes()
    narrow = name == "narrow-proofing-layout"
    width = 420 if narrow else 1280
    select = dict(action="select_text", paragraph=1, start=1, end=5)
    trigger = click(56, 709) if narrow else click(1038, 705)
    apply = click(340, 550) if narrow else click(780, 550)
    choose = click(180, 274) if narrow else click(640, 274)
    escape = key("Escape")

    def dialog(steps, locale="zh-CN"):
        state = drive(APP, path, [select, trigger, *steps], width=width, locale=locale)
        require(not state["dirty"] and not state["undoDepth"] and path.read_bytes() == original,
                "Unconfirmed language changed the document")
        return state["dialog"] != 0

    opening = directory / "open.json"
    opening.write_text(json.dumps([select, trigger]))
    if name == "localized-dialog-close":
        require(dialog([], "en-US"), "English dialog missing")
        title, close, focus = raster_probe(PROOFING_PROBE, directory, path, str(width), opening, "en-US", exe=exe).split("|")
        ok, cancel, returned = raster_probe(PROMPT_PROBE, directory, "en-US", exe=prompt).split("|")
        return {"localized-title": title, "localized-close": close,
                "dialog-closed": not dialog([click(794, 154)], "en-US"), "invoker-focus": focus == "returned",
                "localized-confirm": ok, "localized-cancel": cancel, "prompt-invoker-focus": returned == "returned"}
    require(dialog([]), "Proofing did not open")
    if name == "picker-search-and-nested-escape":
        from test_word_fonts import search
        choose_step = next(s["acl"] for s in row["steps"] if s["id"] == "choose")
        require('key = "Enter"' in choose_step, "Changed font activation")
        # Keep the independent proofing dialog on the original bytes.
        result = {"dialog-retained": dialog([escape]), "dialog-closed": not dialog([escape, escape])}
        result.update(search(APP, path, select, value(row, "search-by-keyword")))
        return result
    if name == "proofing-keyboard-without-query":
        edit = [key("ArrowDown"), key("Enter")]
    elif name == "proofing-custom-draft-and-tab":
        step = next(s for s in row["steps"] if s["id"] == "custom-language")
        edit = [text(json.loads(re.search(r' value = (".*") \}$', step["acl"])[1])), key("Tab")]
    else:
        edit = [choose]
    # Escape closes the dialog only when the suggestion list has already collapsed.
    require(dialog(edit), "Suggestion selection prematurely closed dialog")
    collapsed = not dialog([*edit, escape])
    editing = directory / "edit.json"
    editing.write_text(json.dumps(edit))
    receipt = raster_probe(PROOFING_PROBE, directory, path, str(width), opening, editing, exe=exe)
    draft, focus, menu, samples = receipt.split("|")
    require(path.read_bytes() == original, "Proofing draft changed the file")
    result = {"input-collapsed": collapsed}
    if narrow or name == "proofing-pointer-close":
        result["menu-stays-closed"] = menu == "closed" and samples == "13"
    else:
        result["menu-closed"] = menu == "closed"
    if narrow:
        # The probe checks all four rendered corners and twice toggles the field by pointer.
        require("width = 420 height = 720 scale = 1" in next(s["acl"] for s in row["steps"] if s["id"] == "narrow"),
                "Changed narrow viewport")
        result.update({"dialog-fits": True, "input-reachable": True})
    else:
        result["draft-preserved" if name == "proofing-custom-draft-and-tab" else "value-preserved"] = draft
        if name == "proofing-pointer-close":
            result["input-focus"] = focus == "0"
        if name == "proofing-custom-draft-and-tab":
            result["next-control-focus"] = focus == "1"
    state = drive(APP, path, [select, trigger, *edit, apply, SAVE], width=width)
    require(state["dialog"] == 0 and state["saveCount"] == state["undoDepth"] == 1
            and not state["dirty"] and reopen(path)["undoDepth"] == 0, "Language commit or reopen")
    root = xml(path, "word/document.xml")
    runs = root.findall(".//{*}p/{*}r")
    require([r.findtext("{*}t") for r in runs] == ["A", "BCDE", "F"] and
            all(r.find("{*}rPr/{*}lang") is None for r in (runs[0], runs[-1])), "Patch crossed selection")
    language = runs[1].find("{*}rPr/{*}lang").get("{" + fixtures.W_NS + "}val")
    require(language, "Missing Latin language")
    if narrow:
        return {**result, "apply-reachable": language == "en-GB"}
    return {**result, "exact-editor-patch": {"languages": {"latin": language}}}


def markdown_events(row, directory):
    from test_aster_markdown_journeys import replay, SHORTCUTS
    result = replay(APP, directory / "进入编辑器.md", row, row["name"] != SHORTCUTS)
    return {key: data["observed"] for key, data in result["observations"].items()
            if data["method"] != "unverified-focus"}


# Keys are original ACL assertion IDs. File-level projections of visible labels
# and dirty flags never count as native presentation or focus evidence.
PROBES = {
    "dialog-motion-lifetime": (format_motion, "removed invoker-focus"),
    "dialog-reduced-motion-lifetime": (format_motion, "shown removed invoker-focus no-dialog-animation"),
    "prompt-escape-stays-closed": (prompt_escape, "field-focus stays-closed invoker-focus"),
    "localized-dialog-close": (
        proofing_events, "localized-title localized-close dialog-closed invoker-focus "
        "localized-confirm localized-cancel prompt-invoker-focus"),
    "picker-search-and-nested-escape": (proofing_events, "one-suggestion picker-closed trigger-focus dialog-retained dialog-closed"),
    "proofing-pointer-close": (proofing_events, "input-collapsed menu-stays-closed value-preserved input-focus exact-editor-patch"),
    "proofing-keyboard-without-query": (proofing_events, "input-collapsed menu-closed value-preserved exact-editor-patch"),
    "proofing-custom-draft-and-tab": (proofing_events, "input-collapsed menu-closed draft-preserved next-control-focus exact-editor-patch"),
    "narrow-proofing-layout": (proofing_events, "input-collapsed dialog-fits input-reachable menu-stays-closed apply-reachable"),
    "narrow-search-and-save-failure-feedback": (
        pdf_phone, "search-result-inside-toolbar search-result-in-viewport failure-visible failure-inside-toolbar failure-in-viewport"),
    "text-edit-after-toolbar-focus": (pdf_events, "real-input-observed actual-annotation-contents"),
    "source-failure-retry": (pdf_host, "all-pages retried-source"),
    "read-only-pdf": (pdf_host, "no-save-action no-organizer no-annotation-tool navigation-allowed no-host-write"),
    "rotation-save-refused-recovery": (pdf_host, "failure-visible saved-status"),
    "rotation-save-rejection-recovery": (pdf_host, "failure-visible undo-available saved-status correct-pages source-loaded-twice"),
    "page-extraction-file-fidelity": (pdf_events, "physical-extracted-page original-source-untouched all-original-pages"),
    "page-splitting-file-fidelity": (pdf_events, "both-physical-output-files source-untouched"),
    "merge-file-upload-and-undo": (pdf_events, "merged-page-rotation-preserved original-rotations"),
    "navigation-save-reopen": (pdf_events, "page-two source-widths loaded-twice all-pages"),
    "rotation-undo-redo-file-fidelity": (pdf_events, "page-order-and-sizes three-real-saves"),
    "page-reorder-file-fidelity": (pdf_events, "rotations-follow-pages two-saves order-survives-pdfium-reopen"),
    "page-deletion-and-undo": (pdf_events, "surviving-rotations all-rotations-restored"),
    "blank-page-insertion-and-undo": (pdf_events, "rotations-preserved four-pages original-rotations"),
    "search-navigation-and-clear": (pdf_events, "second-page first-page last-page query-cleared search-focus-returned results-disabled no-write"),
    "new-text-annotation-save-reopen": (pdf_events, "real-input-observed actual-annotation-contents second-save text-survives-reopen"),
    "backspace-edits-text": (pdf_events, "native-text-edited annotation-retained"),
    "keyboard-save-keeps-text-editing": (pdf_events, "caret-and-focus-retained current-draft-saved second-save-accepted continued-text-saved"),
    "saving-does-not-add-undo-step": (pdf_events, "second-save-accepted one-undo-reverts-one-change"),
    "text-undo-redo-preserves-annotation": (pdf_events, "text-history-preserves-annotation"),
    "shortcuts-stay-inside-editor": (markdown_events, "no-link-dialog no-format no-save"),
    "table-history-keeps-cell-selection": (
        markdown_events, "table-created table-undone cell-focus first-cell-edited cell-edit-undone cell-edit-redone table-intact"),
    "split-task-checkbox-history": (
        markdown_events, "checked-source undo-available unchecked-source redone-source"),
    "document-edit-history-docx": (document, "edited original-restored edit-restored docx-text-preserved"),
    "spreadsheet-remains-editable-after-xlsx": (
        spreadsheet, "cell-cleared xlsx-text-preserved reopened-cell-editable second-edit-preserved sheet-name-preserved"),
    "presentation-names-notes-pptx": (
        presentation, "cover-name-preserved second-name-preserved third-name-preserved notes-preserved"),
    "recalculated-results-reach-the-existing-change-callback": (
        derived_import, "controlled-result no-initial-history result-preserved formula-preserved"),
    "word-tracking-off-and-real-file-reopen": (word, "file-one file-two"),
    "word-hidden-tab-and-refused-save-recovery": (
        word, "one-attempt still-one-write draft-remains-dirty disk-unchanged draft-saved three-attempts"),
    "spreadsheet-tab-isolation-history-and-real-file-reopen": (
        spreadsheet, "a-initial-label b-initial-label a-initially-clean b-initially-clean a-dirty b-clean "
        "initial-file no-initial-history only-one-attempt b-unchanged a-file undo-file redo-file reopened-cell reopened-no-history"),
    "presentation-native-notes-save-and-reopen": (
        presentation, "a-dirty b-clean clean actual-pptx notes-preserved names-preserved no-reopened-history"),
    "visual-to-source-history": (
        markdown, "formatted history-retained undone redone editing-focus selection-and-bold-retained typing-undone typing-redone"),
    "source-to-visual-history": (markdown, "formatted history-retained undone redone"),
    "unicode-history-and-save": (markdown, "typed undone redone source-undone source-redone source-intact saved"),
}


def expected(row, key):
    if row["suite"] == "studio-host":
        acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
        if key in {"format-color", "editor-color"}:
            return json.loads(value(row, key))
        if key == "single-editor-chrome":
            require("data-workspace-toolbar" in acl and "visible_count = 0" in acl, "Changed workspace toolbar")
            return 0
        predicates = {"host-theme": "[data-theme='light'][data-color-scheme='light']",
                      "write-rejection-enabled": " checked = ", "write-rejection-disabled": " unchecked = ",
                      "failure-cleared": "visible_count = 0"}
        if key in predicates:
            require(predicates[key] in acl, f"Changed Studio assertion {key}")
            return True
    if key in {"cancel-result", "normal-motion", "platform-preference"}:
        return value(row, key)
    if row["name"] in ("dialog-motion-lifetime", "dialog-reduced-motion-lifetime"):
        if key == "no-dialog-animation":
            return value(row, key)
        predicate = {"shown": 'visible = role("dialog", "Format")', "removed": 'hidden = role("dialog", "Format")',
                     "invoker-focus": 'focused = role("button", "Format")'}[key]
        require(predicate in next(step["acl"] for step in row["steps"] if step["id"] == key), "Changed format target")
        return True
    if key == "only-one-attempt":
        acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
        require("""target = css("output[aria-label='Write attempts']")""" in acl, "Changed host counter")
        return value(row, key)
    if key == "history-retained":
        acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
        require('enabled = role("button", "撤销")' in acl, "Missing enabled Undo assertion")
        return True
    if row["suite"] == "studio-host" and key in {"a-initially-clean", "b-initially-clean", "a-dirty", "b-clean", "clean"}:
        acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
        match = re.search(r"visible_count = (\d+) ", acl)
        require(match and "[role=img]" in acl, f"Missing tab badge expectation {key}")
        return int(match[1])
    if row["suite"] == "controls-journeys":
        if row["name"] in {"base-control-layout", "picker-search-and-nested-escape"}:
            acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
            if key == "chosen":
                require("output[aria-label='Selected font']" in acl, "Changed font output")
                return value(row, key)
            checks = {
                "pending-disabled": ('disabled = role("button", "Pending action")',),
                "pending-preserves-target": ('target = role("button", "Pending action")',
                                             'relative_to = role("button", "Idle action")', 'layout = "same_size"'),
                "text-field-and-picker-height": ('target = role("textbox", "Name")',
                                                 ".ds-dialog button[role='combobox']", 'layout = "same_height"'),
                "field-reachable": ('pointer_reachable = role("textbox", "Name")',),
                "field-focus": ('focused = role("textbox", "Name")',),
                "menu-visible": ('visible = role("listbox", "Font")',),
                "menu-closed": ('hidden = role("listbox", "Font")',),
                "nested-trigger-focus": ("""focused = css(".ds-dialog [role='combobox']")""",),
                "return-to-owner": ('focused = role("button", "Format")',),
            }
            if key in checks:
                require(all(token in acl for token in checks[key]), f"Changed inspector target {key}")
                if key in {"pending-preserves-target", "text-field-and-picker-height"}:
                    require(re.search(r"tolerance_px = 0\s*}", acl), "Changed layout tolerance")
                return True
        if row["name"] == "picker-search-and-nested-escape" and key in ("one-suggestion", "picker-closed", "trigger-focus"):
            acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
            if key == "one-suggestion":
                count = re.search(r"visible_count = ([0-9]+)", acl)
                require(count and """target = css("[role='option']")""" in acl, "Changed font option count")
                return int(count[1])
            predicate = 'hidden = role("listbox", "Font")' if key == "picker-closed" else 'focused = role("combobox", "Font")'
            require(predicate in acl, "Changed font control")
            return True
        if key == "exact-editor-patch":
            return json.loads(value(row, key))
        if key in ("invoker-focus", "prompt-invoker-focus"):
            owner = "Proofing" if key == "invoker-focus" and row["name"] == "localized-dialog-close" else "Prompt"
            acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
            require(f'focused = role("button", "{owner}")' in acl, "Changed invoking button")
            return True
        if key in ("localized-close", "localized-confirm", "localized-cancel"):
            predicate = {"localized-close": "pointer_reachable", "localized-confirm": "enabled",
                         "localized-cancel": "visible"}[key]
            acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
            button = re.search(predicate + r' = role\("button", "([^"]+)"\)', acl)
            require(button, "Missing localized button or action")
            return button[1]
        if key == "localized-title":
            acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
            title = re.search(r'visible = role\("dialog", "([^"]+)"\)', acl)
            require(title, "Missing localized title")
            return title[1]
        if key == "next-control-focus":
            acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
            require('focused = role("button", "拉丁文字跟随样式")' in acl, "Changed proofing focus target")
            return True
        if key in {"draft-preserved", "value-preserved"}:
            return value(row, key)
        if key in {"menu-closed", "menu-stays-closed"}:
            acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
            require('hidden = role("listbox", "Suggestions")' in acl, "Changed suggestion list")
            if key == "menu-stays-closed":
                require("stable_for_ms = 300 sample_interval_ms = 25" in acl, "Changed sampling interval")
            return True
        predicate = {"input-focus": "focused", "dialog-fits": "in_viewport", "input-reachable": "pointer_reachable",
                     "field-focus": "focused", "stays-closed": "hidden", "dialog-closed": "hidden", "dialog-retained": "visible",
                     "input-collapsed": "collapsed", "apply-reachable": "pointer_reachable"}[key]
        acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
        require(f"{predicate} = role(" in acl, f"Missing {predicate} assertion")
        return True
    if row["suite"].startswith("pdf-"):
        if key == "order-survives-pdfium-reopen":
            acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
            require("""target = css("output[aria-label='Saved widths']")""" in acl, "Changed PDF width target")
        if PDF_DRAFTS.get(row["name"]) == key:
            acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
            require('target = role("textbox", "Annotation input")' in acl, "Changed PDF input target")
            return value(row, key)
        predicates = {
            "retry-available": 'visible = role("button", "Retry")',
            "last-saved-file-retained": 'disabled = role("button", "Reopen saved PDF")',
            "all-pages": 'visible = role("button", "Page 3")',
            "all-original-pages": 'visible = role("button", "Page 3")',
            "four-pages": 'visible = role("button", "Page 4")',
            "search-focus-returned": """focused = css("input[type='search'][aria-label='Search in PDF']")""",
            "results-disabled": 'disabled = role("button", "Next search result")',
            "undo-available": 'enabled = role("button", "Undo")',
        }
        if key in predicates:
            acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
            require(predicates[key] in acl, f"Changed PDF interaction assertion {key}")
            return True
        if row["name"] == "read-only-pdf" and key.startswith("no-") and key != "no-host-write":
            acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
            label = {"no-save-action": "Save", "no-organizer": "Organize PDF pages",
                     "no-annotation-tool": "Free Text"}[key]
            require(f'hidden = role("button", "{label}")' in acl, f"Changed read-only assertion {key}")
            return True
        if row["name"] == "narrow-search-and-save-failure-feedback" and key not in {"failure-visible", "automatic-failure-visible"}:
            acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
            predicate = 'layout = "inside"' if key.endswith(("toolbar", "dialog")) else "viewport_coverage_at_least = 100"
            require(predicate in acl, f"Changed PDF layout assertion {key}")
            return True
        if (row["name"].startswith("rotation-save-") and key in {"failure-visible", "saved-status"}
                or key == "loaded-twice"):
            acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
            label = "Source loads" if key == "loaded-twice" else "PDF save status"
            require(f"""target = css("output[aria-label='{label}']")""" in acl, f"Changed PDF target {key}")
        scalar = value(row, key)
        if key in {"physical-extracted-page", "both-physical-output-files", "actual-annotation-contents", "text-survives-reopen", "annotation-retained",
                   "current-draft-saved", "continued-text-saved", "one-undo-reverts-one-change",
                   "text-history-preserves-annotation"}:
            return json.loads(scalar)
        return scalar
    if row["name"] in FOCUS and key == FOCUS[row["name"]][0]:
        _, _, action, letter = FOCUS[row["name"]]
        index = next(i for i, step in enumerate(row["steps"]) if step["id"] == key)
        after = row["steps"][index+1]
        require('focused = role("textbox", "Markdown 编辑区")' in row["steps"][index]["acl"]
                and after["id"] == action and after["action"] == "press"
                and f'key = "{letter}"' in after["acl"], "Changed Markdown focus target or subsequent key")
        return True
    if row["name"] in {"shortcuts-stay-inside-editor", "table-history-keeps-cell-selection",
                       "split-task-checkbox-history"}:
        acl = next(step["acl"] for step in row["steps"] if step["id"] == key)
        if key in {"no-link-dialog", "undo-available"}:
            predicate = "hidden" if key == "no-link-dialog" else "enabled"
            require(f"{predicate} = role(" in acl, f"Missing {predicate} assertion")
            return True
        if key in {"table-created", "table-intact"}:
            count = re.search(r"visible_count = ([0-9]+)", acl)
            require(count, "Missing table row count")
            return int(count[1])
        if key == "no-save":
            require(value(row, key) == "", "Expected no host save")
            return 0
    if key in {"no-initial-history", "reopened-no-history", "no-reopened-history", "draft-remains-dirty",
               "sheet-name-preserved", "names-preserved", "cover-name-preserved", "second-name-preserved",
               "third-name-preserved"}:
        return True
    if key == "original-restored":
        return "新项目方案"
    text = value(row, key)
    if key in {"file-one", "file-two", "disk-unchanged", "draft-saved", "actual-pptx",
               "initial-file", "a-file", "b-unchanged", "undo-file", "redo-file"}:
        return json.loads(text)
    return text


def evaluate(row, observed):
    item = PROBES.get(row["name"])
    channel = "uncovered" if not item else ("sdk_c_abi" if item[0] in (word, pdf_host) else "desktop_script")
    if item and (item[0] in (pdf_phone, prompt_escape, format_motion) or row["name"] == "spreadsheet-remains-editable-after-xlsx"
                 or item[0] == proofing_events):
        channel = "desktop_raster"
    if row["name"] == "page-reorder-file-fidelity":
        channel = "desktop_and_pdfium"
    if row["name"] in {"navigation-save-reopen", "spreadsheet-tab-isolation-history-and-real-file-reopen"}:
        channel = "sdk_and_desktop"
    if row["name"] in FOCUS:
        channel = "desktop_and_appkit"
    if row["name"] in PDF_DRAFTS:
        channel = "desktop_raster"
    if item and item[0] == derived_import:
        channel = "k_host_and_desktop"
    keys = item[1].split() if item else []
    require(set(observed) == set(keys) <= set(row["assertions"]), f"Invalid probe IDs {row['id']}")
    targets = {k: expected(row, k) for k in keys}
    mismatches = [k for k in keys if json.dumps(observed[k], sort_keys=True) != json.dumps(targets[k], sort_keys=True)]
    skipped = [k for k in row["assertions"] if k not in keys]
    gaps = ["native_events_focus_and_visibility"]
    if item:
        gaps.append("original_host_and_full_step_sequence")
    else:
        gaps.append("no_functional_probe")
    if skipped:
        gaps.append("unmapped_assertions")
    if mismatches:
        gaps.append("projection_mismatch")
    status = "uncovered" if not item else "mismatch" if mismatches else "partial"
    return dict(**row, probe=dict(channel=channel, status=status, expected=targets, observed=observed,
                                  mismatches=mismatches, unmapped=skipped),
                scenario_passed=False, gaps=gaps)


def summary(rows):
    probes = [r["probe"] for r in rows]
    return dict(scenarios=len(rows), steps=sum(len(r["steps"]) for r in rows),
                assertions=sum(len(r["assertions"]) for r in rows),
                projected=sum(len(p["observed"]) for p in probes),
                mismatches=sum(len(p["mismatches"]) for p in probes),
                untested=sum(len(p["unmapped"]) for p in probes),
                channels=dict(Counter(p["channel"] for p in probes)),
                statuses=dict(Counter(p["status"] for p in probes)),
                native=sum(p["channel"] == "desktop_and_appkit" for p in probes), complete=sum(r["scenario_passed"] for r in rows))


def exercise():
    hashes = inputs()
    raw, revision = reference()
    rows = []
    with tempfile.TemporaryDirectory(prefix="koffice-proofing-") as builds:
        exe = build_probe(PROOFING_PROBE, Path(builds))
        motion = build_probe(MOTION_PROBE, Path(builds))
        prompt = build_probe(PROMPT_PROBE, Path(builds))
        pdf_text = build_probe(PDF_TEXT_PROBE, Path(builds))
        for row in raw:
            observed = {}
            item = PROBES.get(row["name"])
            if item:
                with tempfile.TemporaryDirectory(prefix="koffice-journey-") as temp:
                    options = {"exe": exe, "prompt": prompt} if item[0] == proofing_events else {}
                    if row["name"] in PDF_DRAFTS:
                        options = {"pdf_text": pdf_text}
                    if item[0] == prompt_escape:
                        options = {"exe": prompt}
                    if item[0] == format_motion:
                        options = {"exe": motion}
                    observed = item[0](row, Path(temp), **options)
            if row["name"] in FOCUS:
                key, scenario, _, letter = FOCUS[row["name"]]
                evidence = native_focus()[scenario]
                observed[key] = evidence["window"] == evidence["responder"] and evidence["key"] == letter
            rows.append(evaluate(row, observed))
    report = dict(gate=OUT.name, ok=False, diagnostic_only=True, revision=revision,
                  inputs=hashes, summary=summary(rows), rows=rows)
    check_report(report)
    return report


def check_report(data):
    raw, revision = reference()
    require(data["gate"] == OUT.name and data["ok"] is False and data["diagnostic_only"] is True
            and data["revision"] == revision and data["inputs"] == inputs(), "Stale journey inputs")
    rows = data["rows"]
    require(len(rows) == len(raw) and {r["name"] for r in raw} >= set(PROBES), "Journey inventory mismatch")
    for row, ref in zip(rows, raw):
        require(row == evaluate(ref, row["probe"]["observed"]), f"Invalid evidence for {ref['id']}")
    result = summary(rows)
    require(data["summary"] == result, "Journey summary mismatch")
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--report-only", action="store_true")
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    target = OUT / "report.json"
    target.unlink(missing_ok=True)
    data = exercise()
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        path = Path(tmp) / "report.json"
        dump_json(path, data)
        path.replace(target)
    print(json.dumps(data["summary"], ensure_ascii=False))
    return 0 if args.report_only else 1


if __name__ == "__main__":
    if sys.argv[1:] == ["--pdf-host"]:
        run_pdf_host()
    elif sys.argv[1:] == ["--word-host"]:
        run_word_host()
    else:
        sys.exit(main())
