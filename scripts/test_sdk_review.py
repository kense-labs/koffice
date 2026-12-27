"""Exercise a contract host and a reporting host via the relocated C ABI and a live K peer."""
import base64
from contextlib import contextmanager
from decimal import Decimal
from hashlib import sha256
from io import BytesIO
import json
import os
from pathlib import Path
import re
import socket
import socketserver
import sys
import tempfile
import threading
import time
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from gate_collaboration import ACTORS, Room, SAVE, provision_room_identity, room_request
from generate_fixtures import W_NS, XL_NS, make_docx, make_xlsx
from sdk_build import SDK, check
from sdk_walk import Library, Slice
from test_sdk_rooms import peer, submission

READ_ONLY, STALE, REJECTED, NEED_APPROVAL = -4, -5, -8, -12
TENANT, REVIEWER, AGENT = b"tenant-42", b"oa-reviewer", b"document-assistant"


def encoded(obj):
    return json.dumps(obj, ensure_ascii=False).encode()


def fixture(path):
    if path.suffix == ".docx":
        make_docx(path, ["甲方采购合同", "付款期限为30日。", "附件一"])
        return (dict(action="replace_text", find="甲方", text="委托方"),
                dict(action="replace_text", find="30日", text="45日 <复核 & 确认>"))
    make_xlsx(path, [["项目", "单价", "两件合计"], ["服务费", 100, 0]])
    return (dict(action="set_number", sheet=0, row=1, col=1, number="125.5"),
            dict(action="set_formula", sheet=0, row=1, col=2, formula="=B2*2"))


def verify_xml(kind, seed, data, edited, proposed):
    """Check the package, text, formula and cached result without SDK readers."""
    part = "word/document.xml" if kind == "docx" else "xl/worksheets/sheet1.xml"
    with ZipFile(BytesIO(seed)) as original, ZipFile(BytesIO(data)) as result:
        check(result.testzip() is None and sorted(result.namelist()) == sorted(original.namelist())
              and all(result.read(p) == original.read(p) for p in original.namelist() if p != part),
              f"{kind} package changed outside {part}")
        xml = ET.fromstring(result.read(part))
    if kind == "docx":
        w = "{" + W_NS + "}"
        text = ["".join(t.text or "" for t in p.iter(w + "t")) for p in xml.iter(w + "p")]
        check(text == ["委托方采购合同" if edited else "甲方采购合同",
                       "付款期限为45日 <复核 & 确认>。" if proposed else "付款期限为30日。", "附件一"],
              "Contract paragraphs disagree with the approved changes")
        return
    x = "{" + XL_NS + "}"
    rows = list(xml.iter(x + "c"))
    cells = {c.attrib["r"]: c for c in rows}
    check(len(rows) == 6 and set(cells) == {"A1", "B1", "C1", "A2", "B2", "C2"}
          and [cells[p].findtext(".//" + x + "t") for p in ("A1", "B1", "C1", "A2")]
          == ["项目", "单价", "两件合计", "服务费"], "Report labels or dimensions changed")
    price = Decimal("125.5" if edited else "100")
    check(all(cells[p].get("t", "n") == "n" for p in ("B2", "C2"))
          and cells["B2"].find(x + "f") is None and Decimal(cells["B2"].findtext(x + "v")) == price
          and cells["C2"].findtext(x + "f") == ("B2*2" if proposed else None)
          and Decimal(cells["C2"].findtext(x + "v")) == (price * 2 if proposed else 0),
          "Report numeric value, formula or cached result disagrees with the approved changes")


@contextmanager
def connection(lib, room, ca, role, port=None):
    key = "KOFFICE_ROOM_TOKEN"
    previous = os.environ.get(key)
    handle = 0
    try:
        os.environ[key] = room.tokens[role]

        def connect(actor):
            return lib.call("room_connect", lib.runtime, room.seed.suffix[1:].encode(), room.seed.read_bytes(),
                            port or room.port, ACTORS[actor].encode(),
                            b"127.0.0.1" if ca else b"", os.fsencode(ca) if ca else b"")

        if role == "view":
            handle = connect("owner")
            check(handle == REJECTED, "Viewer token was accepted for the owner")
        handle = connect(role)
        check(handle > 0, f"Cannot connect {role} to {room.seed.name} ({handle})")
        yield handle
    finally:
        if previous is None:
            os.environ.pop(key, None)
        else:
            os.environ[key] = previous
        if handle > 0:
            check(lib.call("room_close", handle) == 0, "Room close failed")


