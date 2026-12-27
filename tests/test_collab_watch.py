"""Validate replica identity and observe local snapshot changes through real processes."""
import base64
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
CLI = Path(os.environ.get("KOFFICE_CLI", ROOT / "target/bin" /
                         ("koffice-cli.exe" if os.name == "nt" else "koffice-cli")))


class ReplicaWatchTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.work = Path(folder.name)
        self.store = self.work / "协作 replica.json"
        self.identity = ["--artifact-id", "trial", "--kind", "markdown",
                         "--actor-id", "alice", "--operation-id", "init", "--client-id", "7"]

    def cli(self, *args, error=None, stream=False):
        proc = subprocess.run([CLI, "collab", *args, "--json"], capture_output=True,
                              encoding="utf-8", timeout=12)
        self.assertEqual(proc.returncode, int(bool(error)), proc.stdout + proc.stderr)
        if stream:
            return [json.loads(line) for line in proc.stdout.splitlines()]
        reply = json.loads(proc.stdout)
        self.assertEqual(reply["ok"], not error)
        if error:
            self.assertEqual(reply["error"]["code"], "office.collaboration." + error)
        return reply.get("data")

    def insert(self, value, error=None):
        return self.cli("mutate", self.store, "--actor-id", "alice", "--operation-id", "op",
                        "--mutation", json.dumps(dict(type="markdown-replace", expectedMarkdown="",
                                                      markdown=value)), error=error)

    def test_identity_survives_join_and_keeps_namespaces_separate(self):
        ns = "team.docs_" + "x" * 31
        created = self.cli("create", self.store, *self.identity, "--namespace", ns, "--actor-kind", "human")
        manifest = created["replica"]["manifest"]
        self.assertEqual((manifest["actorKind"], manifest["actorId"], manifest["namespace"]), ("human", "alice", ns))
        self.insert("only here")
        self.assertEqual(self.cli("inspect", self.store)["replica"]["manifest"], manifest)
        raw = self.work / "snapshot.bin"
        self.cli("diff", self.store, "--output", raw)
        self.assertIn((ns + ".bootstrap.initializers").encode(), raw.read_bytes())
        self.assertIn((ns + ".markdown.source").encode(), raw.read_bytes())
        for i, (options, text) in enumerate([(["--namespace", ns], "only here"),
                                              (["--namespace", "another"], ""), ([], "")]):
            replica = self.work / f"joined{i}"
            self.cli("join", replica, *self.identity, "--actor-kind", "system", "--input", raw, *options)
            inspected = self.cli("inspect", replica)["replica"]["manifest"]
            self.assertEqual(inspected["actorKind"], "system")
            self.assertEqual(self.cli("read", replica)["content"], text)

    def test_old_agent_store_can_be_reopened_without_permission_changes(self):
        self.cli("create", self.store, *self.identity, "--mode", "view")
        old = json.loads(self.store.read_bytes())
        old.pop("actorKind", None)
        self.store.write_text(json.dumps(old), encoding="utf-8")
        original = self.store.read_bytes()
        info = self.cli("inspect", self.store)["replica"]["manifest"]
        self.assertEqual((info["actorKind"], info["namespace"], info["mode"]), ("agent", "aster.office", "view"))
        self.insert("refused", error="permission_denied")
        self.assertEqual(self.store.read_bytes(), original)
        old["actorKind"] = "system"
        self.store.write_text(json.dumps(old), encoding="utf-8")
        self.insert("still refused", error="permission_denied")

    def test_invalid_identity_rejected_before_create(self):
        for ns in (".team", "team.", "te am", "团队", "n" * 42):
            self.cli("create", self.store, *self.identity, "--namespace", ns, error="namespace_invalid")
            self.assertFalse(self.store.exists())
        self.cli("create", self.store, *self.identity, "--actor-kind", "owner", error="usage")
        self.assertFalse(self.store.exists())

    def test_mcp_identity_round_trip(self):
        args = dict(store=str(self.store), artifactId="trial", actorId="alice", kind="markdown",
                    operationId="init", namespace="team-1", actorKind="human")
        request = dict(jsonrpc="2.0", id=1, method="tools/call",
                       params=dict(name="office_collaboration_create", arguments=args))
        proc = subprocess.run([CLI, "mcp"], input=json.dumps(request) + "\n", capture_output=True,
                              encoding="utf-8", timeout=12, check=True)
        result = json.loads(proc.stdout)["result"]
        self.assertFalse(result.get("isError"), result)
        manifest = json.loads(result["content"][0]["text"])["replica"]["manifest"]
        self.assertEqual(self.cli("inspect", self.store)["replica"]["manifest"], manifest)
        self.assertEqual((manifest["actorKind"], manifest["namespace"]), ("human", "team-1"))

    def test_watch_snapshot_reset_payload_and_legacy_listing(self):
        self.cli("create", self.store, *self.identity)
        self.insert("snapshot")
        original = self.store.read_bytes()
        legacy = self.cli("watch", self.store, "--after-sequence", "1")
        self.assertEqual([ev["operationId"] for ev in legacy["events"]], ["op"])
        ready, reset, done = self.cli("watch", self.store, "--after-sequence", "0", "--max-events", "1",
                                      "--timeout-ms", "2000", "--include-updates", stream=True)
        self.assertEqual((ready["type"], ready["startingSequence"], ready["currentSequence"]), ("ready", 0, 2))
        self.assertEqual((reset["type"], reset["reason"]), ("reset", "history-compacted"))
        self.assertEqual(reset["updateBase64"], self.cli("diff", self.store)["updateBase64"])
        binary = base64.b64decode(reset["updateBase64"])
        self.assertEqual((reset["updateBytes"], reset["updateSha256"]), (len(binary), hashlib.sha256(binary).hexdigest()))
        self.assertEqual((done["type"], done["reason"], done["eventCount"]), ("complete", "max-events", 1))
        self.assertEqual(original, self.store.read_bytes())

    def test_watch_follows_an_independent_writer_and_flushes_ready(self):
        self.cli("create", self.store, *self.identity, "--actor-kind", "human")
        output = self.work / "stream.jsonl"
        with output.open("wb") as destination:
            with subprocess.Popen([CLI, "collab", "watch", self.store, "--poll-ms", "50", "--max-events", "1",
                                   "--timeout-ms", "6000", "--json"], stdout=destination, stderr=subprocess.PIPE) as proc:
                try:
                    deadline = time.monotonic() + 4
                    while b"\n" not in output.read_bytes() and proc.poll() is None and time.monotonic() < deadline:
                        time.sleep(.02)
                    self.assertEqual(json.loads(output.read_bytes())["type"], "ready")
                    self.insert("new content")
                    _, stderr = proc.communicate(timeout=8)
                    self.assertEqual(proc.returncode, 0, stderr)
                finally:
                    if proc.poll() is None:
                        proc.kill()
        ready, reset, done = [json.loads(line) for line in output.read_bytes().splitlines()]
        self.assertEqual((ready["actorKind"], ready["startingSequence"], ready["pollMs"]), ("human", 1, 50))
        self.assertEqual((reset["requestedAfterSequence"], reset["sequence"]), (1, 2))
        self.assertNotIn("updateBase64", reset)
        self.assertEqual((done["reason"], done["cursorSequence"]), ("max-events", 2))

    def test_watch_cursor_checks_apply_to_summary_and_stream(self):
        self.cli("create", self.store, *self.identity)
        before = self.store.read_bytes()
        self.assertEqual(self.cli("watch", self.store)["events"][0]["operationId"], "init")
        self.assertEqual(self.cli("watch", self.store, "--after-sequence", "+1")["events"], [])
        for extra in ((), ("--timeout-ms", "50")):
            for value in ("", "a", "1.5"):
                with self.subTest(extra=extra, syntax=value):
                    run = subprocess.run([CLI, "collab", "watch", self.store, "--after-sequence", value,
                                          *extra, "--json"], capture_output=True, timeout=12)
                    self.assertEqual(run.returncode, 1)
                    self.assertEqual(json.loads(run.stdout)["error"]["code"], "use.cli.invalid_usage")
            for value, code in (("-1", "usage"), ("-0", "usage"), ("2", "sequence_ahead")):
                with self.subTest(extra=extra, cursor=value):
                    self.cli("watch", self.store, "--after-sequence", value, *extra, error=code)
        self.assertEqual(self.store.read_bytes(), before)

    def test_watch_timeout_and_bounds(self):
        self.cli("create", self.store, *self.identity)
        ready, done = self.cli("watch", self.store, "--poll-ms", "10000", "--timeout-ms", "30", stream=True)
        self.assertIsNone(ready["maxEvents"])
        self.assertEqual((done["reason"], done["eventCount"]), ("timeout", 0))
        for flag, invalid in [("--poll-ms", [49, 10001]), ("--timeout-ms", [0, 86400001]),
                              ("--max-events", [0, 100001])]:
            for value in invalid:
                self.cli("watch", self.store, flag, str(value), error="usage")
        self.cli("watch", self.store, "--after-sequence", "2", "--timeout-ms", "50", error="sequence_ahead")

    def edit(self, before, after, operation):
        return self.cli("mutate", self.store, "--actor-id", "alice", "--operation-id", operation,
                        "--mutation", json.dumps(dict(type="markdown-replace", expectedMarkdown=before,
                                                      markdown=after), ensure_ascii=False))

    def test_old_snapshot_without_history_resets_then_records_local_updates(self):
        self.cli("create", self.store, *self.identity)
        self.insert("one")
        second = self.edit("one", "two", "second")
        data = json.loads(self.store.read_bytes())
        self.assertEqual(len(data.pop("watchUpdates")), 1)
        self.store.write_bytes(json.dumps(data, ensure_ascii=False).encode("utf-8"))
        original = self.store.read_bytes()
        ready, reset, done = self.cli("watch", self.store, "--after-sequence", "2", "--max-events", "1",
                                      "--timeout-ms", "500", stream=True)
        self.assertEqual((ready["checkpointSequence"], reset["type"], done["cursorSequence"]), (3, "reset", 3))
        self.assertEqual(self.store.read_bytes(), original)
        third = self.edit("two", "三🌟", '第三"次\\')
        ready, event, done = self.cli("watch", self.store, "--after-sequence", "3", "--max-events", "1",
                                      "--timeout-ms", "500", stream=True)
        self.assertEqual((ready["checkpointSequence"], event["type"], done["cursorSequence"]), (3, "update", 4))
        self.assertEqual(event["operationId"], '第三"次\\')
        self.assertEqual(event["beforeStateVectorSha256"], second["stateVectorSha256"])
        self.assertEqual(event["afterStateVectorSha256"], third["stateVectorSha256"])
        self.assertNotIn("updateBase64", event)

    def test_damaged_history_cannot_emit_events_or_consume_a_write(self):
        self.cli("create", self.store, *self.identity)
        self.insert("one")
        self.edit("one", "two", "second")
        self.edit("two", "three", "third")
        original = json.loads(self.store.read_bytes())
        history = original["watchUpdates"]
        corruptions = [
            {}, [], history[:1], history[::-1], history * 129,
            [history[0], dict(history[1], receiptIndex=history[0]["receiptIndex"])],
            [history[0], dict(history[1], payloadSha256="z" * 64)],
            [history[0], dict(history[1], beforeStateVectorSha256="0" * 64)],
            [history[0], dict(history[1], afterStateVectorSha256="0" * 64)],
            [history[0], dict(history[1], updateBase64=history[0]["updateBase64"])],
            [history[0], dict(history[1], updateBase64="!")],
        ]
        for index, corrupted in enumerate(corruptions):
            with self.subTest(index=index):
                raw = json.dumps(dict(original, watchUpdates=corrupted)).encode("utf-8")
                self.store.write_bytes(raw)
                self.cli("watch", self.store, "--after-sequence", "2", "--max-events", "1",
                         "--timeout-ms", "250", error="store_not_found")
                self.cli("checkpoint", self.store, "--actor-id", "alice", "--operation-id", "cp",
                         error="store_not_found")
                self.assertEqual(self.store.read_bytes(), raw)

    @unittest.skipUnless(os.name == "posix", "SIGTERM semantics")
    def test_interrupted_watch_reports_last_delivered_cursor(self):
        self.cli("create", self.store, *self.identity)
        self.insert("one")
        self.edit("one", "two", "second")
        output = self.work / "interrupted.jsonl"
        with output.open("wb") as destination:
            with subprocess.Popen([CLI, "collab", "watch", self.store, "--after-sequence", "2", "--poll-ms", "10000",
                                   "--timeout-ms", "12000", "--json"], stdout=destination, stderr=subprocess.PIPE) as proc:
                try:
                    deadline = time.monotonic() + 5
                    while output.read_bytes().count(b"\n") < 2 and proc.poll() is None and time.monotonic() < deadline:
                        time.sleep(0.02)
                    self.assertEqual(output.read_bytes().count(b"\n"), 2)
                    proc.terminate()
                    _, stderr = proc.communicate(timeout=4)
                    self.assertEqual(proc.returncode, 0, stderr)
                finally:
                    if proc.poll() is None:
                        proc.kill()
        ready, event, done = [json.loads(line) for line in output.read_bytes().splitlines()]
        self.assertEqual((ready["type"], event["type"], done["type"]), ("ready", "update", "complete"))
        self.assertEqual((done["reason"], done["eventCount"], done["cursorSequence"], done["currentSequence"]),
                         ("signal", 1, event["sequence"], 3))


if __name__ == "__main__":
    unittest.main()
