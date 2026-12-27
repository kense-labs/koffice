"""Host-persisted human drafts against the public C ABI and a restarted TLS server."""
import argparse
from contextlib import ExitStack
from decimal import Decimal
from hashlib import sha256
from io import BytesIO
import json
import os
from pathlib import Path
import tempfile
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from gate_collaboration import ACTORS, Room
from generate_fixtures import W_NS, XL_NS
from sdk_build import SDK, SERVER, check
from sdk_walk import Library, Slice
from test_sdk_review import READ_ONLY, REJECTED, STALE, connection, encoded, fixture
from test_sdk_server import invoke, serve


def verify_package(seed, data, first, second, formula=False):
    """Read exported OOXML independently of the SDK, including unchanged parts."""
    word = seed.suffix == ".docx"
    part = "word/document.xml" if word else "xl/worksheets/sheet1.xml"
    with ZipFile(seed) as original, ZipFile(BytesIO(data)) as output:
        check(output.testzip() is None and sorted(output.namelist()) == sorted(original.namelist())
              and all(original.read(n) == output.read(n) for n in original.namelist() if n != part),
              "Draft changed an unrelated package part")
        root = ET.fromstring(output.read(part))
    if word:
        w = "{" + W_NS + "}"
        paragraphs = ["".join(t.text or "" for t in p.iter(w + "t")) for p in root.iter(w + "p")]
        check(paragraphs == [first + "采购" + second, "付款期限为30日。", "附件一"],
              f"Unexpected contract paragraphs {paragraphs}")
        return
    x = "{" + XL_NS + "}"
    rows = list(root.iter(x + "c"))
    cells = {c.attrib["r"]: c for c in rows}
    check(len(rows) == 6 and set(cells) == {"A1", "B1", "C1", "A2", "B2", "C2"} and
          [cells[p].findtext(".//" + x + "t") for p in ("A1", "B1", "C1", "A2")] ==
          ["项目", "单价", "两件合计", "服务费"], "Report labels or dimensions changed")
    for ref, wanted in (("B2", first), ("C2", second)):
        c = cells[ref]
        check(c.get("t", "n") == "n" and Decimal(c.findtext(x + "v")) == Decimal(wanted) and
              c.findtext(x + "f") == ("B2*2" if formula and ref == "C2" else None),
              f"Unexpected numeric value or formula in {ref}")


def recompute(prefix):
    return prefix + b',"sha256":"' + sha256(prefix).hexdigest().encode() + b'"}'


def reject_record(lib, handle, record, expected):
    for name, args in (("room_resume", (record,)), ("room_draft_copy", (record, Slice(None, 0)))):
        result = lib.call(name, handle, *args)
        check(result == expected, f"{name} returned {result} instead of {expected}")


def assert_revoked(lib, handle, room, record, revision, raw):
    original = room.members.read_bytes()
    downgraded = json.loads(original)
    # A valid member file requires exactly one owner.
    for member in downgraded:
        if member["actor"] == ACTORS["owner"]:
            member["role"] = "view"
        elif member["actor"] == ACTORS["edit"]:
            member["role"] = "owner"
    before = room.journal.read_bytes()
    try:
        room.members.write_bytes(encoded(downgraded))
        reject_record(lib, handle, record, READ_ONLY)
        check(lib.call("room_prepare", handle, revision, b"revoked", raw, Slice(None, 0)) == READ_ONLY,
              "A downgraded identity retained permission to prepare")
    finally:
        room.members.write_bytes(original)
    check(lib.call("room_pull", handle) == revision and before == room.journal.read_bytes(),
          "Reauthorizing the owner changed the journal")


def persist(path, room, base, op, command, record):
    item = json.loads(record)
    prefix = record.rsplit(b',"sha256":', 1)[0]
    check(item == dict(version=1, room=room.journal.read_bytes().splitlines()[0].split()[-1].decode(),
                       actor=ACTORS["owner"], base=0, baseSha256=sha256(base).hexdigest(),
                       operation=op.decode(), command=encoded(command).decode(), sha256=sha256(prefix).hexdigest())
          and all(token.encode() not in record for token in room.issued_tokens),
          "Draft identity, command, base, checksum or credential isolation mismatch")
    with path.open("xb") as stream:
        path.chmod(0o600)
        stream.write(record)
        stream.flush()
        os.fsync(stream.fileno())