@contextmanager
def approval(lib, handle, revision, document, cmd, prior_digest, before):
    sid = lib.call("room_open_review", handle, revision, TENANT, REVIEWER)
    check(sid > 0, f"Cannot open review at {revision} ({sid})")
    try:
        operations = cmd if isinstance(cmd, list) else [cmd]
        batch = encoded(operations)
        check(lib.call("session_revision", sid) == revision
              and lib.call("session_execute", sid, revision, encoded(operations[0])) == READ_ONLY
              and lib.call("session_apply_batch", sid, revision, batch) == READ_ONLY,
              "Review allowed a private write or opened at the wrong revision")
        invalid = encoded([*operations, dict(action="save")])
        check(lib.call("ai_propose", sid, revision, AGENT, invalid, 60000) == REJECTED
              and lib.read("session_export", sid, revision) == before,
              "Room accepted an invalid batch prefix or mutated the document")
        proposal = lib.call("ai_propose", sid, revision, AGENT, batch, 60000)
        check(proposal > 0, f"Failed to stage {len(operations)} reviewed operations ({proposal})")
        ids = (sid, proposal)
        preview = json.loads(lib.read("ai_preview", *ids))
        expected = dict(tenant=TENANT.decode(), reviewer=REVIEWER.decode(), document=document,
                        submitter=ACTORS["owner"], actor=AGENT.decode(), id=proposal, session=sid,
                        baseRevision=revision, operations=operations, requiredPermissions=["edit"], approved=False)
        check(all(preview[k] == v for k, v in expected.items()) and preview["before"] and preview["after"]
              and re.fullmatch("[0-9a-f]{64}", preview["reviewDigest"]), "Wrong OA review binding")
        digest = preview["reviewDigest"].encode()
        candidate = lib.read("ai_preview_bytes", *ids)
        check(digest != prior_digest
              and lib.call("ai_decide", *ids, 1) == REJECTED
              and lib.call("ai_review_decide", *ids, b"wrong-reviewer", digest, 1) == REJECTED
              and lib.call("ai_review_decide", *ids, REVIEWER, prior_digest, 1) == REJECTED
              and lib.call("room_apply", handle, *ids) == NEED_APPROVAL, "Approval bypass")
        check(lib.call("ai_review_decide", *ids, REVIEWER, digest, 1) == 0
              and json.loads(lib.read("ai_preview", *ids)) == dict(preview, approved=True)
              and lib.read("ai_preview_bytes", *ids) == candidate
              and lib.call("ai_apply", *ids) == REJECTED
              and lib.read("session_export", sid, revision) == before, "Approval changed or published local content")
        yield ids, digest, candidate
    finally:
        check(lib.call("session_close", sid, 1) == 0, "Review session close failed")


def compare_exports(lib, handle, other, revision):
    check(lib.call("room_pull", handle) == revision, "C host did not converge")
    data = lib.read("room_export", handle, revision)
    pulled, exported = other("pull"), other("export")
    check(pulled["status"] == pulled["revision"] == exported["revision"] == revision
          and exported["status"] == 0 and base64.b64decode(exported["data"], validate=True) == data,
          f"K peer disagrees with the C host at revision {revision}")
    return data


