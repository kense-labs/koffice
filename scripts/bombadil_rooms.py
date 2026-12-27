"""Bombadil actions for a real TLS room, with an independent DOCX oracle."""
from contextlib import ExitStack
from dataclasses import dataclass, replace
import json
from pathlib import Path
import shutil
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from gate_collaboration import (
    ACTORS, SAVE, SYNC, Room, change_members_during_session, check,
    provision_room_identity, workspace_state,
)
from toolchain import ROOT, sha256_file


@dataclass(frozen=True)
class Thread:
    paragraph: int
    text: str
    replies: tuple = ()
    resolved: bool = False


@dataclass(frozen=True)
class Document:
    paragraphs: tuple
    threads: tuple = ()

    def counts(self):
        return dict(docBlocks=len(self.paragraphs), comments=len(self.threads),
                    replies=sum(len(t.replies) for t in self.threads),
                    resolvedComments=sum(t.resolved for t in self.threads))


def paragraphs(archive):
    body = ET.fromstring(archive.read("word/document.xml"))
    nodes = body.findall("./{*}body/{*}p")
    return nodes, tuple("".join(t.text or "" for t in p.findall(".//{*}t")) for p in nodes)


def verify_docx(path, expected):
    """Read the actual package without relying on desktop rendering or state."""
    w = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
    w14 = "{http://schemas.microsoft.com/office/word/2010/wordml}"
    w15 = "{http://schemas.microsoft.com/office/word/2012/wordml}"
    with ZipFile(path) as archive:
        check(archive.testzip() is None and len(set(archive.namelist())) == len(archive.namelist()),
              "Corrupt or duplicate DOCX parts")
        nodes, texts = paragraphs(archive)
        check(texts == expected.paragraphs, "Export changed or lost paragraph text")
        anchors = [(i, t.paragraph) for i, t in enumerate(expected.threads, 1)]
        for tag in ("commentRangeStart", "commentRangeEnd", "commentReference"):
            actual = [(int(n.attrib[w + "id"]), i) for i, p in enumerate(nodes, 1)
                      for n in p.iter(w + tag)]
            check(sorted(actual) == anchors, f"Wrong {tag} position")
        if not anchors:
            check({"word/comments.xml", "word/commentsExtended.xml"}.isdisjoint(archive.namelist()),
                  "Unanchored comments survived a restore")
            return
        comments = ET.fromstring(archive.read("word/comments.xml"))
        ext = ET.fromstring(archive.read("word/commentsExtended.xml"))
        by_id = {int(n.attrib[w + "id"]): n for n in comments}
        ids = {key: n.find(w + "p").attrib[w14 + "paraId"] for key, n in by_id.items()}
        meta = {n.attrib[w15 + "paraId"]: n for n in ext}
        check(len(comments) == len(by_id) == len(ext) == len(meta) and set(ids.values()) == set(meta),
              "Broken or duplicate review IDs")
        records = []
        for key, n in by_id.items():
            info = meta[ids[key]]
            records.append((key, info.get(w15 + "paraIdParent"), info.get(w15 + "done"),
                            n.attrib[w + "author"], "".join(n.itertext())))
        for key, thread in enumerate(expected.threads, 1):
            check((key, None, str(int(thread.resolved)), ACTORS["comment"], thread.text) in records,
                  "Comment body, author or resolution changed")
            replies = [(author, text) for _, parent, _, author, text in records if parent == ids[key]]
            check(replies == [(ACTORS["edit"], r) for r in thread.replies], "Wrong reply thread or author")
        check(len(records) == sum(1 + len(t.replies) for t in expected.threads), "Unexpected comments")