def scenario(lib, server, folder, ca, kind):
    seed = folder / f"source.{kind}"
    remote, formula = fixture(seed)
    if kind == "docx":
        merge = dict(action="replace_text", find="合同", text="协议")
        conflict = dict(remote, text="客户")
        later = dict(merge, find="协议", text="文书")
        original, changed, local = "甲方", "委托方", "客户"
        prior, combined, final = "合同", "协议", "文书"
    else:
        # Formula dependencies may extend beyond a single cell. Check refusal
        # separately, and use a literal C2 for the non-overlapping write.
        merge = dict(remote, col=2, number="251")
        conflict = dict(remote, number="80")
        later = dict(merge, number="777")
        original, changed, local = "100", "125.5", "80"
        prior, combined, final = "0", "251", "777"
    work = folder / kind
    work.mkdir(mode=0o700)
    room = Room(work, seed)
    secure = [server, "--open", room.seed, "--serve-room", room.journal, "--members", room.members,
              "--room-port", "0", "--room-bind", "127.0.0.1", "--room-tls", ca.parent]
    queue = work / "host"
    queue.mkdir(mode=0o700)
    commands = {"merge": merge, "conflict": conflict}
    if kind == "xlsx":
        commands["formula"] = formula

    with ExitStack() as active:
        with serve(secure, room):
            handle = active.enter_context(connection(lib, room, ca, "owner"))
            check(lib.call("room_pull", handle) == 0, "Unexpected starting revision")
            base = lib.read("room_export", handle, 0)
            verify_package(seed, base, original, prior)
            before = room.journal.read_bytes()
        # The server process has exited. Only the last authorized client
        # snapshot can be used, and room_prepare must work without a listener.
        check(room.port is None, "Expected a dead server")
        check(lib.call("room_prepare", handle, 1, b"wrong-base", encoded(merge), Slice(None, 0)) == STALE,
              "Draft accepted a nonexistent base")
        check(lib.call("room_prepare", handle, 0, b"review", encoded([merge]), Slice(None, 0)) == REJECTED,
              "Review batch bypassed approval")
        for name, cmd in commands.items():
            draft = lib.read("room_prepare", handle, 0, name.encode(), encoded(cmd))
            persist(queue / name, room, base, name.encode(), cmd, draft)
        check(before == room.journal.read_bytes(), "Offline preparation changed the journal")
    records = {name: (queue / name).read_bytes() for name in commands}
    record = records["merge"]
    with serve(secure, room):
        with connection(lib, room, ca, "edit") as peer:
            reject_record(lib, peer, record, REJECTED)
            check(lib.call("room_submit", peer, 0, b"peer", encoded(remote)) == 1,
                  "Peer edit failed")
            peer_bytes = lib.read("room_export", peer, 1)
            verify_package(seed, peer_bytes, changed, prior)
        with connection(lib, room, ca, "owner") as owner:
            untouched = room.journal.read_bytes()
            check(lib.call("room_pull", owner) == 1, "Lost peer edit on reconnect")
            # Even a correctly recomputed checksum cannot change the binding.
            prefix = record.rsplit(b',"sha256":', 1)[0]
            for field in ("baseSha256", "room"):
                value = json.loads(record)[field].encode()
                replacement = (b"0" if value[:1] != b"0" else b"1") + value[1:]
                altered = prefix.replace(value, replacement, 1)
                reject_record(lib, owner, recompute(altered), REJECTED)
            reject_record(lib, owner, record.replace(b'"merge"', b'"altered"'), REJECTED)
            assert_revoked(lib, owner, room, record, 1, encoded(merge))
            if kind == "xlsx":
                check(lib.call("room_resume", owner, records["formula"]) == STALE,
                      "Formula silently rebased on a changed dependency")
                verify_package(seed, lib.read("room_draft_copy", owner, records["formula"]), original, "200", True)
            verify_package(seed, lib.read("room_draft_copy", owner, record), original, combined)
            check(room.journal.read_bytes() == untouched, "Rejected or previewed draft mutated history")
            result = lib.call("room_resume", owner, record)
            check(result == 2, f"{kind} disjoint edit failed to rebase ({result})")
            combined_bytes = lib.read("room_export", owner, 2)
            verify_package(seed, combined_bytes, changed, combined)
            committed = room.journal.read_bytes()
            check(len(committed.splitlines()) == 3 and committed.startswith(untouched),
                  "Merged draft did not append exactly one event")
            second = records["conflict"].rsplit(b',"sha256":', 1)[0]
            collision = recompute(second.replace(b'"operation":"conflict"', b'"operation":"merge"'))
            check(lib.call("room_resume", owner, collision) == REJECTED and
                  lib.call("room_prepare", owner, 2, b"merge", encoded(later), Slice(None, 0)) == REJECTED,
                  "A second command reused an acknowledged operation ID")
            check(lib.call("room_resume", owner, records["conflict"]) == STALE,
                  "Overlapping draft replaced a peer edit")
            verify_package(seed, lib.read("room_draft_copy", owner, records["conflict"]), local, prior)
            check(lib.read("room_export", owner, 2) == combined_bytes and
                  lib.call("room_resume", owner, record) == 2 and room.journal.read_bytes() == committed,
                  "Conflict or duplicate changed remote history")
            assert_revoked(lib, owner, room, record, 2, encoded(merge))
        with connection(lib, room, ca, "edit") as peer:
            check(lib.call("room_submit", peer, 2, b"next", encoded(later)) == 3,
                  "Second edit at the acknowledged location failed")
            latest = lib.read("room_export", peer, 3)
            verify_package(seed, latest, changed, final)
            journal = room.journal.read_bytes()
    with serve(secure, room), connection(lib, room, ca, "owner") as owner:
        # A later overlapping edit cannot suppress a pre-existing receipt.
        check(lib.call("room_resume", owner, (queue / "merge").read_bytes()) == 3 and
              lib.read("room_export", owner, 3) == latest and room.journal.read_bytes() == journal,
              "Restarted retry duplicated a write or lost the newer edit")
        check(lib.call("room_resume", owner, records["conflict"]) == STALE,
              "Restart changed conflict resolution")
    check(all((queue / name).read_bytes() == data for name, data in records.items())
          and room.seed.read_bytes() == seed.read_bytes() and room.journal.read_bytes() == journal
          and len(journal.splitlines()) == 4, "Lost or changed a host draft, original or room history")
    return dict(drafts=len(records), revision=3, merged_sha256=sha256(combined_bytes).hexdigest(),
                latest_sha256=sha256(latest).hexdigest(), conflict_preserved=True, retry_after_restart=True)


def exercise(server: Path = None, sdk: Path = SDK) -> dict:
    sdk = sdk.resolve()
    server = (server or sdk / SERVER).resolve()
    with tempfile.TemporaryDirectory(prefix="koffice room drafts ") as tmp:
        folder = Path(tmp)
        tls = folder / "identity"
        ca = tls / "ca.der"
        check(invoke([server, "--init-room-tls", tls, "--room-host", "127.0.0.1"])["authority"] == ca.name,
              "TLS setup failed")
        lib = Library(sdk)
        try:
            results = {kind: scenario(lib, server, folder, ca, kind) for kind in ("docx", "xlsx")}
        finally:
            status = lib.call("runtime_destroy", lib.runtime)
            lib.lib.k_exit()
        check(status == 0, "Draft test leaked C handles")
    return dict(tls=True, offline=True, identity_bound=True, tampering_rejected=True,
                live_revocation=True, independent_xml=True, formats=results)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--server", type=Path)
    parser.add_argument("--sdk", type=Path, default=SDK)
    args = parser.parse_args()
    print(json.dumps(exercise(args.server, args.sdk)))