def server_preconditions(folder, source, preview):
    """Exercise the room's own rejection paths even when a client skipped local checks."""
    work = folder / "guard"
    work.mkdir()
    room = Room(work, source)
    with room.serving():
        joined = json.loads(room_request(room, "owner", "spreadsheet"))
        digest = sha256(preview).hexdigest()
        change = dict(kind=3, sheet=0, row=1, col=2, delta=0, text="=B2*2", rev=0,
                      actor=ACTORS["owner"], time=int(time.time()*1000)+60000, id="1"*64)

        def send(expected, **fields):
            request = (f"{room.tokens['owner']}\nspreadsheet-{room.digest}\n{joined['room']}\n"
                       f"REVIEW1\n{expected}\n").encode() + encoded(dict(change, **fields))
            with socket.create_connection(("127.0.0.1", room.port), timeout=10) as conn:
                conn.sendall(str(len(request)).encode() + b"\n" + request)
                with conn.makefile("rb") as stream:
                    size = int(stream.readline(12))
                    check(0 < size <= 65536, "Invalid room acknowledgement")
                    response = stream.read(size)
                    check(len(response) == size, "Truncated room acknowledgement")
                    return response.split(b"\n", 1)[0]

        before = room.journal.read_bytes()
        check(send("0"*64) == b"ERR invalid_document_operation"
              and send(digest, actor=ACTORS["edit"]) == b"ERR permission_denied"
              and send(digest, time=1) == b"ERR approval_expired"
              and room.journal.read_bytes() == before, "Invalid review reached the room log")
        check(json.loads(send(digest))["revision"] == 1, "Current reviewed command was refused")
        after = room.journal.read_bytes()
        check(json.loads(send(digest))["revision"] == 1
              and send(digest, id="2"*64, col=3) == b"ERR revision_conflict"
              and room.journal.read_bytes() == after, "Duplicate or stale disjoint write changed history")


def scenario(lib, binary, folder, ca, kind):
    source = folder / f"source.{kind}"
    edit, cmd = fixture(source)
    seed = source.read_bytes()
    (folder / kind).mkdir()
    room = Room(folder / kind, source)
    with room.serving(tls=ca.parent), peer(binary, room, ca, "edit") as other:
        initial = room.journal.read_bytes()
        document = initial.splitlines()[0].split()[-1].decode()
        with connection(lib, room, ca, "view") as viewer:
            check(lib.read("room_export", viewer, 0) == seed
                  and lib.call("room_open_review", viewer, 0, TENANT, REVIEWER) == READ_ONLY
                  and lib.call("room_submit", viewer, 0, b"viewer", encoded(cmd)) == READ_ONLY,
                  "Wrong viewer permissions")
        with connection(lib, room, ca, "owner") as handle:
            check(lib.call("room_pull", viewer) == -1, "Closed viewer handle acquired owner rights")
            with approval(lib, handle, 0, document, cmd, b"0" * 64, seed) as (ids, old_digest, stale):
                verify_xml(kind, seed, stale, False, True)
                check(compare_exports(lib, handle, other, 0) == seed and room.journal.read_bytes() == initial,
                      "Staging or approval changed the room")
                ack = other(submission(0, "peer-edit", edit))
                check(ack["status"] == ack["revision"] == 1, f"Peer edit failed ({ack['error']})")
                updated = room.journal.read_bytes()
                check(lib.call("room_apply", handle, *ids) == STALE
                      and lib.call("ai_preview_bytes", *ids, Slice(None, 0)) == STALE
                      and lib.call("room_export", handle, 0, Slice(None, 0)) == STALE
                      and room.journal.read_bytes() == updated, "Obsolete review survived a peer edit")
            before = compare_exports(lib, handle, other, 1)
            verify_xml(kind, seed, before, True, False)
            with approval(lib, handle, 1, document, cmd, old_digest, before) as (ids, digest, candidate):
                verify_xml(kind, seed, candidate, True, True)
                check(candidate != stale and lib.read("room_export", handle, 1) == before
                      and room.journal.read_bytes() == updated, "Reapproval changed the room prematurely")
                revision = lib.call("room_apply", handle, *ids)
                check(revision == 2, f"Failed to publish {kind} approval ({revision})")
                committed = room.journal.read_bytes()
                events = [json.loads(line) for line in committed.splitlines()[1:]]
                check([(e["rev"], e["actor"], e["id"]) for e in events]
                      == [(1, ACTORS["edit"], "peer-edit"), (2, ACTORS["owner"], digest.decode())],
                      "Wrong room publication identity or history")
                check(lib.call("room_apply", handle, *ids) == READ_ONLY, "Approval was reusable")
            after = compare_exports(lib, handle, other, revision)
            check(after == candidate and room.journal.read_bytes() == committed and source.read_bytes() == seed,
                  "Published bytes differ from approval or retry changed history")
            verify_xml(kind, seed, after, True, True)
    if kind == "xlsx":
        server_preconditions(folder, source, stale)
    return dict(revision=revision, before_sha256=sha256(before).hexdigest(), after_sha256=sha256(after).hexdigest(),
                identity_rejected=True, legacy_rejected=True, viewer_rejected=True, stale_rejected=True,
                retry_rejected=True, converged=True)