class Rooms:
    def __init__(self, work: Path):
        folder = work.resolve() / "tls-room"
        folder.mkdir(mode=0o700, parents=True)
        self.resources = ExitStack()
        self.resources.callback(shutil.rmtree, folder)
        self.server = ExitStack()
        self.resources.callback(self.server.close)
        try:
            fixture = ROOT / "verification/fixtures/docx/doc_01.docx"
            self.room = Room(folder, fixture)
            self.ca = provision_room_identity(folder / "identity", "127.0.0.1")
            self.serial = 0
            self.versions = []
            with ZipFile(fixture) as archive:
                self.history = [Document(paragraphs(archive)[1])]
            self.server.enter_context(self.room.serving(tls=self.ca.parent))
            self.journal = self.room.journal.read_bytes()
            state, _ = self._client("view", [SYNC], fetch=True)
            self._verify(state)
            self.acknowledged = state["room"]["revision"]
        except BaseException:
            self.close()
            raise

    def actions(self) -> list[str]:
        return ["room.write", "room.comment", "room.reply", "room.resolve", "room.restore",
                "room.retry", "room.revoke", "room.deny", "room.restart"]

    def close(self):
        self.resources.close()

    def _tag(self):
        self.serial += 1
        return f"peer-{self.serial}"

    def _client(self, role, actions, **options):
        return self.room.client(role, actions, self._tag(), ca=self.ca, **options)

    def _verify(self, state):
        session = state["room"]
        check(session["revision"] == len(self.history) - 1 and session["versions"] == self.versions,
              "Client history differs from acknowledged operations")
        check(self.room.journal.read_bytes() == self.journal and sha256_file(self.room.seed) == self.room.digest,
              "Unexpected change to room history or source file")
        check(all(state[k] == v for k, v in self.history[-1].counts().items()), "Client document diverged")

    def _commit(self, role, kind, document, **operation):
        rev = len(self.history)
        operation["operationId"] = f"bombadil-{rev}"
        state, _ = self._client(role, [operation])
        journal = self.room.journal.read_bytes()
        check(journal.startswith(self.journal) and journal[len(self.journal):].count(b"\n") == 1,
              "Expected one durable journal append")
        event = json.loads(journal[len(self.journal):])
        check(event["id"] == operation["operationId"] and event["kind"] == kind and event["rev"] == rev
              and event["actor"] == ACTORS[role] and event["text"] == operation.get("text", ""),
              "Wrong persisted operation")
        version = dict(version=rev, time=event["time"], kind=kind, actor=ACTORS[role])
        if kind == 9:
            check(event["row"] == operation["version"], "Restore selected the wrong revision")
            version["restoredFrom"] = operation["version"]
        self.history.append(document)
        self.versions.append(version)
        self.journal = journal
        self._verify(state)
        self.acknowledged = state["room"]["revision"]
        return operation

    def _write(self, value):
        doc = self.history[-1]
        text = f"协作段落 <{value} & {len(self.history)}>"
        return self._commit("edit", 1, replace(doc, paragraphs=doc.paragraphs + (text,)),
                            action="type_text", text=text)

    def _comment(self, value):
        doc = self.history[-1]
        thread = Thread(value % len(doc.paragraphs) + 1, f"批注 <{value} & {len(self.history)}>")
        self._commit("comment", 6, replace(doc, threads=doc.threads + (thread,)),
                     action="add_comment", paragraph=thread.paragraph, text=thread.text,
                     author=ACTORS["owner"])

    def _review(self, value, reply):
        if not self.history[-1].threads:
            self._comment(value)
        doc = self.history[-1]
        index = value % len(doc.threads)
        thread = doc.threads[index]
        if reply:
            text = f"回复 <{value} & {len(self.history)}>"
            changed = replace(thread, replies=thread.replies + (text,))
        else:
            changed = replace(thread, resolved=not thread.resolved)
        updated = replace(doc, threads=doc.threads[:index] + (changed,) + doc.threads[index + 1:])
        if reply:
            self._commit("edit", 7, updated, action="reply_comment", id=index + 1, text=text)
        else:
            self._commit("owner", 8, updated, action="resolve_comment", id=index + 1, resolved=changed.resolved)

    def _revoke(self, value):
        original = self.room.members.read_bytes()
        revoked = [m for m in json.loads(original) if m["role"] != "edit"]
        try:
            # Remove the editor after its first TLS exchange, before submission.
            change_members_during_session(self.room, self.ca, json.dumps(revoked).encode(),
                                          dict(action="type_text", text=f"拒绝-{value}"),
                                          self._tag(), "access_denied")
            self._client("edit", [SYNC], fetch=True, reject="failed to fetch room source")
        finally:
            self.room.members.write_bytes(original)
        state, _ = self._client("edit", [SYNC], fetch=True)
        self._verify(state)

    def step(self, name: str, value: int) -> dict:
        check(name in self.actions() and 0 <= value <= 9, "Invalid Bombadil room action")
        before = self.acknowledged
        detail = {}
        if name == "room.write":
            self._write(value)
        elif name == "room.comment":
            self._comment(value)
        elif name in ("room.reply", "room.resolve"):
            self._review(value, name == "room.reply")
        elif name == "room.restore":
            if not self.versions:
                self._write(value)
            target = value % len(self.versions)
            self._commit("owner", 9, self.history[target], action="restore_version", version=target)
            detail["restoredFrom"] = target
        elif name == "room.retry":
            operation = self._write(value)
            retried, _ = self._client("edit", [operation, SYNC])
            self._verify(retried)
            self._client("edit", [dict(operation, text="冲突")], reject="operation_id_conflict")
            detail["conflictRejected"] = True
        elif name == "room.revoke":
            self._revoke(value)
            detail["accessRestored"] = True
        elif name == "room.deny":
            role = ("view", "comment", "edit")[value % 3]
            edit = (dict(action="restore_version", version=value % len(self.history)) if role == "edit"
                    else dict(action="type_text", text=f"越权-{value}"))
            self._client(role, [edit, SAVE], reject="permission_denied")
            detail["denied"] = role
        elif name == "room.restart":
            port = self.room.port
            self.server.close()
            self._client("edit", [dict(action="type_text", text=f"离线-{value}")],
                         endpoint=port, reject="room_unavailable")
            self.server.enter_context(self.room.serving(tls=self.ca.parent))
            detail["reconnected"] = True
        # Always export from an independent observer, including after rejection.
        reader, path = self._client("view", [SYNC, SAVE], fetch=True)
        self._verify(reader)
        verify_docx(path, self.history[-1])
        reopened = workspace_state(path)
        check(all(reopened[k] == v for k, v in self.history[-1].counts().items()), "Offline reopen diverged")
        # Preserve independent observations for the Bombadil properties. The
        # header is followed by one JSON record per persisted operation.
        events = self.room.journal.read_bytes().splitlines()[1:]
        return dict(revision=self.acknowledged, previous=before,
                    journal_revision=json.loads(events[-1])["rev"] if events else 0,
                    reader_revision=reader["room"]["revision"], reader_role=reader["room"]["role"],
                    online=reader["room"]["online"], saved=reader["saveCount"] == 1 and not reader["dirty"],
                    reader_comments=reader["comments"], reader_replies=reader["replies"],
                    reader_resolved=reader["resolvedComments"], reader_blocks=reader["docBlocks"], **detail,
                    **{k: reopened[k] for k in self.history[-1].counts()})
