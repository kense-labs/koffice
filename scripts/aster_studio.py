"""Exercise KOffice through a disposable two-tab AppKit consumer."""
from pathlib import Path
import json
import shutil
import subprocess
import select

import aster_journeys as j
from gate_native_e2e import wait_for_idle_desktop
from gate_ga import require


def request(proc, key, **kwargs):
    proc.stdin.write(json.dumps(dict(key=key, **kwargs))+"\n")
    proc.stdin.flush()
    require(select.select([proc.stdout], [], [], 12)[0], f"Studio timed out during {key}")
    line = proc.stdout.readline()
    require(line, f"Studio terminated during {key}")
    data = json.loads(line)
    require(data["window"] > 0, "missing AppKit window")
    return data


def populate(path):
    if path.suffix == ".docx":
        j.tracked_document(path)
    elif path.suffix == ".xlsx":
        j.workbook(path)
    else:
        j.fixtures.make_pptx(path, j.TITLES)
        data = j.parts(path)
        for i, title in enumerate(j.TITLES, 1):
            key = f"ppt/slides/slide{i}.xml"
            data[key] = data[key].replace("<p:cSld>", f'<p:cSld name="{title}">')
        j.fixtures.write_zip(path, data)


def slide_notes(path):
    tree = j.xml(path, "ppt/notesSlides/notesSlide1.xml")
    return "".join(node.text or "" for node in tree.iter() if node.tag.endswith("}t"))