def batch_scenario(lib, binary, folder, ca, kind):
    source = folder / f"batch.{kind}"
    edit, cmd = fixture(source)
    seed = source.read_bytes()
    work = folder / f"batch-{kind}"
    work.mkdir()
    room = Room(work, source)
    if kind == "docx":
        # The second operation only exists after applying the first one.
        draft = dict(cmd, text="草案期限")
        final = dict(cmd, find=draft["text"])
        later = dict(edit, find="委托方", text="受让方")
    else:
        draft = dict(edit, number="172.25")
        final = edit
        later = dict(edit, number="200")
    ops = [draft, final] if kind == "docx" else [draft, cmd, final]
    with room.serving(tls=ca.parent), peer(binary, room, ca, "edit") as other, \
            connection(lib, room, ca, "owner") as handle:
        initial = room.journal.read_bytes()
        document = initial.splitlines()[0].split()[-1].decode()
        check(lib.call("room_submit", handle, 0, b"direct-batch", encoded(ops)) == REJECTED,
              "Direct submit accepted an array")
        with approval(lib, handle, 0, document, ops, b"0"*64, seed) as (ids, old_digest, _):
            check(room.journal.read_bytes() == initial, "Batch preview published unapproved data")
            check(other(submission(0, "peer-edit", edit))["status"] == 1, "Peer edit failed")
            updated = room.journal.read_bytes()
            check(lib.call("room_apply", handle, *ids) == STALE and room.journal.read_bytes() == updated,
                  "Stale batch overwrote a concurrent edit")
        before = compare_exports(lib, handle, other, 1)
        with approval(lib, handle, 1, document, ops, old_digest, before) as (ids, digest, candidate):
            verify_xml(kind, seed, candidate, True, True)
            check(room.journal.read_bytes() == updated and lib.call("room_apply", handle, *ids) == 2,
                  "Failed to commit approved batch at a single revision")
            committed = room.journal.read_bytes()
            lines = committed.splitlines()
            event = json.loads(lines[-1])
            checksum, commands = event["text"].split("\n", 1)
            check(len(lines) == 3 and event["kind"] == 16 and event["rev"] == 2
                  and event["id"] == digest.decode() and event["actor"] == ACTORS["owner"]
                  and checksum == sha256(candidate).hexdigest() and json.loads(commands) == ops
                  and lib.call("room_apply", handle, *ids) == READ_ONLY,
                  "Unexpected batch history, digest or duplicate approval")
        check(compare_exports(lib, handle, other, 2) == candidate and room.journal.read_bytes() == committed,
              "Batch preview differs from authoritative revision")
        check(other(submission(2, "after-batch", later))["status"] == 3, "Post-batch edit failed")
        changed = compare_exports(lib, handle, other, 3)
        check(changed != candidate, "Post-batch edit was lost")
    with room.serving(tls=ca.parent), peer(binary, room, ca, "edit", 3) as other, \
            connection(lib, room, ca, "owner") as handle:
        check(compare_exports(lib, handle, other, 3) == changed, "Restart changed the mixed journal")
        for step, (version, expected) in enumerate(((1, before), (2, candidate)), 4):
            state, path = room.client("owner", [dict(action="restore_version", version=version), SAVE],
                                      f"restore-{version}", ca=ca)
            check(state["room"]["revision"] == step and path.read_bytes() == expected
                  and compare_exports(lib, handle, other, step) == expected,
                  "Desktop restore split a batch or changed its reviewed bytes")
    return dict(batch_atomic=True, batch_reloaded=True)


