"""Exercise the desktop collaboration service and clients as separate processes."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import json
import os
from pathlib import Path
import secrets
import select
import shutil
import socket
import subprocess
import tempfile
import threading
import time
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from check_format_ranges import exercise_edits
from toolchain import ROOT, dump_json, require_current_build, sha256_file


GUI = ROOT / "target/bin" / ("koffice.exe" if os.name == "nt" else "koffice")
CLI = ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli")
OUT = ROOT / "target/verification/collaboration"
ACTORS = {"owner": "张三", "edit": "李四", "comment": "王五", "view": "赵六"}
SAVE = {"action": "save"}
SYNC = {"action": "sync"}
COMMENT = "审阅意见 & 原文"
REPLY = "已核对 <回复>"
NOTES = "讲解计划 <&>\n第二行"


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def workspace_state(path):
    proc = subprocess.run([GUI, "--open", path], cwd=ROOT, timeout=30,
                          capture_output=True, text=True, encoding="utf-8")
    check(proc.returncode == 0, f"Offline reopen failed for {path.name}")
    state = json.loads(proc.stdout)
    check(state["ok"] and not state["dirty"] and "room" not in state,
          f"Wrong offline state for {path.name}")
    return state


class Room:
    def __init__(self, work, fixture):
        self.work = work
        self.seed = work / fixture.name
        shutil.copyfile(fixture, self.seed)
        self.digest = sha256_file(self.seed)
        self.journal = work / "session.log"
        self.members = work / "members.json"
        self.tokens = {role: secrets.token_hex(16) for role in ACTORS}
        self.issued_tokens = set(self.tokens.values())
        members = [dict(actor=who, role=role, token=self.tokens[role]) for role, who in ACTORS.items()]
        self.members.write_text(json.dumps(members, ensure_ascii=False), encoding="utf-8")
        self.members.chmod(0o600)
        self.port = None

    @contextmanager
    def serving(self, *, tls=None):
        port_file = self.work / f"port-{secrets.token_hex(8)}"
        env = os.environ.copy()
        env.pop("KOFFICE_ROOM_TOKEN", None)
        command = [GUI, "--open", self.seed, "--serve-room", self.journal,
                   "--members", self.members, "--port-file", port_file, "--room-port", "0"]
        if tls:
            command.extend(["--room-bind", "127.0.0.1", "--room-tls", tls])
        # Keep the exact process handle, including for failed startups.
        server = subprocess.Popen(command, cwd=ROOT, env=env, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        try:
            deadline = time.monotonic() + 15
            while time.monotonic() < deadline:
                check(server.poll() is None, f"{self.seed.name} server exited during startup")
                if port_file.exists():
                    value = port_file.read_text(encoding="ascii").strip()
                    if value:
                        self.port = int(value)
                        break
                time.sleep(0.025)
            check(self.port and 0 < self.port <= 65535, "Missing or invalid bound room port")
            yield
            check(server.poll() is None, "Room server terminated unexpectedly")
            check(sha256_file(self.seed) == self.digest, "Server changed the seed document")
            log = self.journal.read_bytes()
            check(log and all(key.encode("ascii") not in log for key in self.issued_tokens),
                  "Missing journal or exposed member token")
        finally:
            self.port = None
            if server.poll() is None:
                server.terminate()
            try:
                output, _ = server.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
                output, _ = server.communicate(timeout=5)
            check(all(key.encode() not in output for key in self.issued_tokens),
                  "Server output exposed a member token")

    def client(self, role, actions, tag, *, reject=None, seed=None, barrier=None, endpoint=None,
               ca=None, fetch=False, expected_role=None):
        # Reconnection always starts from the immutable seed, never from a
        # previously exported copy. Each process gets its own local file.
        local = self.work / (tag + self.seed.suffix)
        script = self.work / (tag + ".actions.json")
        state_file = self.work / (tag + ".state.json")
        check(not local.exists() and not state_file.exists(), "Reused client path")
        if not fetch or seed is not None:
            shutil.copyfile(seed or self.seed, local)
        before = sha256_file(local) if local.exists() else None
        script.write_text(json.dumps(actions, ensure_ascii=False), encoding="utf-8")
        token = self.tokens[role] if role in ACTORS else secrets.token_hex(16)
        if role not in ACTORS:
            self.issued_tokens.add(token)
        command = [GUI, "--open", local, "--room-port", str(endpoint or self.port),
                   "--script", script, "--output-state", state_file]
        if ca is not None:
            command.extend(["--room-host", "127.0.0.1", "--room-ca", ca])
        if fetch:
            command.append("--room-fetch")
        old_log = self.journal.read_bytes() if reject else None
        if barrier is not None:
            barrier.wait(timeout=15)
        proc = subprocess.run(command, cwd=ROOT, env={**os.environ, "KOFFICE_ROOM_TOKEN": token},
                              capture_output=True, text=True, encoding="utf-8", timeout=40)
        check(all(key not in proc.stdout + proc.stderr for key in self.issued_tokens),
              f"{tag}: token exposed on process output")
        if reject:
            check(proc.returncode == 1, f"{tag}: expected controlled rejection, got {proc.returncode}")
            check(reject in proc.stderr, f"{tag}: expected {reject}, got {proc.stderr[-200:]}")
            after = sha256_file(local) if local.exists() else None
            check(not state_file.exists() and before == after, f"{tag}: local mutation")
            check(self.journal.read_bytes() == old_log, f"{tag}: rejection changed journal")
            return
        check(proc.returncode == 0, f"{tag}: client rc={proc.returncode} {proc.stderr[-300:]}")
        raw = state_file.read_text(encoding="utf-8")
        check(all(key not in raw for key in self.issued_tokens), f"{tag}: state exposed a token")
        state = json.loads(raw)
        session = state["room"]
        check(state["ok"] and session["online"] and session["role"] == (expected_role or role)
              and session["actor"] == ACTORS[role],
              f"{tag}: wrong client identity")
        versions = session["versions"]
        check([v["version"] for v in versions] == list(range(1, session["revision"] + 1)),
              f"{tag}: missing or duplicate version")
        if SAVE in actions:
            check(not state["dirty"] and state["saveCount"] == 1, f"{tag}: failed local save")
        else:
            check(sha256_file(local) == (self.digest if fetch else before),
                  f"{tag}: local copy differs from the expected source")
        return state, local


def submission(fmt, i):
    payload = dict(text=f"协作-{fmt}-{i}", operationId=f"client-{fmt}-{i}")
    if fmt == "xlsx":
        return dict(action="set_cell", row=2, col=i, **payload)
    return dict(action="add_slide" if fmt == "pptx" else "type_text", **payload)


def room_request(room, role, surface, base=None, *, kind=0, row=0, value=""):
    """Use a pinned revision to exercise concurrent writers deterministically."""
    version = base["revision"] if base else 0
    room_id = base["room"] if base else ""
    event = dict(kind=kind if base else 0, sheet=0, row=row, col=0, delta=0,
                 actor="", time=0, id=secrets.token_hex(16), text=value, rev=version)
    payload = (f"{room.tokens[role]}\n{surface}-{room.digest}\n{room_id}\n"
               + json.dumps(event, separators=(",", ":"))).encode()
    with socket.create_connection(("127.0.0.1", room.port), timeout=5) as conn:
        conn.sendall(str(len(payload)).encode() + b"\n" + payload)
        with conn.makefile("rb") as stream:
            n = int(stream.readline(12))
            check(0 < n <= 4194304 + 8192, "Unexpected room response size")
            result = stream.read(n)
            check(len(result) == n, "Short room response")
            return result.split(b"\n", 1)[0]


def check_concurrent_paragraphs(room, paragraphs, expected):
    left = json.loads(room_request(room, "owner", "document"))
    right = json.loads(room_request(room, "edit", "document"))
    check(left["revision"] == right["revision"] == 2, "Unexpected shared DOCX base")
    accepted = room_request(room, "owner", "document", left, kind=10, row=1, value="甲：")
    check(json.loads(accepted)["revision"] == 3, "First paragraph edit missing")
    before = sha256_file(room.journal)
    conflict = room_request(room, "edit", "document", right, kind=10, row=1, value="冲突")
    check(conflict == b"ERR revision_conflict" and sha256_file(room.journal) == before,
          "Concurrent same-paragraph overwrite")
    merged = room_request(room, "edit", "document", right, kind=10, row=2, value="乙：")
    check(json.loads(merged)["revision"] == 4, "Concurrent disjoint paragraph edit rejected")
    state, path = room.client("view", [SYNC, SAVE], "merged-text")
    check(state["room"]["revision"] == 4 and paragraphs(path) ==
          ["甲：" + expected[0], "乙：" + expected[1], *expected[2:]], "Disjoint edits did not merge")
    stale = json.loads(room_request(room, "edit", "document"))
    state, restored = room.client("owner", [dict(action="restore_version", version=2), SAVE],
                                  "restored-text")
    check(state["room"]["revision"] == 5 and paragraphs(restored) == expected, "Text restore failed")
    before = sha256_file(room.journal)
    rejected = room_request(room, "edit", "document", stale, kind=1, value="旧分支")
    check(rejected == b"ERR revision_conflict" and sha256_file(room.journal) == before,
          "Write based on a restored branch was accepted")
    return state["room"]["versions"]


def stale_edit(room, *, notes=False):
    """Hold both clients at one baseline despite automatic sync on desktop startup."""
    def exchange(role, base=None, value=""):
        surface = "presentation" if notes else "spreadsheet"
        return room_request(room, role, surface, base, kind=12 if notes else 1,
                            row=0 if notes else 3, value=value)

    first = json.loads(exchange("owner"))
    second = json.loads(exchange("edit"))
    check(first["room"] == second["room"] and first["revision"] == second["revision"] == 2,
          "Writers did not join the same baseline")
    check(json.loads(exchange("owner", first, NOTES if notes else "accepted"))["revision"] == 3,
          "Missing first update")
    before = sha256_file(room.journal)
    check(exchange("edit", second, "rejected") == b"ERR revision_conflict", "Stale update accepted")
    check(sha256_file(room.journal) == before, "Conflict modified the journal")
    # Joining replays the editor's own newly created page. Select the
    # explicit target before reading the active page's note byte count.
    actions = [SYNC, dict(action="select_slide", index=0), SAVE] if notes else [SYNC, SAVE]
    state, file = room.client("edit", actions, "after-conflict")
    check(state["room"]["revision"] == 3, "Conflict advanced revision")
    if notes:
        check(state["activeSlide"] == 0 and state["noteBytes"] == len(NOTES.encode()),
              "The recipient did not see the first slide's notes")
        other, _ = room.client("owner", [dict(action="select_slide", index=1)], "other-page")
        check(other["activeSlide"] == 1 and other["noteBytes"] == 0, "Notes crossed slide boundaries")
        verify_notes(file)
        room.client("comment", [dict(action="set_notes", index=0, text="denied"), SAVE],
                    "comment-notes", reject="permission_denied")
        return
    with ZipFile(file) as package:
        sheet = ET.fromstring(package.read("xl/worksheets/sheet1.xml"))
        check(["".join(c.itertext()) for c in sheet.findall(".//{*}c") if c.get("r") == "A4"]
              == ["accepted"], "Stale A4 write overwrote the accepted value")


def verify_notes(file, expected=NOTES):
    # Follow the real relationships and inspect the slide back-reference.
    from posixpath import dirname, basename, join, normpath

    def related(archive, part, kind):
        rels = ET.fromstring(archive.read(join(dirname(part), "_rels", basename(part) + ".rels")))
        candidates = [r.get("Target") for r in rels if r.get("Type", "").endswith("/" + kind)]
        check(len(candidates) == 1, f"Missing or duplicate {kind} relationship")
        return normpath(join(dirname(part), candidates[0])).lstrip("/")

    with ZipFile(file) as archive:
        slide = "ppt/slides/slide1.xml"
        note = related(archive, slide, "notesSlide")
        root = ET.fromstring(archive.read(note))
        bodies = [shape for shape in root.findall(".//{*}sp")
                  if shape.find(".//{*}ph[@type='body']") is not None]
        check(len(bodies) == 1, "Missing speaker note body")
        lines = ["".join(n.text or "" for n in para.findall(".//{*}t"))
                 for para in bodies[0].findall("./{*}txBody/{*}p")]
        check("\n".join(lines) == expected, "Wrong persisted speaker notes")
        check(related(archive, note, "slide") == slide, "Wrong notes back-reference")
        master = related(archive, note, "notesMaster")
        check(master == related(archive, "ppt/presentation.xml", "notesMaster"), "Broken notes master")
        ET.fromstring(archive.read(master))
    check(workspace_state(file)["noteBytes"] == len(expected.encode()), "Offline notes reopen failed")


def reject_corrupt_restart(room):
    # Simulate an interrupted final append using a separate copy. The valid
    # room must remain restartable, and the damaged log must remain intact.
    path = room.work / "truncated.log"
    port = room.work / "unexpected-port"
    damaged = room.journal.read_bytes()[:-2]
    path.write_bytes(damaged)
    command = [GUI, "--open", room.seed, "--serve-room", path, "--members", room.members,
               "--port-file", port, "--room-port", "0"]
    proc = subprocess.run(command, cwd=ROOT, timeout=10, text=True, capture_output=True)
    check(proc.returncode == 1 and not port.exists() and path.read_bytes() == damaged,
          "Server started with or rewrote a truncated journal")


def verify_export(path, markers):
    """Check offline reopening and inspect the resulting bytes independently."""
    fmt = path.suffix[1:]
    state = workspace_state(path)
    if fmt == "md":
        counts = [path.read_text(encoding="utf-8").count(m) for m in markers]
    elif fmt == "pdf":
        data = path.read_bytes()
        counts = [data.count(b"<FEFF" + m.encode("utf-16-be").hex().upper().encode() + b">")
                  for m in markers]
        check(state["pdfAnnotations"] == 2, "PDF annotations not visible on reopen")
    else:
        with ZipFile(path) as archive:
            check(archive.testzip() is None, "Corrupt exported Office package")
            if fmt == "xlsx":
                sheet = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
                cells = {c.get("r"): "".join(c.itertext()) for c in sheet.findall(".//{*}c")}
                check([cells.get(k) for k in ("A3", "B3")] == markers, "Wrong shared cells")
                values = list(cells.values())
            else:
                parts = ["word/document.xml"] if fmt == "docx" else [
                    p for p in archive.namelist() if p.startswith("ppt/slides/slide") and p.endswith(".xml")]
                values = [t.text for name in parts for t in ET.fromstring(archive.read(name)).findall(".//{*}t")]
            counts = [values.count(m) for m in markers]
    check(counts == [1, 1], f"{path.name}: duplicate or lost contribution {counts}")
    return state


def verify_thread(path):
    with ZipFile(path) as archive:
        notes = ET.fromstring(archive.read("word/comments.xml"))
        ext = ET.fromstring(archive.read("word/commentsExtended.xml"))

        # ElementTree only expands wildcards for searches, not attribute lookups.
        def attr(node, name):
            return next((v for k, v in node.attrib.items() if k.endswith("}" + name)), None)

        authors = {"".join(node.itertext()): attr(node, "author") for node in notes}
        check(authors == {COMMENT: ACTORS["comment"], REPLY: ACTORS["edit"]},
              "Review user attribution or text lost")
        roots = [attr(node, "paraId") for node in ext if attr(node, "done") == "1"]
        check(len(roots) == 1 and any(attr(node, "paraIdParent") == roots[0] for node in ext),
              "Resolved thread and reply are disconnected")


def review(room, markers):
    # All denied requests run against the same known-good room and must leave
    # both the local file and the server journal untouched.
    edit = dict(action="type_text", text="权限检查")
    comment = dict(action="add_comment", paragraph=1, text=COMMENT, author=ACTORS["owner"])
    reset = dict(action="restore_version", version=0)
    rejected = [("invalid", SYNC, "access_denied"), ("view", edit, "permission_denied"),
                ("view", comment, "permission_denied"), ("comment", edit, "permission_denied"),
                ("edit", reset, "permission_denied"), ("owner", dict(reset, version=99), "invalid_document_operation")]
    for i, (role, action, reason) in enumerate(rejected):
        room.client(role, [action, SAVE], f"rejected-{i}", reject=reason)
    # A modified but still valid DOCX should only fail the identity check.
    alternate = room.work / "tampered.docx"
    with ZipFile(room.seed) as src, ZipFile(alternate, "w") as dest:
        for name in src.namelist():
            content = src.read(name)
            if name == "word/document.xml":
                content = content.replace(b"</w:t>", b" altered</w:t>", 1)
            dest.writestr(name, content)
    workspace_state(alternate)
    room.client("owner", [SYNC, SAVE], "wrong-seed", reject="document_mismatch", seed=alternate)
    state, _ = room.client("comment", [comment], "comment")
    check(state["room"]["revision"] == 3 and state["comments"] == 1, "Comment was not recorded")
    state, _ = room.client("edit", [dict(action="reply_comment", id=1, text=REPLY)], "reply")
    check(state["room"]["revision"] == 4 and state["replies"] == 1, "Missing comment reply")
    state, path = room.client("owner", [dict(action="resolve_comment", id=1, resolved=True), SAVE], "resolve")
    check(state["room"]["revision"] == 5 and state["resolvedComments"] == 1, "Missing resolution")
    verify_thread(path)
    reloaded = verify_export(path, markers)
    check([reloaded[k] for k in ("comments", "replies", "resolvedComments")] == [1, 1, 1],
          "Offline DOCX review state mismatch")
    state, original = room.client("owner", [reset, SAVE], "reset")
    check(state["room"]["revision"] == 6 and state["room"]["versions"][-1]["restoredFrom"] == 0
          and state["comments"] == 0 and sha256_file(original) == room.digest,
          "Version zero did not recover the original document")
    state, _ = room.client("owner", [dict(reset, version=5)], "restore")
    check(state["room"]["revision"] == 7 and state["room"]["versions"][-1]["restoredFrom"] == 5,
          "Could not recover a prior branch")
    return len(rejected) + 1


def exercise_word_replacement(work, source):
    """Check selection and cross-run replacement in an independent room."""
    work.mkdir()
    template = work.parent / "formatted.docx"
    # The first visible character consists of two code points. A second
    # occurrence of the search string spans separately formatted runs.
    lead = ("<w:p><w:r><w:t>e\u0301尾部</w:t></w:r></w:p>"
            "<w:p><w:r><w:rPr><w:b/></w:rPr><w:t>协作</w:t></w:r>"
            "<w:r><w:rPr><w:i/></w:rPr><w:t>前缀</w:t></w:r></w:p>")
    with ZipFile(source) as src, ZipFile(template, "w") as dest:
        for name in src.namelist():
            data = src.read(name)
            if name == "word/document.xml":
                data = data.replace(b"<w:body>", b"<w:body>" + lead.encode(), 1)
            dest.writestr(name, data)

    def paragraphs(file):
        with ZipFile(file) as archive:
            root = ET.fromstring(archive.read("word/document.xml"))
        parts = root.findall("./{*}body/{*}p")
        check(len(parts) >= 2 and parts[1].find("./{*}r/{*}rPr/{*}b") is not None
              and parts[1].find("./{*}r/{*}rPr/{*}i") is not None,
              "Styled runs were lost in collaborative replacement")
        return ["".join(t.text or "" for t in p.findall(".//{*}t")) for p in parts]

    original = paragraphs(template)
    check(original[:2] == ["e\u0301尾部", "协作前缀"], "Invalid split-run DOCX seed")
    cli_copy = work / "cli-replacement.docx"
    shutil.copyfile(template, cli_copy)
    cli_edit = subprocess.run([CLI, "set", cli_copy, "/body", "--find", "协作前缀",
                               "--replace", "保存 & 重开", "--json"], cwd=ROOT,
                              capture_output=True, text=True, encoding="utf-8", timeout=30)
    check(cli_edit.returncode == 0 and json.loads(cli_edit.stdout)["data"]["matches"] == 1
          and paragraphs(cli_copy) == [original[0], "保存 & 重开", *original[2:]],
          "The CLI did not replace split text and preserve its formatting")
    workspace_state(cli_copy)
    room = Room(work, template)
    select = dict(action="select_text", paragraph=1, start=0, end=1)
    insert = dict(action="type_text", text="协作前缀")
    replace = dict(action="replace_all", find="协作前缀", replace="共同编辑")
    with room.serving():
        state, local = room.client("owner", [select, insert, SAVE], "selected")
        check(state["room"]["revision"] == 1 and paragraphs(local) == ["协作前缀尾部", *original[1:]],
              "Selection did not replace exactly one grapheme")
        room.client("view", [select, insert, SAVE], "view-select", reject="permission_denied")
        room.client("view", [replace, SAVE], "view-replace", reject="permission_denied")
        state, local = room.client("edit", [SYNC, replace, SAVE], "replaced")
        versions = state["room"]["versions"]
        check(len(versions) > 1 and versions[-1]["actor"] == ACTORS["edit"],
              "Replacement did not record the second writer")
        expected = ["共同编辑尾部", "共同编辑", *original[2:]]
        check(paragraphs(local) == expected, "Cross-run replacement lost or changed unrelated text")
        workspace_state(local)
        versions = check_concurrent_paragraphs(room, paragraphs, expected)
    with room.serving():
        state, copy = room.client("owner", [SYNC, SAVE], "replayed")
        check(state["room"]["versions"] == versions and paragraphs(copy) == expected,
              "Restart did not reproduce formatted DOCX content")
    return dict(revisions=len(versions), selected_graphemes=1, cli_cross_run=True, replaced=2, denied=4, replay=True,
                disjoint_merged=True, stale_paragraph_rejected=True, stale_branch_rejected=True)


def reject_duplicate_host(room):
    unexpected = room.work / "second-port"
    command = [GUI, "--open", room.seed, "--serve-room", room.journal,
               "--members", room.members, "--room-port", "0", "--port-file", unexpected]
    proc = subprocess.run(command, cwd=ROOT, timeout=10, text=True, capture_output=True)
    check(proc.returncode == 1 and "journal_busy" in proc.stderr and not unexpected.exists(),
          "A second host took ownership of the same journal")


def protect_seed(room):
    script = room.work / "protect.json"
    script.write_text(json.dumps([SAVE]), encoding="utf-8")
    env = {**os.environ, "KOFFICE_ROOM_TOKEN": room.tokens["view"]}
    before = sha256_file(room.journal)
    proc = subprocess.run([GUI, "--open", room.seed, "--room-port", str(room.port), "--script", script],
                          cwd=ROOT, capture_output=True, text=True, env=env, timeout=30)
    check(proc.returncode == 1 and "protected_room_source" in proc.stderr,
          f"Shared source overwrite was not rejected: {proc.stderr[-200:]}")
    check(sha256_file(room.seed) == room.digest and sha256_file(room.journal) == before,
          "Saving over the shared source changed the seed or journal")


def exercise(fmt, items, work):
    work.mkdir()
    valid = [ROOT / item["path"] for item in items if item["valid"]]
    room = Room(work, valid[0])
    changes = [submission(fmt, i) for i in range(2)]
    markers = [op["text"] for op in changes]
    denied = 1
    with room.serving():
        barrier = threading.Barrier(2)
        with ThreadPoolExecutor(max_workers=2) as threads:
            pending = [threads.submit(room.client, role, [changes[i]], f"submit-{i}", barrier=barrier)
                       for i, role in enumerate(("owner", "edit"))]
            states = [future.result()[0] for future in pending]
        check(sorted(state["room"]["revision"] for state in states) == [1, 2], "Unexpected writer revisions")
        state, _ = room.client("owner", [changes[0], SYNC], "retry")
        versions = state["room"]["versions"]
        check(len(versions) == 2 and {v["actor"] for v in versions} == {ACTORS["owner"], ACTORS["edit"]},
              "Retry duplicated a revision or lost an author")
        room.client("owner", [dict(changes[0], text="different payload")],
                    "conflicting-operation", reject="operation_id_conflict")
        for role in ("owner", "edit"):
            state, path = room.client(role, [SYNC, SAVE], f"{role}-export")
            check(state["room"]["versions"] == versions, "Clients have different version histories")
            verify_export(path, markers)
        reject_duplicate_host(room)
        protect_seed(room)
        denied += 1
        if fmt == "docx":
            denied += review(room, markers)
        if fmt == "xlsx":
            stale_edit(room)
            denied += 1
        if fmt == "pptx":
            stale_edit(room, notes=True)
            denied += 2
        before, _ = room.client("view", [SYNC], "before-restart")
        journal_digest = sha256_file(room.journal)
    reject_corrupt_restart(room)
    with room.serving():
        state, path = room.client("owner", [changes[0], SYNC, SAVE], "after-restart")
        check(state["room"]["versions"] == before["room"]["versions"]
              and sha256_file(room.journal) == journal_digest, "Restart replay or durable retry failed")
        verify_export(path, markers)
        if fmt == "docx":
            verify_thread(path)
        if fmt == "pptx":
            verify_notes(path)
    # A room may move from a local-only service to TLS without a conversion.
    # Check the entire binary seed and then export the joined revision with
    # a separate member. The transport switch must not rewrite the journal.
    identity = work / "identity"
    ca = provision_room_identity(identity, "127.0.0.1")
    with room.serving(tls=identity):
        reader, copy = room.client("view", [SYNC], "tls-seed", ca=ca, fetch=True)
        editor, export = room.client("owner", [changes[0], SAVE], "tls-export", ca=ca, fetch=True)
        check(sha256_file(copy) == room.digest and sha256_file(room.journal) == journal_digest,
              f"{fmt} TLS seed or journal changed")
        check(reader["room"]["versions"] == editor["room"]["versions"] == state["room"]["versions"],
              f"{fmt} TLS join did not converge with the original room")
        verify_export(export, markers)
        if fmt == "docx":
            verify_thread(export)
        if fmt == "pptx":
            verify_notes(export)
    return dict(format=fmt, revisions=state["room"]["revision"], writers=2, denied=denied,
                tls_seed_and_replay=True, replay=True, idempotent=True, rejected_truncation=True, protected_seed=True, single_host=True,
                stale_cell_rejected=True if fmt == "xlsx" else None,
                stale_notes_rejected=True if fmt == "pptx" else None, offline_exports=5 if fmt in ("docx", "pptx") else 4,
                journal_sha256=journal_digest)


def exercise_lost_reply(work, seed):
    """Drop a successful response after the real server has committed."""
    work.mkdir()
    room = Room(work, seed)
    marker = "确认响应丢失时只写入一次"
    with room.serving(), socket.socket(socket.AF_INET, socket.SOCK_STREAM) as relay:
        relay.bind(("127.0.0.1", 0))
        relay.listen(3)
        relay.settimeout(10)
        port = room.port

        def frame(sock):
            with sock.makefile("rb") as stream:
                header = stream.readline(12)
                n = int(header)
                check(0 < n <= 4194304 + 8192, "Unexpected frame length")
                body = stream.read(n)
                check(len(body) == n, "Truncated frame")
                return header + body

        def relay_three():
            # One join, one submitted edit and one retry. No caller-supplied
            # operation ID. The production app must reuse its generated ID.
            original = None
            for i in range(3):
                client, _ = relay.accept()
                with client, socket.create_connection(("127.0.0.1", port), timeout=5) as upstream:
                    client.settimeout(5)
                    request = frame(client)
                    if i == 1:
                        original = request
                    if i == 2:
                        check(request == original, "Transport retry changed the operation or ID")
                    upstream.sendall(request)
                    response = frame(upstream)
                    if i == 1:
                        check(marker.encode() in room.journal.read_bytes(),
                              "Journal was missing the acknowledged edit")
                    else:
                        client.sendall(response)

        with ThreadPoolExecutor(max_workers=1) as pool:
            future = pool.submit(relay_three)
            state, export = room.client("edit", [dict(action="type_text", text=marker), SAVE],
                                        "lost-reply", endpoint=relay.getsockname()[1])
            future.result(timeout=15)
        check(state["room"]["revision"] == 1 and export.read_text("utf-8").count(marker) == 1,
              "Retry caused a lost or duplicate write")
        remote, other = room.client("view", [SYNC, SAVE], "observer")
        check(remote["room"]["revision"] == 1 and export.read_bytes() == other.read_bytes(),
              "Observer diverged after the lost reply")
    return {"retry_same_request": True, "revisions": 1, "converged": True}


def provision_room_identity(path, host):
    command = [GUI, "--init-room-tls", path, "--room-host", host]
    result = subprocess.run(command, cwd=ROOT, timeout=30, capture_output=True)
    check(result.returncode == 0 and json.loads(result.stdout)["ok"], "TLS provisioning failed")
    check({p.name for p in path.iterdir()} == {"ca.der", "server.der", "server.key"},
          "Unexpected room identity files")
    key = path / "server.key"
    if os.name == "posix":
        check(path.stat().st_mode & 0o777 == 0o700 and key.stat().st_mode & 0o777 == 0o600,
              "Room private key or directory is accessible to other users")
    before = {p.name: sha256_file(p) for p in path.iterdir()}
    repeated = subprocess.run(command, cwd=ROOT, timeout=30, capture_output=True)
    check(repeated.returncode == 1 and before == {p.name: sha256_file(p) for p in path.iterdir()},
          "Reprovisioning replaced a room identity")
    check(key.read_bytes() not in result.stdout + result.stderr + repeated.stdout + repeated.stderr,
          "TLS provisioning printed private key material")
    return path / "ca.der"


def reject_exposed_identity(room, identity):
    """Relax one mode at a time inside the private temporary directory."""
    if os.name != "posix":
        return None
    env = os.environ.copy()
    env.pop("KOFFICE_ROOM_TOKEN", None)
    key = identity / "server.key"
    original = {p: sha256_file(p) for p in (*identity.iterdir(), room.journal, room.members, room.seed)}
    for node, mode, label in ((identity, 0o750, "directory"), (key, 0o640, "private-key")):
        port = room.work / f"unsafe-{label}.port"
        command = [GUI, "--open", room.seed, "--serve-room", room.journal,
                   "--members", room.members, "--port-file", port, "--room-port", "0",
                   "--room-bind", "127.0.0.1", "--room-tls", identity]
        safe_mode = node.stat().st_mode & 0o777
        try:
            node.chmod(mode)
            check(node.stat().st_mode & 0o777 == mode, f"Failed to set unsafe {label} mode")
            proc = subprocess.run(command, cwd=ROOT, env=env, timeout=10, capture_output=True)
        finally:
            node.chmod(safe_mode)
        check(proc.returncode == 1 and b"failed to host room" in proc.stderr and not port.exists(),
              f"Server accepted an unsafe TLS {label} mode")
        check(all(sha256_file(path) == digest for path, digest in original.items()),
              f"Rejected TLS {label} changed room data")
        output = proc.stdout + proc.stderr
        check(key.read_bytes() not in output and all(token.encode() not in output for token in room.issued_tokens),
              f"Rejected TLS {label} disclosed secrets")
    return True


def reject_plaintext_download(room):
    # An explicit bind without TLS must be rejected at argument validation.
    # Use a nonexistent member file as a backstop so even a regression cannot
    # expose a wildcard listener. A runtime failure (exit 1) fails this test.
    port = room.work / "forbidden-port"
    command = [GUI, "--open", room.seed, "--serve-room", room.journal,
               "--members", room.work / "absent.json", "--port-file", port,
               "--room-port", "0", "--room-bind", "0.0.0.0"]
    proc = subprocess.run(command, cwd=ROOT, timeout=10, capture_output=True)
    check(proc.returncode == 2 and not port.exists() and not room.journal.exists(),
          "Plaintext wildcard bind accepted")
    with room.serving():
        before = room.journal.read_bytes()
        payload = (room.tokens["owner"] + "\nFETCH").encode()
        with socket.create_connection(("127.0.0.1", room.port), timeout=5) as conn:
            conn.sendall(str(len(payload)).encode() + b"\n" + payload)
            with conn.makefile("rb") as stream:
                size = int(stream.readline(12))
                check(0 < size < 128, "Plaintext FETCH returned a document")
                reply = stream.read(size)
                check(len(reply) == size and reply.startswith(b"ERR "), "Plaintext FETCH accepted")
        check(before == room.journal.read_bytes(), "Rejected FETCH changed the journal")


def change_members_during_session(room, ca, members, action, tag, reason):
    """Install an ACL after TLS join but before the same client sends its second request."""
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as relay:
        relay.bind(("127.0.0.1", 0))
        relay.listen(2)
        relay.settimeout(15)

        def forward():
            # Each exchange opens a new connection. Forward opaque TLS records
            # in both directions, without terminating the client's TLS session.
            for attempt in range(2):
                client, _ = relay.accept()
                with client, socket.create_connection(("127.0.0.1", room.port), timeout=10) as upstream:
                    if attempt == 1:
                        pending = room.members.with_suffix(".new")
                        pending.touch(mode=0o600, exist_ok=False)
                        pending.write_bytes(members)
                        pending.replace(room.members)
                    client.settimeout(10)
                    while True:
                        ready, _, _ = select.select([client, upstream], [], [], 10)
                        check(ready, "Timed out forwarding local TLS data")
                        source = ready[0]
                        chunk = source.recv(65536)
                        if not chunk:
                            break
                        (upstream if source is client else client).sendall(chunk)

        with ThreadPoolExecutor(max_workers=1) as pool:
            future = pool.submit(forward)
            room.client("edit", [action], tag, ca=ca, endpoint=relay.getsockname()[1], reject=reason)
            future.result(timeout=15)
    check(room.members.read_bytes() == members, "Client did not reach the live ACL update")


def exercise_room_tls(work):
    """Use disposable room identities and loopback-only desktop processes."""
    work.mkdir()
    seed = work / "source.md"
    # Force a multi-record transfer and check the entire file, including its tail.
    seed.write_bytes(("# 协作测试\n" + "一段正文 <&> 中文\n" * 1800 + "尾页\n").encode())
    check(seed.stat().st_size > 16384, "TLS seed must span multiple records")
    files = work / "session"
    files.mkdir()
    room = Room(files, seed)
    identity = work / "identity"
    other = work / "other-identity"
    ca = provision_room_identity(identity, "127.0.0.1")
    other_ca = provision_room_identity(other, "127.0.0.2")
    check(ca.read_bytes() != other_ca.read_bytes(), "Independent room authorities are identical")
    reject_plaintext_download(room)
    checked_modes = reject_exposed_identity(room, identity)
    with room.serving(tls=other):
        # The issuing CA is correct, but this server certificate is for a
        # different loopback address. The client always dials 127.0.0.1.
        room.client("owner", [SYNC], "wrong-host", ca=other_ca, reject="room_unavailable")
    with room.serving(tls=identity):
        room.client("owner", [SYNC], "wrong-ca", ca=other_ca, reject="room_unavailable")
        room.client("invalid", [SYNC], "bad-member", ca=ca, reject="access_denied")
        fetch_error = "failed to fetch room source"
        room.client("invalid", [SYNC], "bad-fetch", ca=ca, fetch=True, reject=fetch_error)
        sentinel = work / "existing.md"
        sentinel.write_text("keep local bytes", encoding="utf-8")
        room.client("owner", [SYNC], "existing", ca=ca, fetch=True, seed=sentinel, reject=fetch_error)
        marker = "通过 TLS 同步"
        write = dict(action="type_text", text=marker, operationId="tls-append")
        state, local = room.client("edit", [write, SYNC], "writer", ca=ca, fetch=True)
        check(state["room"]["revision"] == 1 and local.read_bytes() == seed.read_bytes(),
              "TLS fetch or writer revision mismatch")
        observer, export = room.client("view", [SYNC, SAVE], "reader", ca=ca, fetch=True)
        check(observer["room"]["versions"] == state["room"]["versions"]
              and export.read_bytes() == seed.read_bytes() + (marker + "\n").encode(),
              "TLS reader lost source bytes or an edit")
        workspace_state(export)
        stable = room.journal.read_bytes()
        original = room.members.read_bytes()
        acl = json.loads(original)
        editor = next(m for m in acl if m["role"] == "edit")
        editor["role"] = "view"
        change_members_during_session(room, ca, json.dumps(acl).encode(),
                                      dict(action="type_text", text="denied"), "downgrade", "permission_denied")
        room.client("edit", [SYNC], "downgraded", ca=ca, expected_role="view")
        acl.remove(editor)
        change_members_during_session(room, ca, json.dumps(acl).encode(), SYNC, "revoked", "access_denied")
        room.client("edit", [SYNC], "revoked-fetch", ca=ca, fetch=True, reject=fetch_error)
        room.members.write_bytes(b'[{"role":')
        room.client("owner", [SYNC], "invalid-acl", ca=ca, reject="access_denied")
        room.members.write_bytes(original)
        restored, _ = room.client("edit", [SYNC], "restored", ca=ca)
        check(restored["room"]["versions"] == state["room"]["versions"]
              and room.journal.read_bytes() == stable, "Membership changes modified room history")
        check((identity / "server.key").read_bytes() not in stable and "一段正文".encode() not in stable,
              "Room journal leaked key or seed data")
    return dict(seed_bytes=seed.stat().st_size, seed_sha256=room.digest, revisions=1,
                private_key_mode="0600" if os.name == "posix" else None,
                unsafe_directory_rejected=checked_modes, unsafe_private_key_rejected=checked_modes,
                identity_replacement_rejected=True, wrong_ca_rejected=True, wrong_host_rejected=True,
                plaintext_bind_rejected=True, plaintext_fetch_rejected=True, download_new_path_only=True,
                invalid_token_rejected=True, live_downgrade=True, live_revocation=True,
                invalid_acl_rejected=True, acl_restored=True, journal_sha256=sha256_file(room.journal))


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    report = {"gate": "collaboration", "ok": False, "formats": []}
    try:
        require_current_build()
        report["binary_sha256"] = sha256_file(GUI)
        report["cli_sha256"] = sha256_file(CLI)
        manifest = json.loads((ROOT / "verification/fixtures/manifest.json").read_text(encoding="utf-8"))
        with tempfile.TemporaryDirectory(dir=OUT) as tmp:
            for fmt in ("docx", "xlsx", "pptx", "md", "pdf"):
                result = exercise(fmt, manifest[fmt], Path(tmp) / fmt)
                report["formats"].append(result)
            note = next(ROOT / item["path"] for item in manifest["md"] if item["valid"])
            report["lost_reply"] = exercise_lost_reply(Path(tmp) / "retry", note)
            report["tls"] = exercise_room_tls(Path(tmp) / "tls")
            source = next(ROOT / item["path"] for item in manifest["docx"] if item["valid"])
            report["word_replacement"] = exercise_word_replacement(Path(tmp) / "word-replace", source)
            report["format_ranges"] = exercise_edits(Path(tmp), manifest, Room)
        require_current_build()
        check(report["binary_sha256"] == sha256_file(GUI), "Desktop binary changed during test")
        report["ok"] = True
    except (Exception, SystemExit) as exc:
        report["error"] = str(exc)
        raise SystemExit(f"Desktop collaboration failed: {exc}") from exc
    finally:
        dump_json(OUT / "report.json", report)
    print("Desktop collaboration passed for five formats, including TLS, live permissions, persisted "
          "versions, DOCX review and formatting, XLSX ranges and conflicts, and PPTX notes")


if __name__ == "__main__":
    main()
