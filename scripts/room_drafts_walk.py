"""Bombadil RPC adapter for independently checked human edits across TLS restarts."""
import hashlib
from io import BytesIO
import json
from pathlib import Path
import sys
import tempfile
from zipfile import ZipFile

from gate_collaboration import ACTORS, Room
from sdk_build import SDK, SERVER, check
from sdk_walk import Library, send
from test_room_drafts import persist, verify_package
from test_sdk_review import READ_ONLY, REJECTED, STALE, connection, encoded, fixture
from test_sdk_server import invoke, serve

KINDS = ("docx", "xlsx")
OPS = ("prepare", "peer", "merge", "conflict", "tamper", "revoke", "later", "retry")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def stable_package(data):
    # ZIP entry modification times differ on replay. All part names and
    # decompressed bytes remain significant, including unedited relationships.
    with ZipFile(BytesIO(data)) as z:
        return digest(encoded([(name, digest(z.read(name))) for name in sorted(z.namelist())]))


class Session:
    def __init__(self, root, lib):
        self.lib, self.root = lib, root
        self.server = SDK / SERVER
        self.ca = root / "identity/ca.der"
        invoke([self.server, "--init-room-tls", self.ca.parent, "--room-host", "127.0.0.1"])
        self.rounds = {kind: 0 for kind in KINDS}
        self.pending = []
        self.live = None

    def stop(self):
        if self.live:
            self.live.__exit__(None, None, None)
            self.live = None

    def start(self):
        self.stop()
        self.live = serve(self.args, self.room)
        self.live.__enter__()

    def choices(self):
        if not self.pending:
            return [[k, "prepare"] for k in KINDS if self.rounds[k] == min(self.rounds.values())]
        if "peer" in self.pending:
            return [[self.kind, "peer"]]
        return [[self.kind, op] for op in self.pending if
                (op != "later" or "merge" not in self.pending) and
                (op != "retry" or "later" not in self.pending)]

    def command(self, left, value):
        if self.word:
            return dict(action="replace_text", find=self.first if left else self.second, text=value)
        return dict(action="set_number", sheet=0, row=1, col=1 if left else 2, number=value)

    def observe(self, data, first, second):
        verify_package(self.room.seed, data, first, second)
        return stable_package(data)

    def prepare(self, kind, value):
        self.stop()
        self.pending = list(OPS[1:])
        self.kind, self.word = kind, kind == "docx"
        self.rounds[kind] += 1
        folder = self.root / f"{kind}-{self.rounds[kind]}"
        folder.mkdir(mode=0o700)
        seed = self.root / (kind + "." + kind)
        fixture(seed)
        self.room = Room(folder, seed)
        self.first, self.second = ("甲方", "合同") if self.word else ("100", "0")
        self.accept = f"协议{value}" if self.word else str(2000 + value)
        self.reject = f"客户{value}" if self.word else str(3000 + value)
        self.id = f"local-{value}"
        self.local = folder / "merge"
        self.overlap = folder / "overlap"
        self.args = [self.server, "--open", self.room.seed, "--serve-room", self.room.journal,
                     "--members", self.room.members, "--room-port", "0", "--room-bind",
                     "127.0.0.1", "--room-tls", self.ca.parent]
        self.start()
        with connection(self.lib, self.room, self.ca, "owner") as h:
            base = self.lib.read("room_export", h, 0)
            self.remote = self.observe(base, self.first, self.second)
            self.journal = self.room.journal.read_bytes()
            self.stop()
            self.saved = []
            for name, op, left, text in ((self.local, self.id, False, self.accept),
                                         (self.overlap, "conflict", True, self.reject)):
                cmd = self.command(left, text)
                record = self.lib.read("room_prepare", h, 0, op.encode(), encoded(cmd))
                persist(name, self.room, base, op.encode(), cmd, record)
                self.saved.append(record)
        self.events = []
        self.start()

    def act(self, a):
        op, kind, value = a["op"], a["kind"], a["value"]
        check([kind, op] in self.choices(), "Illegal draft transition")
        local, rc, write = None, 0, None
        if op == "prepare":
            self.prepare(kind, value)
        else:
            self.pending.remove(op)
            peer = op in ("peer", "later")
            role = "edit" if peer else "owner"
            if op == "retry":
                self.start()
            n = len(self.events)
            record = self.local.read_bytes()
            with connection(self.lib, self.room, self.ca, role) as h:
                if peer:
                    left = op == "peer"
                    value = (("委托方" if left else "新约") + str(value) if self.word
                             else str((4000 if left else 5000) + value))
                    cmd = self.command(left, value)
                    key = op + "-" + str(a["value"])
                    rc = self.lib.call("room_submit", h, n, key.encode(), encoded(cmd))
                    write = (key, value, left)
                elif op == "merge":
                    local = self.observe(self.lib.read("room_draft_copy", h, record),
                                         "甲方" if self.word else "100", self.accept)
                    rc = self.lib.call("room_resume", h, record)
                    write = (self.id, self.accept, False)
                elif op == "conflict":
                    overlap = self.overlap.read_bytes()
                    rc = self.lib.call("room_resume", h, overlap)
                    check(rc == STALE, "Overlapping edit accepted")
                    local = self.observe(self.lib.read("room_draft_copy", h, overlap), self.reject,
                                         "合同" if self.word else "0")
                elif op == "tamper":
                    changed = record.replace(self.id.encode(), f"forged-{value}".encode())
                    rc = self.lib.call("room_resume", h, changed)
                    check(rc == REJECTED, "Corrupted draft accepted")
                elif op == "revoke":
                    old = self.room.members.read_bytes()
                    members = json.loads(old)
                    successor = ("edit", "view", "comment")[value % 3]
                    for member in members:
                        if member["role"] == "owner":
                            member["role"] = "view" if value % 2 else "comment"
                        elif member["role"] == successor:
                            member["role"] = "owner"
                    try:
                        self.room.members.write_bytes(encoded(members))
                        rc = self.lib.call("room_resume", h, record)
                        check(rc == READ_ONLY, "Revoked actor submitted a draft or read a receipt")
                    finally:
                        self.room.members.write_bytes(old)
                else:
                    rc = self.lib.call("room_resume", h, record)
                    check(rc == n, "Replayed ID lost its receipt")
                if write:
                    check(rc == n + 1, "Unexpected write revision")
                    key, text, left = write
                    if left:
                        self.first = text
                    else:
                        self.second = text
                    self.events.append((ACTORS[role], key, text))
                data = self.lib.read("room_export", h, len(self.events))
                self.remote = self.observe(data, self.first, self.second)
        journal = self.room.journal.read_bytes()
        check(journal.startswith(self.journal) and (bool(write) or journal == self.journal),
              "History replaced or unexpected write")
        self.journal = journal
        rows = [json.loads(line) for line in journal.splitlines()[1:]]
        check(len(rows) == len(self.events) and digest(self.room.seed.read_bytes()) == self.room.digest and
              [self.local.read_bytes(), self.overlap.read_bytes()] == self.saved, "Source or queue changed")
        for i, (row, event) in enumerate(zip(rows, self.events)):
            check(row["rev"] == i + 1 and (row["actor"], row["id"], row["text"]) == event,
                  "Journal differs from independent event sequence")
            del row["time"]
        return dict(rc=rc, revision=len(self.events), entries=len(rows), journal=digest(encoded(rows)),
                    remote=self.remote, local=local, options=self.choices())


def run(steps, negative):
    send("initialized", name="room-drafts", protocol=0, stall_timeout_ms=60000)
    with tempfile.TemporaryDirectory() as tmp:
        lib = Library()
        session = Session(Path(tmp), lib)
        try:
            state = dict(step=0, limit=steps, last=None, failure=None, options=session.choices(),
                         revision=0, entries=0, rc=0, remote=None, journal=None, local=None)
            send("state", state=state)
            for line in sys.stdin:
                msg = json.loads(line)
                if msg["type"] == "terminate":
                    return
                a = msg["action"]["Draft"]
                state.update(step=state["step"] + 1, last=a)
                try:
                    state.update(session.act(a))
                    if negative:
                        state["entries"] += 1
                except Exception as exc:
                    state["failure"] = str(exc)[:250]
                send("state", state=state)
        finally:
            session.stop()
            check(lib.call("runtime_destroy", lib.runtime) == 0, "Leaked draft handle")
            lib.lib.k_exit()


if __name__ == "__main__":
    run(int(sys.argv[1]), "--negative" in sys.argv)