def dropped_responses(lib, folder, grouped=False):
    """Lose both write acknowledgements and the first reconciliation response."""
    work = folder / ("lost-batch" if grouped else "lost")
    work.mkdir()
    source = folder / "report.xlsx"
    edit, cmd = fixture(source)
    if grouped:
        cmd = [edit, cmd]
    room = Room(work, source)
    drops = []
    writes = []

    def receive(stream):
        size = int(stream.readline(12))
        check(0 < size < 5*1024*1024, "Invalid local test frame")
        data = stream.read(size)
        check(len(data) == size, "Incomplete local test frame")
        return data

    class DropReplies(socketserver.StreamRequestHandler):
        def handle(self):
            self.connection.settimeout(10)
            data = receive(self.rfile)
            write = b"\nREVIEW1\n" in data
            with socket.create_connection(("127.0.0.1", room.port), timeout=10) as upstream:
                upstream.sendall(str(len(data)).encode() + b"\n" + data)
                with upstream.makefile("rb") as stream:
                    result = receive(stream)
            if write:
                writes.append(sha256(data).hexdigest())
            if (write or drops) and len(drops) < 3:
                drops.append(write)
                return
            self.wfile.write(str(len(result)).encode() + b"\n" + result)

    with room.serving(), socketserver.TCPServer(("127.0.0.1", 0), DropReplies) as proxy:
        thread = threading.Thread(target=proxy.serve_forever, daemon=True)
        thread.start()
        try:
            doc = room.journal.read_bytes().splitlines()[0].split()[-1].decode()
            with connection(lib, room, None, "owner", proxy.server_address[1]) as handle, \
                    approval(lib, handle, 0, doc, cmd, b"0"*64, source.read_bytes()) as (ids, digest, candidate):
                check(lib.call("room_apply", handle, *ids) == -15 and drops == [True, True, False],
                      "An unconfirmed write was reported as committed or cancelled")
                journal = room.journal.read_bytes()
                check(len(journal.splitlines()) == 2 and digest in journal and
                      lib.call("session_close", ids[0], 0) == -15 and
                      lib.call("ai_review_decide", *ids, REVIEWER, digest, 0) == -15,
                      "Host could forget or reject an unknown result")
                check(lib.call("room_apply", handle, *ids) == 1 and len(writes) == 2 and
                      writes[0] == writes[1] and room.journal.read_bytes() == journal and
                      lib.read("room_export", handle, 1) == candidate, "Receipt reconciliation changed the document")
                observed = []
                while lib.call("event_poll", lib.runtime, Slice(None, 0)) > 0:
                    event = json.loads(lib.read("event_poll", lib.runtime))
                    if event.get("reviewDigest") == digest.decode():
                        observed.append(event["type"])
                check(observed == ["ProposalReady", "ProposalApproved", "RoomCommitUnknown", "RoomProposalApplied"],
                      f"Inconsistent confirmation audit {observed}")
        finally:
            proxy.shutdown()
            thread.join(5)


def exercise(root: Path) -> dict:
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        ca = provision_room_identity(folder / "identity", "127.0.0.1")
        lib = Library(root)
        try:
            result = {kind: scenario(lib, root / "room", folder, ca, kind) for kind in ("docx", "xlsx")}
            for kind in result:
                result[kind].update(batch_scenario(lib, root / "room", folder, ca, kind))
            dropped_responses(lib, folder)
            result["xlsx"]["lost_ack_reconciled"] = True
            dropped_responses(lib, folder, grouped=True)
            result["xlsx"]["batch_lost_ack_reconciled"] = True
        finally:
            status = lib.call("runtime_destroy", lib.runtime)
            lib.lib.k_exit()
        check(status == 0, "C host retained a session")
        return result


if __name__ == "__main__":
    print(json.dumps(exercise(Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else SDK)))
