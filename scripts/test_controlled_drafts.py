"""Exercise controlled DOCX/XLSX rooms with real TLS, policy reload and clock expiry."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import tempfile
import time

from gate_collaboration import ACTORS, Room
from sdk_build import SDK, SERVER, check
from sdk_walk import Library, Slice
from test_sdk_review import encoded, fixture, verify_xml, READ_ONLY, REJECTED
from test_sdk_server import invoke, serve

EXPIRED = -13
EXPECTED = dict(formats=["docx", "xlsx"], default_denied=True, lease_expired=True,
                renewed=True, scoped_identity=True, downgrade_rejected=True, retry_revision=1)


def scenario(lib, kind, folder, tls):
    seed = folder / f"input.{kind}"
    cmd = encoded(fixture(seed)[0])
    work = folder / kind
    work.mkdir(mode=0o700)
    room = Room(work, seed)
    base = [SDK / SERVER, "--open", room.seed, "--serve-room", room.journal, "--members", room.members]
    secure = [*base, "--controlled", "--room-tls", tls, "--room-port", "0"]
    args = [lib.runtime, kind.encode(), seed.read_bytes()]
    members = json.loads(room.members.read_bytes())

    def policy(**settings):
        changed = [dict(m, **settings) if m["role"] == "edit" else m for m in members]
        room.members.write_bytes(encoded(changed))

    def login():
        return [*args, room.port, ACTORS["edit"].encode(), b"127.0.0.1", os.fsencode(tls / "ca.der")]

    @contextmanager
    def connect():
        handle = lib.call("room_connect_controlled", *login(), room.tokens["edit"].encode())
        check(handle > 0, f"Controlled room join failed ({handle})")
        try:
            yield handle
        finally:
            check(lib.call("room_close", handle) == 0, "Close failed")

    empty = Slice(None, 0)
    invoke([*base, "--controlled", "--room-port", "12345"], 2)
    check(not room.journal.exists(), "Cleartext launch left a journal")
    with serve(secure, room):
        original = room.journal.read_bytes()
        check(original.startswith(b"KOfficeRoom1C "), "Missing controlled journal identity")
        os.environ["KOFFICE_ROOM_TOKEN"] = room.tokens["edit"]
        check(lib.call("room_connect", *login()) == READ_ONLY, "Legacy session entered a controlled room")
        check(lib.call("room_connect_controlled", *login(), b"") == -2, "Empty credential accepted")
        check(lib.call("room_connect_controlled", *login(), room.tokens["owner"].encode()) == REJECTED,
              "Wrong actor entered a controlled room")
        os.environ["KOFFICE_ROOM_TOKEN"] = room.tokens["view"]
        with connect() as h:
            check(lib.call("room_draft_deadline", h) == READ_ONLY and
                  lib.call("room_prepare", h, 0, b"deferred", cmd, empty) == READ_ONLY, "Default enabled")
            policy(offlineDrafts=True, offlineDraftSeconds=86401)
            check(lib.call("room_pull", h) == READ_ONLY, "Invalid TTL accepted")
            policy(offlineDrafts=True)
            check(lib.call("room_pull", h) == 0, "Renewal failed")
            left = lib.call("room_draft_deadline", h) - time.time_ns() // 1_000_000
            check(28700000 < left <= 28800000, "Unexpected default lease length")
            policy(offlineDrafts=True, offlineDraftSeconds=1)
            check(lib.call("room_pull", h) == 0, "Timed grant failed")
            record = lib.read("room_prepare", h, 0, b"deferred", cmd)
            check(json.loads(record)["controlled"] is True and
                  all(v.encode() not in record for v in room.issued_tokens), "Invalid draft metadata")
            time.sleep(1.05)
            check(lib.call("room_draft_deadline", h) == EXPIRED and
                  lib.call("room_prepare", h, 0, b"after-expiry", cmd, empty) == EXPIRED, "Expired grant used")
            policy()
            check(lib.call("room_resume", h, record) == READ_ONLY and
                  lib.call("room_draft_copy", h, record, empty) == READ_ONLY and
                  lib.call("room_draft_deadline", h) == READ_ONLY,
                  "Offline privilege not revoked")
            check(room.journal.read_bytes() == original, "Rejected request wrote history")
    invoke([*base, "--status"], 1)
    policy(offlineDrafts=True)
    with serve(secure, room), connect() as h:
        check(lib.call("room_resume", h, record) == 1, "Reauthorized draft could not be submitted")
        committed = room.journal.read_bytes()
        check(lib.call("room_resume", h, record) == 1 and room.journal.read_bytes() == committed,
              "Duplicate commit")
        verify_xml(kind, seed.read_bytes(), lib.read("room_export", h, 1), True, False)
        policy()
        check(lib.call("room_draft_deadline", h) > 0 and lib.call("room_pull", h) == 1 and
              lib.call("room_prepare", h, 1, b"revoked", cmd, empty) == READ_ONLY, "Grant survived reload")
    check(invoke([*base, "--status", "--controlled"])["revision"] == 1, "Wrong stored revision")


def exercise():
    old = os.environ.get("KOFFICE_ROOM_TOKEN")
    lib = Library(SDK)
    try:
        with tempfile.TemporaryDirectory(prefix="controlled KOffice ") as tmp:
            folder = Path(tmp)
            tls = folder / "tls"
            invoke([SDK / SERVER, "--init-room-tls", tls, "--room-host", "127.0.0.1"])
            for kind in ("docx", "xlsx"):
                scenario(lib, kind, folder, tls)
    finally:
        if old is None:
            os.environ.pop("KOFFICE_ROOM_TOKEN", None)
        else:
            os.environ["KOFFICE_ROOM_TOKEN"] = old
        status = lib.call("runtime_destroy", lib.runtime)
        lib.lib.k_exit()
        check(status == 0, "Controlled room handle leaked")
    return EXPECTED.copy()


if __name__ == "__main__":
    print(json.dumps(exercise()))
