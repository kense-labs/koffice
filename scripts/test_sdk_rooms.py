"""Run the K room example against a real TLS desktop process."""
import base64
from contextlib import contextmanager
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile

from gate_collaboration import ACTORS, Room, SAVE, SYNC, check, provision_room_identity, workspace_state
from generate_fixtures import make_docx, make_xlsx
from sdk_cases import KINDS, MANIFEST, command, persisted
from toolchain import ROOT


@contextmanager
def peer(binary, room, ca, role, revision=0):
    proc = subprocess.Popen([binary, room.seed.suffix[1:], room.seed, str(room.port),
                             ACTORS[role], "127.0.0.1", ca], cwd=ROOT,
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            env={**os.environ, "KOFFICE_ROOM_TOKEN": room.tokens[role]})

    def request(line=None):
        if line is not None:
            proc.stdin.write((line + "\n").encode())
            proc.stdin.flush()
        if os.name == "posix":
            check(select.select([proc.stdout], [], [], 30)[0], "SDK room response timeout")
        raw = proc.stdout.readline()
        check(raw and all(secret.encode() not in raw for secret in room.issued_tokens),
              "Missing SDK response or credential disclosure")
        return json.loads(raw)

    try:
        hello = request()
        check(hello["status"] == hello["revision"] == revision and hello["role"] == role and hello["online"],
              "Wrong initial room identity or version")
        yield request
        proc.stdin.close()
        proc.stdin = None
        check(proc.wait(timeout=10) == 0, "Room example failed to shut down")
    finally:
        if proc.poll() is None:
            proc.kill()
        _, error = proc.communicate(timeout=10)
        check(all(s.encode() not in error for s in room.issued_tokens), "Token printed on stderr")


def submission(revision, key, cmd):
    return f"{revision}\t{key}\t" + json.dumps(cmd, ensure_ascii=False)


def verify_live_acl(room, writer, cmd):
    original = room.members.read_bytes()
    members = json.loads(original)
    editor = next(m for m in members if m["role"] == "edit")
    journal = room.journal.read_bytes()
    editor["role"] = "view"
    try:
        room.members.write_bytes(json.dumps(members).encode())
        refused = writer(submission(1, "downgraded", cmd))
        check(refused["status"] == -4 and refused["role"] == "view" and refused["error"] == "permission_denied",
              "Existing SDK peer retained edit permission")
        denied_retry = writer(submission(0, "sdk-edit", cmd))
        check(denied_retry["status"] == -4 and denied_retry["error"] == "permission_denied",
              "Cached receipt bypassed live authorization")
        members.remove(editor)
        room.members.write_bytes(json.dumps(members).encode())
        revoked = writer("export")
        check(revoked["status"] == -4 and revoked["error"] == "access_denied" and not revoked["data"],
              "Revoked SDK peer could export the document")
        check(writer(submission(1, "sdk-edit", cmd))["status"] == -4,
              "Revoked identity was able to use a receipt")
    finally:
        room.members.write_bytes(original)
    restored = writer("pull")
    check(restored["role"] == "edit" and restored["status"] == 1 and room.journal.read_bytes() == journal,
          "Reauthorization changed room history")


def verify_pilot_retries(binary, root, ca):
    contract = root / "retry.docx"
    report = root / "retry.xlsx"
    make_docx(contract, ["甲方采购合同", "期限为30日"])
    make_xlsx(report, [[1, 0]])
    replacement = dict(action="replace_text", find="30日", text="45日")
    amount = dict(action="set_number", sheet=0, row=0, col=0, number="123.45")
    formula = dict(action="set_formula", sheet=0, row=0, col=1, formula="=A1+1")
    for seed, operations in (
            (contract, [(replacement, dict(replacement, find="31日"))]),
            (report, [(amount, dict(amount, number="123.46")), (formula, dict(formula, col=0))])):
        folder = root / seed.stem / seed.suffix[1:]
        folder.mkdir(parents=True)
        room = Room(folder, seed)
        with room.serving(tls=ca.parent), peer(binary, room, ca, "edit") as writer:
            for base, (command_data, _) in enumerate(operations):
                ack = writer(submission(base, f"op-{base}", command_data))
                check(ack["status"] == base + 1, f"Pilot submit failed: {ack['error']}")
            committed = room.journal.read_bytes()
        # The new SDK and server processes must recover receipts from the
        # journal. No in-process cache can satisfy these retries.
        revision = len(operations)
        with room.serving(tls=ca.parent), peer(binary, room, ca, "edit", revision) as writer, \
                peer(binary, room, ca, "owner", revision) as other:
            for base, (command_data, conflict) in enumerate(operations):
                op = f"op-{base}"
                equivalent = dict(reversed(list(command_data.items())))
                equivalent.pop("sheet", None)
                check(other(submission(base, op, command_data))["status"] == -5,
                      "Another actor inherited a stale operation receipt")
                for expected in (base, revision):
                    retry = writer(submission(expected, op, equivalent))
                    check(retry["status"] == revision and retry["error"] == "",
                          f"Rejected exact {seed.suffix} retry at {expected}: {retry['error']}")
                    bad = writer(submission(expected, op, conflict))
                    check(bad["status"] == -8 and bad["error"] == "operation_id_conflict",
                          "Operation ID reused with a different payload")
            check(room.journal.read_bytes() == committed, "Retry changed the authoritative journal")