def exercise(row, root, exe):
    ext = {"word": "docx", "spreadsheet": "xlsx", "presentation": "pptx"}[row["name"].split("-")[0]]
    a, b = [root / f"{name}.{ext}" for name in "AB"]
    populate(a)
    shutil.copyfile(a, b)
    wait_for_idle_desktop(15)
    proc = subprocess.Popen([exe, ext], cwd=root, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    try:
        return run(row, root, proc, a, b)
    finally:
        proc.stdin.close()
        try:
            proc.wait(4)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
        proc.stdout.close()
        require(proc.returncode == 0, "AppKit host exit")


def run(row, root, proc, a, b):
    def event(key, **args):
        return request(proc, key, **args)

    def view(active, state, text, *, error=False):
        payload = {p.stem: dirty[p] for p in (a, b)}
        result = event("refresh", active=active.stem, error=error, value=text, **payload,
                       undo=state["undoDepth"] > 0, redo=state["redoDepth"] > 0)
        require(result["active"] == (active == a), "tab highlight")
        return result

    def activate(p):
        event(p.stem)
        return show(p)

    def show(p):
        state = j.desktop([p], [], capture=root / "preview.png")
        value = ""
        if p.suffix == ".xlsx":
            value = j.sheet_summary(p)["firstCell"]
        if p.suffix == ".docx":
            value = j.word_summary(p)["text"]
        if p.suffix == ".pptx" and "ppt/notesSlides/notesSlide1.xml" in j.parts(p):
            value = slide_notes(p)
        return view(p, state, value)

    dirty = {a: False, b: False}
    first = show(a)
    result = {"host-theme": first["light"]}
    if "single-editor-chrome" in row["assertions"]:
        result["single-editor-chrome"] = first["chrome"]
        editor, ribbon, tab, underline = first["colors"]
        def rgb(color):
            return "rgb(%d, %d, %d)" % tuple(bytes.fromhex(color[1:]))
        result["editor-color" if a.suffix == ".docx" else "format-color"] = dict(
            editorAccent=editor, ribbonAccent=ribbon, tabColor=rgb(tab), underline=rgb(underline))
    if a.suffix == ".docx":
        lib = j.Library()
        try:
            word(row, root, a, b, event, dirty, view, show, activate, lib, result)
            require(lib.call("runtime_destroy", lib.runtime) == 0, "live Word sessions")
        finally:
            lib.lib.k_exit()
        return result
    sheet = a.suffix == ".xlsx"
    if sheet:
        result.update({"initial-file": j.sheet_summary(a), "no-initial-history": not first["undo"],
                       "a-initial-label": first["a"], "b-initial-label": first["b"],
                       "a-initially-clean": first["A"], "b-initially-clean": first["B"]})
    text = event("type", value=j.value(row, "edit" if sheet else "edit-note"))["value"]
    actions = ([dict(action="input", type="click", x=210, y=125),
                dict(action="input", type="key", key="a", mods=1),
                dict(action="input", type="text", text=text),
                dict(action="input", type="key", key="Enter")] if sheet else
               [dict(action="set_notes", index=0, text=text)])
    original = a.read_bytes()
    scratch = root / ("draft" + a.suffix)

    # The desktop CLI is stateless. The per-tab command history is replayed
    # on a scratch file, and a successful save publishes only that tab.
    def replay():
        scratch.write_bytes(original)
        state = j.desktop([scratch], actions, capture=root / "preview.png")
        dirty[a] = state["dirty"]
        return view(a, state, text)

    changed = replay()
    result.update({"a-dirty": changed["A"], "b-clean": changed["B"]})
    if sheet:
        activate(b)
        event("save")
        state = j.desktop([b], [j.SAVE])
        require(a.read_bytes() == original and state["saveCount"] == 1, "saving B changed A")
        result["only-one-attempt"] = str(state["saveCount"])
        result["b-unchanged"] = j.sheet_summary(b)
        event("A")
        replay()
    for key, command in ([("a-file", None), ("undo-file", j.UNDO), ("redo-file", j.REDO)]
                         if sheet else [("actual-pptx", None)]):
        if command:
            event("undo" if command == j.UNDO else "redo")
            actions.append(command)
            replay()
        event("save")
        actions.append(j.SAVE)
        replay()
        require(not dirty[a], "save remained dirty")
        shutil.copyfile(scratch, a)
        if sheet:
            result[key] = j.sheet_summary(a)
        else:
            j.verify_notes(a, text)
            names = [j.xml(a, f"ppt/slides/slide{i}.xml").find("{*}cSld").get("name") for i in range(1,4)]
            result[key] = [dict(name=name, **({"notes": slide_notes(a)} if i == 0 else {}))
                           for i, name in enumerate(names)]
    event("open")
    opened = show(a)
    if sheet:
        require(j.sheet_summary(b) == result["b-unchanged"], "hidden tab mutated")
        result.update({"reopened-cell": opened["value"], "reopened-no-history": not opened["undo"]})
    else:
        result.update({"notes-preserved": opened["value"], "clean": opened["A"] + opened["B"],
                       "names-preserved": names == j.TITLES, "no-reopened-history": not opened["undo"]})
    return result


def word(row, root, a, b, event, dirty, view, show, activate, lib, result):
    call, read = lib.call, lib.read
    attempts = []
    accepted = []
    docs = {}
    def load(p):
        doc = call("session_open", lib.runtime, b"docx", p.read_bytes(), 0)
        require(doc > 0 and call("storage_bind", doc, b"original") == 0, "open Word")
        docs[p] = doc

    def close(p):
        require(call("session_close", docs[p], 0) == 0, "Word close")

    def render(p, error=False):
        doc = docs[p]
        rev = call("session_revision", doc)
        dirty[p] = json.loads(read("session_snapshot", doc))["dirty"]
        temp = root / "draft.docx"
        temp.write_bytes(read("session_export", doc, rev))
        state = j.desktop([temp], [], capture=root / "preview.png")
        return view(p, state, j.word_summary(temp)["text"], error=error)

    def append(step):
        before = j.word_summary(a)["text"]
        after = event("type", append=True, value=j.value(row, step))["value"]
        require(after.startswith(before), "Word insertion point")
        command = json.dumps(dict(action="type_text", text=after[len(before):])).encode()
        require(call("session_execute", docs[a], 0, command) == 1, "Word edit")
        render(a)

    def save(p):
        reject = event("save")["reject"]
        doc = docs[p]
        ticket = call("storage_begin", doc, call("session_revision", doc), read("storage_version", doc))
        require(ticket > 0, "begin Word save")
        data = read("storage_export", doc, ticket)
        attempts.append(p)
        if not reject:
            p.write_bytes(data)
            accepted.append(p)
        status = -8 if reject else 0
        require(call("storage_finish", doc, ticket, status, b"" if reject else b"saved") == status, "Word save")
        return render(p, status != 0)

    load(a)
    if "file-one" in row["assertions"]:
        for key, step in (("file-one", "plain-edit"), ("file-two", "second-edit")):
            if key == "file-two":
                event("open")
                load(a)
                show(a)
            append(step)
            save(a)
            result[key] = j.word_summary(a)
            close(a)
        return
    load(b)
    original = a.read_bytes()
    append("draft-a")
    activate(b)
    save(b)
    result["one-attempt"] = str(len(attempts))
    event("A")
    render(a)
    result["write-rejection-enabled"] = event("reject")["reject"]
    failed = save(a)
    require(failed["warning"] in next(step["acl"] for step in row["steps"] if step["id"] == "failure")
            and failed["warning"] and a.read_bytes() == original, "lost refusal or overwritten original")
    result.update({"draft-remains-dirty": failed["status"] == "未保存", "disk-unchanged": j.word_summary(a),
                   "still-one-write": str(len(accepted))})
    result["write-rejection-disabled"] = not event("reject")["reject"]
    retried = save(a)
    result.update({"failure-cleared": not retried["warning"], "draft-saved": j.word_summary(a),
                   "three-attempts": str(len(attempts))})
    close(a)
    close(b)
