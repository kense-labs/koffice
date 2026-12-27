"""Exercise the actual CLI, MCP and loopback WebSocket commit paths."""
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parents[1]
CLI = Path(os.environ.get("KOFFICE_CLI", ROOT / "target/bin" /
                         ("koffice-cli.exe" if os.name == "nt" else "koffice-cli")))


def deny_file_writes():
    # Only the subprocess is constrained. Its JSON reply goes to a pipe.
    import resource
    signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
    resource.setrlimit(resource.RLIMIT_FSIZE, (0, 0))


class CommitTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name)
        self.store = self.work / "replica.json"
        self.create(self.store, "alice", 1)
        self.change = dict(type="markdown-replace", expectedMarkdown="", markdown="共享内容")
        self.actor = dict(artifactId="trial", actorId="alice", operationId="change",
                          kind="markdown", mode="edit", store=str(self.store))

    def cli(self, *args, error=None, blocked=False):
        proc = subprocess.run([CLI, "collab", *args, "--json"], capture_output=True,
                              text=True, timeout=20, preexec_fn=deny_file_writes if blocked else None)
        self.assertEqual(proc.returncode, 1 if error else 0, proc.stdout + proc.stderr)
        reply = json.loads(proc.stdout)
        self.assertEqual(reply["ok"], not error)
        if error:
            self.assertEqual(reply["error"]["code"], "office.collaboration." + error)
        return reply.get("data")

    def create(self, store, actor, client):
        self.cli("create", store, "--artifact-id", "trial", "--kind", "markdown",
                 "--actor-id", actor, "--operation-id", "init", "--client-id", str(client))

    def mcp(self, name, *, error=None, blocked=False, **data):
        req = dict(jsonrpc="2.0", id=1, method="tools/call",
                   params=dict(name="office_collaboration_" + name, arguments={**self.actor, **data}))
        proc = subprocess.run([CLI, "mcp"], input=json.dumps(req, ensure_ascii=False) + "\n",
                              capture_output=True, text=True, timeout=20, check=True,
                              preexec_fn=deny_file_writes if blocked else None)
        result = json.loads(proc.stdout)["result"]
        body = json.loads(result["content"][0]["text"])
        self.assertEqual(bool(result.get("isError")), bool(error), body)
        if error:
            self.assertEqual(body["code"], "office.collaboration." + error)
        return body

    @unittest.skipUnless(os.name == "posix", "Requires POSIX per-process file size limits")
    def test_cli_and_mcp_do_not_confirm_unsaved_updates(self):
        original = self.store.read_bytes()
        update = self.work / "empty.bin"
        update.write_bytes(b"\x00\x00")
        message = self.work / "sync.bin"
        message.write_bytes(b"\x00\x02\x02\x00\x00")
        for name, args in [
            ("apply", ["--input", update]), ("handle-message", ["--input", message]),
            ("mutate", ["--mutation", json.dumps(self.change)]), ("leave", []), ("checkpoint", []),
        ]:
            with self.subTest(cli=name):
                self.cli(name, self.store, "--actor-id", "alice", "--operation-id", "change", *args,
                         error="save_failed", blocked=True)
                self.assertEqual(self.store.read_bytes(), original)
        for name, data in [("apply", dict(updateBase64="AAA=")), ("mutate", dict(mutation=self.change)),
                           ("checkpoint", dict(leave=True))]:
            with self.subTest(mcp=name):
                self.mcp(name, error="save_failed", blocked=True, **data)
                self.assertEqual(self.store.read_bytes(), original)

    def test_cross_interface_retry_checks_identity_and_payload(self):
        self.cli("mutate", self.store, "--actor-id", "alice", "--operation-id", "change",
                 "--mutation", json.dumps(self.change, ensure_ascii=False))
        expected = self.store.read_bytes()
        replay = self.mcp("mutate", mutation=self.change)
        self.assertTrue(replay["replayed"])
        self.assertEqual(replay["sequence"], 2)
        for override, reason in [
            (dict(mode=None), "invalid_mode"), (dict(mode="owner"), "invalid_mode"),
            (dict(mode="view"), "permission_denied"), (dict(artifactId="wrong"), "document_mismatch"),
            (dict(actorId="bob"), "operation_id_conflict"),
            (dict(mutation=dict(self.change, markdown="other")), "operation_id_conflict"),
        ]:
            with self.subTest(reason=reason):
                self.mcp("mutate", error=reason, **{"mutation": self.change, **override})
                self.assertEqual(self.store.read_bytes(), expected)

    def sync(self, failure=None):
        peer = self.work / "remote.json"
        self.create(peer, "bob", 2)
        for path, name in [(self.store, "alice"), (peer, "bob")]:
            self.cli("mutate", path, "--actor-id", name, "--operation-id", "change",
                     "--mutation", json.dumps(dict(self.change, markdown=name)))
        original = self.store.read_bytes()
        port = self.work / "port"
        server = subprocess.Popen([CLI, "collab", "serve", peer, "--host", "127.0.0.1", "--port", "0",
                                   "--port-file", port, "--auth-token", "local-test", "--json"],
                                  text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        try:
            deadline = time.monotonic() + 10
            while not (port.is_file() and port.read_text().strip()):
                self.assertIsNone(server.poll())
                self.assertLess(time.monotonic(), deadline)
                time.sleep(.025)
            url = "ws://127.0.0.1:" + port.read_text().strip() + "/sync"
            if failure == "remote":
                # Startup loaded a valid store. Publication must now fail.
                peer.rename(self.work / "preserved.json")
                peer.mkdir()
            reason = {"remote": "ws_unconfirmed", "local": "save_failed"}.get(failure)
            self.cli("sync-ws", self.store, "--url", url, "--auth-token", "local-test",
                     blocked=failure == "local", error=reason)
            out, err = server.communicate(timeout=10)
            self.assertEqual(server.returncode, 1 if failure == "remote" else 0, out + err)
            if failure:
                self.assertEqual(self.store.read_bytes(), original)
            else:
                a, b = (json.loads(p.read_bytes()) for p in (self.store, peer))
                self.assertEqual(a["content"], b["content"])
                self.assertIn("alice", a["content"])
                self.assertIn("bob", a["content"])
                self.assertEqual((a["sequence"], b["sequence"]), (3, 3))
        finally:
            if server.poll() is None:
                server.kill()
                server.communicate(timeout=5)

    def test_sync_persists_both_peers(self):
        self.sync()

    def test_sync_rejects_unconfirmed_server_commit(self):
        self.sync("remote")

    @unittest.skipUnless(os.name == "posix", "Requires POSIX per-process file size limits")
    def test_sync_reports_local_write_failure(self):
        self.sync("local")


if __name__ == "__main__":
    unittest.main()
