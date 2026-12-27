"""Exercise POSIX JSONL sessions through real stdin/stdout pipes and durable replicas."""
import base64
import hashlib
import json
import os
from pathlib import Path
import select
import signal
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
CLI = Path(os.environ.get("KOFFICE_CLI", ROOT / "target/bin" /
                         ("koffice-cli.exe" if os.name == "nt" else "koffice-cli")))
ORIGIN = "aster.office.collaboration"


def encoded(obj):
    return json.dumps(obj, ensure_ascii=False).encode() + b"\n"


def message(kind, payload, **fields):
    base = dict(protocol=ORIGIN, version=1, artifactId="doc", artifactKind="markdown",
                namespace="aster.office", senderClientId=42, type=kind, payloadBase64=payload)
    return dict(type="receive", message=base, **fields)


@unittest.skipUnless(os.name == "posix", "POSIX polling on standard input")
class SessionTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name)
        self.store = self.work / "本地 replica"
        self.create(self.store, 7)

    def cli(self, *args):
        proc = subprocess.run([CLI, "collab", *args, "--json"], capture_output=True, timeout=15)
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        return json.loads(proc.stdout)["data"]

    def create(self, path, client, mode="edit", kind="markdown"):
        self.cli("create", path, "--actor-id", "alice", "--operation-id", "init", "--artifact-id", "doc",
                 "--kind", kind, "--client-id", str(client), "--mode", mode)

    def insert(self, path, text):
        self.cli("mutate", path, "--actor-id", "alice", "--operation-id", "insert",
                 "--mutation", json.dumps(dict(type="markdown-replace", expectedMarkdown="", markdown=text)))

    def stream(self, *args, path=None, poll=50, timeout=10000):
        proc = subprocess.Popen([CLI, "collab", "session", path or self.store, "--poll-ms", str(poll),
                                 "--timeout-ms", str(timeout), "--json", *args],
                                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0)

        def cleanup():
            if proc.poll() is None:
                proc.kill()
            proc.wait(timeout=5)
            for stream in [proc.stdin, proc.stdout, proc.stderr]:
                stream.close()

        self.addCleanup(cleanup)
        ready = self.record(proc, "ready")
        initial = self.record(proc, "outbound")
        self.assertEqual((initial["reason"], initial["message"]["type"]), ("initial-connect", "sync-step-1"))
        self.assertEqual(initial["message"]["senderClientId"], ready["clientId"])
        return proc, ready

    def record(self, proc, expected):
        self.assertTrue(select.select([proc.stdout], [], [], 6)[0], f"no {expected} record")
        line = proc.stdout.readline()
        if not line:
            self.fail(f"unexpected session exit {proc.wait(timeout=2)}: {proc.stderr.read()!r}")
        result = json.loads(line)
        self.assertEqual((result.get("schemaVersion"), result.get("type")), (1, expected), result)
        return result

    def finish(self, proc, reason):
        final = self.record(proc, "complete")
        self.assertEqual(final["reason"], reason)
        self.assertEqual(proc.wait(timeout=4), 0)
        self.assertEqual((proc.stdout.read(), proc.stderr.read()), (b"", b""))
        return final

    def fail_record(self, proc, record, code):
        proc.stdin.write(encoded(record))
        err = self.record(proc, "error")
        self.assertEqual(err["error"]["code"], "office.collaboration." + code)
        self.assertEqual(proc.wait(timeout=4), 1)
        self.assertEqual((proc.stdout.read(), proc.stderr.read()), (b"", b""))

    def test_poll_while_record_is_partial_and_reconnect(self):
        proc, ready = self.stream()
        self.assertFalse(ready["presenceEnabled"])
        self.assertEqual(ready["replicaClientId"], 7)
        proc.stdin.write(b'{"type":"recon')
        self.insert(self.store, "共享 🌏")
        update = self.record(proc, "outbound")
        self.assertEqual(update["reason"], "durable-update")
        self.assertEqual(update["message"]["origin"]["operationId"], "insert")
        payload = self.work / "update.bin"
        payload.write_bytes(base64.b64decode(update["message"]["payloadBase64"]))
        other = self.work / "peer"
        self.create(other, 8)
        self.cli("apply", other, "--actor-id", "bob", "--operation-id", "copy", "--input", payload)
        self.assertEqual(self.cli("read", other)["content"], "共享 🌏")
        proc.stdin.write(b'nect"}\r\n' + encoded(message("sync-step-1", "AA==")) + encoded({"type": "close"}))
        self.assertEqual(self.record(proc, "outbound")["reason"], "reconnect")
        self.assertFalse(self.record(proc, "received")["ignored"])
        reply = self.record(proc, "outbound")
        self.assertEqual(reply["message"]["type"], "sync-step-2")
        self.assertEqual(reply["message"]["payloadBase64"], self.cli("diff", self.store)["updateBase64"])
        self.assertEqual(self.finish(proc, "host-close")["cursorSequence"], ready["startingSequence"] + 1)

    def test_remote_update_is_persisted_once_and_not_echoed(self):
        other = self.work / "other"
        self.create(other, 42)
        self.insert(other, "remote")
        update = self.cli("diff", other)["updateBase64"]
        proc, ready = self.stream()
        req = message("update", update, operationId="delivery", ifStateVectorBase64="AA==")
        req["message"]["origin"] = dict(protocol=ORIGIN, kind="editor", actorId="remote", operationId="browser")
        proc.stdin.write(encoded(req))
        first = self.record(proc, "received")
        self.assertEqual((first["duplicate"], first["stateChanged"]), (False, True))
        self.assertEqual(self.cli("read", self.store)["content"], "remote")
        saved = self.store.read_bytes()
        proc.stdin.write(encoded(req))
        self.assertTrue(self.record(proc, "received")["duplicate"])
        req["message"]["senderClientId"] = ready["clientId"]
        proc.stdin.write(encoded(req))
        self.assertTrue(self.record(proc, "received")["ignored"])
        proc.stdin.write(encoded(dict(type="close")))
        self.finish(proc, "host-close")
        self.assertEqual(self.store.read_bytes(), saved)

    def test_poll_replays_each_retained_edit_including_a_pure_deletion(self):
        self.insert(self.store, "seed")
        listener, ready = self.stream(poll=10000, timeout=20000)
        receipts = []
        for op, before, new in [("one", "seed", "甲🌟"), ("two", "甲🌟", ""), ("three", "", "done")]:
            receipts.append(self.cli("mutate", self.store, "--actor-id", "alice", "--operation-id", op,
                                     "--mutation", json.dumps(dict(type="markdown-replace",
                                                                   expectedMarkdown=before, markdown=new))))
        self.assertEqual(receipts[0]["stateVectorSha256"], receipts[1]["stateVectorSha256"])
        listener.stdin.write(encoded(dict(type="close")))
        for receipt in receipts:
            delivery = self.record(listener, "outbound")
            outgoing = delivery["message"]
            self.assertEqual((delivery["reason"], outgoing["type"], outgoing["senderClientId"]),
                             ("durable-update", "update", ready["clientId"]))
            self.assertEqual(outgoing["origin"], dict(protocol=ORIGIN, kind="agent", actorId="alice",
                                                      operationId=receipt["operationId"]))
            delta = base64.b64decode(outgoing["payloadBase64"], validate=True)
            self.assertEqual(hashlib.sha256(delta).hexdigest(), receipt["updateSha256"])
        self.finish(listener, "host-close")

    def test_import_origin_does_not_invent_an_author_or_operation(self):
        self.insert(self.store, "seed")
        other = self.work / "incoming"
        seed = self.work / "seed.bin"
        self.cli("diff", self.store, "--output", seed)
        self.cli("join", other, "--actor-id", "peer", "--operation-id", "join", "--artifact-id", "doc",
                 "--kind", "markdown", "--client-id", "42", "--mode", "edit", "--input", seed)
        self.cli("mutate", other, "--actor-id", "peer", "--operation-id", "edit", "--mutation",
                 json.dumps(dict(type="markdown-replace", expectedMarkdown="seed", markdown="changed")))
        update = self.cli("diff", other)["updateBase64"]
        listener, _ = self.stream(poll=10000, timeout=20000)
        proc, _ = self.stream()
        origin = dict(protocol=ORIGIN, kind="import")
        inbound = message("update", update, operationId="relay")
        inbound["message"]["origin"] = origin
        proc.stdin.write(encoded(inbound))
        self.assertTrue(self.record(proc, "received")["stateChanged"])
        proc.stdin.write(encoded(dict(type="close")))
        self.finish(proc, "host-close")
        listener.stdin.write(encoded(dict(type="close")))
        outgoing = self.record(listener, "outbound")["message"]
        self.assertEqual((outgoing["origin"], outgoing["payloadBase64"]), (origin, update))
        self.finish(listener, "host-close")

    def test_multi_write_is_a_compacted_sync_without_fabricated_origin(self):
        proc, _ = self.stream(poll=10000, timeout=20000)
        self.insert(self.store, "one")
        self.cli("checkpoint", self.store, "--actor-id", "alice", "--operation-id", "checkpoint")
        proc.stdin.write(encoded(dict(type="close")))
        for kind in ("update", "sync-step-1"):
            out = self.record(proc, "outbound")
            self.assertEqual((out["reason"], out["message"]["type"]), ("history-compacted", kind))
            self.assertNotIn("origin", out["message"])
        self.finish(proc, "host-close")

    def test_read_only_and_bad_inputs_never_write(self):
        readonly = self.work / "view"
        self.create(readonly, 3, "view")
        valid = message("sync-step-2", "AAA=", operationId="delivery")
        foreign = message("update", "AAA=", operationId="delivery")
        foreign["message"]["artifactId"] = "other"
        for path, extra, request, error in [
            (readonly, [], valid, "permission_denied"),
            (self.store, ["--mode", "view"], valid, "permission_denied"),
            (self.store, [], dict(type="receive"), "session_input_invalid"),
            (self.store, [], message("update", "AAA="), "sync_identity_required"),
            (self.store, [], message("update", "AQ==", operationId="a"), "transport_message_invalid"),
            (self.store, [], message("update", "AAA=", operationId="a", ifStateVectorBase64="AQEB"), "state_vector_drift"),
            (self.store, [], foreign, "transport_identity_mismatch"),
            (self.store, [], dict(type="set-presence", activity="idle"), "presence_unavailable"),
            (self.store, ["--actor-name", "Alice"], dict(type="peer-left", senderClientId=0), "presence_message_invalid"),
        ]:
            with self.subTest(error=error):
                original = path.read_bytes()
                proc, ready = self.stream(*extra, path=path)
                if ready["presenceEnabled"]:
                    self.record(proc, "outbound-awareness")
                self.fail_record(proc, request, error)
                self.assertEqual(path.read_bytes(), original)

    def test_ephemeral_presence_exchange_ordering_and_disconnect(self):
        original = self.store.read_bytes()
        one, ready = self.stream("--actor-name", "A", "--actor-color", "#aabbcc",
                                 "--actor-avatar-url", "https://example.invalid/a")
        two, other = self.stream("--actor-name", "B")
        self.assertNotEqual(ready["clientId"], ready["replicaClientId"])
        self.assertNotEqual(ready["clientId"], other["clientId"])
        self.record(one, "outbound-awareness")
        peer = self.record(two, "outbound-awareness")["message"]
        local = dict(type="set-presence", activity="idle", location=dict(kind="markdown", anchor=2, head=8, surface="source"))
        one.stdin.write(encoded(local))
        updated = self.record(one, "outbound-awareness")
        self.assertEqual(updated["reason"], "local-presence")
        person = self.record(one, "presence")["snapshot"]["participants"][0]
        self.assertEqual((person["actor"]["name"], person["activity"], person["location"]["head"]), ("A", "idle", 8))
        remote = dict(type="receive-awareness", message=peer)
        one.stdin.write(encoded(remote) + encoded(remote))
        snapshot = self.record(one, "presence")
        self.assertTrue(snapshot["changed"])
        participants = snapshot["snapshot"]["participants"]
        self.assertEqual([p["clientId"] for p in participants], sorted([ready["clientId"], other["clientId"]]))
        self.assertFalse(self.record(one, "presence")["changed"])
        one.stdin.write(encoded(dict(type="peer-left", senderClientId=other["clientId"])))
        self.assertEqual(len(self.record(one, "presence")["snapshot"]["participants"]), 1)
        one.stdin.write(encoded(dict(type="reconnect")))
        self.assertEqual(self.record(one, "outbound")["reason"], "reconnect")
        self.assertEqual(self.record(one, "outbound-awareness")["reason"], "reconnect")
        for proc in [one, two]:
            proc.stdin.write(encoded(dict(type="close")))
            tombstone = self.record(proc, "outbound-awareness")
            self.assertEqual(tombstone["reason"], "disconnect")
            self.assertTrue(base64.b64decode(tombstone["message"]["payloadBase64"]).endswith(b"\x04null"))
            self.finish(proc, "host-close")
        self.assertEqual(original, self.store.read_bytes())

    def test_invalid_binary_updates_cannot_replace_the_replica(self):
        original = self.store.read_bytes()
        for raw in [b"\x01\x01\x01\x00\x04\x01\x01t\x01\xff\x00",  # invalid UTF-8
                    b"\x01\x01\x01\x00\x04\x01A" + b"r" * 65 + b"\x01a\0",  # truncated root
                    b"\x01\x01\x01\x05\x04\x01\x01t\x01x\x00",  # missing prefix
                    b"\x01\x01\x01\x00\x04\x01\x01t\x00\x00"]:  # empty string item
            proc, _ = self.stream()
            self.fail_record(proc, message("update", base64.b64encode(raw).decode(), operationId="op"),
                             "transport_message_invalid")
            self.assertEqual(self.store.read_bytes(), original)

    def test_presence_locations_are_scoped_to_the_artifact(self):
        cells = [dict(startRow=1, startColumn=2, endRow=2, endColumn=4)]
        for location in [dict(kind="document", anchor=0, head=2),
                         dict(kind="presentation", slideId="s", elementIds=["a", "b"]),
                         dict(kind="pdf", pageIndex=0, annotationId="note"),
                         dict(kind="spreadsheet", sheetId="s", ranges=cells, activeCell=dict(row=1, column=3))]:
            kind = location["kind"]
            path = self.work / kind
            self.create(path, 1, kind=kind)
            saved = path.read_bytes()
            proc, _ = self.stream("--actor-name", "Alice", path=path)
            self.record(proc, "outbound-awareness")
            proc.stdin.write(encoded(dict(type="set-presence", activity="away", location=location)))
            self.record(proc, "outbound-awareness")
            self.assertEqual(self.record(proc, "presence")["snapshot"]["participants"][0]["location"], location)
            self.fail_record(proc, dict(type="set-presence", activity="active",
                                        location=dict(kind="markdown", anchor=1, head=2)), "presence_invalid")
            self.assertEqual(path.read_bytes(), saved)

    def test_timeout_eof_and_signal(self):
        proc, _ = self.stream(timeout=200)
        proc.stdin.write(b'{"type":')
        self.finish(proc, "timeout")
        proc, _ = self.stream()
        proc.stdin.write(b'{"type":"reconnect"}')
        proc.stdin.close()
        self.assertEqual(self.record(proc, "outbound")["reason"], "reconnect")
        self.finish(proc, "stdin-eof")
        proc, _ = self.stream()
        proc.send_signal(signal.SIGTERM)
        self.finish(proc, "signal")

    def test_legacy_snapshot_and_invalid_flags(self):
        self.assertEqual(self.cli("session", self.store)["action"], "session")
        for args in (["--poll-ms", "49"], ["--timeout-ms", "0"], ["--actor-color", "#fff"]):
            proc = subprocess.run([CLI, "collab", "session", self.store, *args, "--json"],
                                  capture_output=True, timeout=5)
            self.assertEqual(proc.returncode, 1)
            self.assertEqual(json.loads(proc.stdout)["error"]["code"], "office.collaboration.usage")
        proc = subprocess.run([CLI, "collab", "session", self.store, "--poll-ms", "50"],
                              capture_output=True, timeout=5)
        self.assertEqual(proc.returncode, 1)


if __name__ == "__main__":
    unittest.main()