def exercise(binary: Path, work: Path) -> dict:
    manifest = json.loads(MANIFEST.read_bytes())
    results = {}
    work.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=work) as temporary:
        root = Path(temporary)
        ca = provision_room_identity(root / "identity", "127.0.0.1")
        verify_pilot_retries(binary, root, ca)
        for kind in KINDS:
            source = next(ROOT / f["path"] for f in manifest[kind] if f["valid"])
            folder = root / kind
            folder.mkdir()
            room = Room(folder, source)
            text = f"SDK 协同 <{kind} & 一>"
            cmd = command(kind, text, 0)
            with room.serving(tls=ca.parent), peer(binary, room, ca, "edit") as writer, \
                    peer(binary, room, ca, "view") as viewer:
                before = room.journal.read_bytes()
                if kind == "md":
                    wrong = subprocess.run([binary, kind, room.seed, str(room.port), ACTORS["owner"],
                                            "127.0.0.1", ca], cwd=ROOT, input=b"", capture_output=True,
                                           timeout=20, env={**os.environ, "KOFFICE_ROOM_TOKEN": room.tokens["edit"]})
                    check(wrong.returncode == 1 and json.loads(wrong.stdout)["error"] == "actor_mismatch"
                          and all(s.encode() not in wrong.stdout + wrong.stderr for s in room.issued_tokens),
                          "Room accepted a credential for a different actor")
                refused = writer(submission(0, "bad", dict(cmd, output="arbitrary")))
                check(refused["error"] == "invalid_command" and room.journal.read_bytes() == before,
                      "SDK accepted an unrelated command field")
                ack = writer(submission(0, "sdk-edit", cmd))
                check(ack["status"] == ack["revision"] == 1, f"{kind} submission failed: {ack['error']}")
                committed = room.journal.read_bytes()
                retry = writer(submission(1, "sdk-edit", cmd))
                check(retry["status"] == 1 and room.journal.read_bytes() == committed, "Retry duplicated edit")
                conflict = writer(submission(1, "sdk-edit", command(kind, text + "2", 1)))
                check(conflict["status"] < 0 and conflict["error"] == "operation_id_conflict" and
                      conflict["revision"] == 1, "SDK did not propagate operation ID conflict")
                stale = viewer(submission(0, "old", cmd))
                check(stale["status"] == -5 and stale["revision"] == 1, "Stale client did not resynchronize")
                check(viewer("pull")["status"] == 1, "SDK pull did not converge")
                if kind == "md":
                    verify_live_acl(room, writer, cmd)
                exported = viewer("export")
                check(exported["status"] == 0 and exported["revision"] == 1, "SDK export failed")
                saved = folder / f"sdk.{kind}"
                saved.write_bytes(base64.b64decode(exported["data"], validate=True))
                state, copy = room.client("owner", [SYNC, SAVE], "desktop", ca=ca, fetch=True)
                check(state["room"]["revision"] == 1 and copy.read_bytes() == saved.read_bytes(),
                      f"{kind} SDK and desktop exports disagree")
                reopened = workspace_state(saved)
                persisted(kind, saved, text, cmd, source.read_bytes(),
                          {"rotation": reopened["pdfRotation0"], "slides": reopened["deckSlides"]})
                check(room.journal.read_bytes() == committed, "Read or denial changed committed history")
                results[kind] = {"revision": 1, "export_bytes": saved.stat().st_size}
    return {"formats": results, "pilot_retries": True, "live_downgrade": True, "revoked_export_rejected": True,
            "actor_mismatch_rejected": True, "operation_conflicts_rejected": True}


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: python3 scripts/test_sdk_rooms.py <compiled-room-example>")
    with tempfile.TemporaryDirectory() as temp:
        print(json.dumps(exercise(Path(sys.argv[1]).resolve(), Path(temp))))
