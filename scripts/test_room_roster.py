"""Sequential membership, authorization and journal checks against a local TLS room."""
from contextlib import contextmanager
from hashlib import sha256
import json
import os
from pathlib import Path
import secrets
import tempfile

from gate_collaboration import Room
from sdk_build import LIBRARY, SDK, SERVER, check
from sdk_walk import Library, Slice
from test_sdk_review import READ_ONLY, REJECTED, encoded
from test_sdk_server import invoke, serve


@contextmanager
def connect(lib, room, ca, member):
    key = "KOFFICE_ROOM_TOKEN"
    previous = os.environ.get(key)
    try:
        os.environ[key] = member["token"]
        # The service opens a .markdown file. The public ABI format ID is md.
        handle = lib.call("room_connect", lib.runtime, b"md", room.seed.read_bytes(), room.port,
                          member["actor"].encode(), b"127.0.0.1", os.fsencode(ca))
        check(handle > 0, f"room connection failed for {member['actor']} ({handle})")
        try:
            yield handle
        finally:
            check(lib.call("room_close", handle) == 0, "room close failed")
    finally:
        if previous is None:
            os.environ.pop(key, None)
        else:
            os.environ[key] = previous


def publish(room, members):
    temp = room.members.with_suffix(".new")
    with temp.open("xb") as output:
        temp.chmod(0o600)
        output.write(encoded(members))
    temp.replace(room.members)


def check_grants(lib, room, handle, roster, extra, command, content):
    """Exercise changes on one already connected writer, without reconnecting."""
    committed = room.journal.read_bytes()
    editor = roster[1]

    def deny(members, status, readable=False):
        publish(room, members)
        check(lib.call("room_pull", handle) == (1 if readable else status), "unexpected read grant")
        if readable:
            check(lib.read("room_export", handle, 1) == content, "viewer lost read access")
        else:
            check(lib.call("room_export", handle, 1, Slice(None, 0)) == status, "export after revocation")
        for rev, op in ((1, b"new-edit"), (0, b"first-edit")):
            check(lib.call("room_submit", handle, rev, op, command) == status, "unauthorized edit or retry")
        check(room.journal.read_bytes() == committed, "refused access modified the log")

    # The token must follow its principal, never its former position or a renamed actor.
    deny([roster[0], dict(editor, role="view"), *roster[2:]], READ_ONLY, readable=True)
    deny([roster[0], *roster[2:]], READ_ONLY)
    deny([roster[0], dict(editor, actor="replacement"), *roster[2:]], REJECTED)
    deny([*roster, extra], READ_ONLY)
    publish(room, roster[1:] + roster[:1])
    check(lib.call("room_submit", handle, 0, b"first-edit", command) == 1
          and room.journal.read_bytes() == committed, "restored grant lost the existing receipt")


def exercise(sdk=SDK):
    sdk = Path(sdk).resolve()
    server = sdk / SERVER
    manifest = json.loads((sdk / "sdk.json").read_bytes())
    for path in (SERVER, LIBRARY):
        check(sha256((sdk / path).read_bytes()).hexdigest() == manifest["files"][path],
              f"mismatched SDK artifact {path}")
    with tempfile.TemporaryDirectory(prefix="koffice-roster-") as tmp:
        folder = Path(tmp)
        work, tls = folder / "room", folder / "identity"
        work.mkdir(mode=0o700)
        seed = folder / "team.markdown"
        seed.write_bytes("# 评审记录\n".encode())
        room = Room(work, seed)
        ca = tls / "ca.der"
        invoke([server, "--init-room-tls", tls, "--room-host", "127.0.0.1"])
        base = [server, "--open", room.seed, "--serve-room", room.journal, "--members", room.members]
        secure = [*base, "--room-port", "0", "--room-bind", "127.0.0.1", "--room-tls", tls]
        members = [dict(actor=f"user-{i:02}", token=secrets.token_hex(24),
                        role="owner" if i == 0 else "edit" if i <= 50 else "view") for i in range(65)]
        roster, extra = members[:64], members[64]
        room.issued_tokens.update(m["token"] for m in members)
        publish(room, members)
        port = work / "invalid-port"
        invoke([*secure, "--port-file", port], 1)
        check(not port.exists() and not room.journal.exists(), "oversized roster initialized a room")
        publish(room, roster)
        lib = Library(sdk)
        try:
            content = seed.read_bytes()
            with serve(secure, room):
                before = room.journal.read_bytes()
                check(before.startswith(f"KOfficeRoom1 markdown-{room.digest} ".encode()), "wrong seed binding")
                for revision, actor in enumerate(roster[1:51], 1):
                    with connect(lib, room, ca, actor) as handle:
                        check(lib.call("room_pull", handle) == revision-1, "writer missed predecessor")
                        if revision == 1:
                            publish(room, list(reversed(roster)))  # old writer slot is now a viewer
                        text = f"已审阅 {actor['actor']}"
                        command = encoded(dict(action="type_text", text=text))
                        # A distinct principal may use its own first-edit receipt.
                        check(lib.call("room_submit", handle, revision-1, b"first-edit", command) == revision,
                              f"write failed at {revision}")
                        content += text.encode() + b"\n"
                        journal = room.journal.read_bytes()
                        check(journal.startswith(before) and journal[len(before):].count(b"\n") == 1,
                              "journal not extended by exactly one event")
                        entry = json.loads(journal[len(before):])
                        check((entry["rev"], entry["actor"], entry["id"], entry["text"]) ==
                              (revision, actor["actor"], "first-edit", text), "wrong journal attribution")
                        before = journal
                        if revision == 1:
                            check_grants(lib, room, handle, roster, extra, command, content)
            check(invoke([*base, "--status"])["revision"] == 50, "wrong journal revision")
            with serve(secure, room):
                for actor in reversed(roster):
                    with connect(lib, room, ca, actor) as handle:
                        check(lib.call("room_pull", handle) == 50 and lib.read("room_export", handle, 50) == content,
                              f"restart readback mismatch for {actor['actor']}")
                check(room.journal.read_bytes() == before and room.seed.read_bytes() == seed.read_bytes(),
                      "restart or synchronization modified the journal or seed")
                check(all(token.encode() not in before for token in room.issued_tokens), "credential in journal")
        finally:
            result = lib.call("runtime_destroy", lib.runtime)
            lib.lib.k_exit()
        check(result == 0, "runtime leaked a room handle")
        return dict(version=manifest["version"], mode="sequential", tls=True, extension=seed.suffix,
                    members=64, writers=50, revision=50, restart_readers=64, oversized_rejected=True,
                    reordered=True, downgraded=True, revoked=True, actor_rebinding_rejected=True,
                    rejected_log_unchanged=True, export_sha256=sha256(content).hexdigest())


if __name__ == "__main__":
    print(json.dumps(exercise(), ensure_ascii=False))
