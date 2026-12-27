"""Drive Yjs v1 vector exchange through the offline KOffice CLI and MCP server."""
import base64
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
CLI = Path(os.environ.get("KOFFICE_CLI", ROOT / "target/bin" /
                         ("koffice-cli.exe" if os.name == "nt" else "koffice-cli")))


def replace(before, after):
    return json.dumps(dict(type="markdown-replace", expectedMarkdown=before, markdown=after))


class VectorTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.work = Path(folder.name)
        self.source = self.work / "source.json"
        self.peer = self.work / "peer.json"
        self.empty = self.work / "空 向量.bin"
        self.empty.write_bytes(b"\0")
        self.create(self.source, 1)

    def cli(self, *args, error=None):
        proc = subprocess.run([CLI, "collab", *args, "--json"], capture_output=True,
                              encoding="utf-8", timeout=20)
        self.assertEqual(proc.returncode, int(bool(error)), proc.stdout + proc.stderr)
        reply = json.loads(proc.stdout)
        self.assertEqual(reply["ok"], not error, reply)
        if error:
            self.assertEqual(reply["error"]["code"], "office.collaboration." + error)
        return reply.get("data")

    def mcp_diff(self, error=None, **args):
        request = dict(jsonrpc="2.0", id=1, method="tools/call", params=dict(
            name="office_collaboration_diff", arguments=dict(store=str(self.source), **args)))
        proc = subprocess.run([CLI, "mcp"], input=json.dumps(request) + "\n",
                              capture_output=True, encoding="utf-8", timeout=20, check=True)
        result = json.loads(proc.stdout)["result"]
        body = json.loads(result["content"][0]["text"])
        self.assertEqual(bool(result.get("isError")), bool(error), body)
        if error:
            self.assertEqual(body["code"], "office.collaboration." + error)
        return body

    def create(self, store, client):
        self.cli("create", store, "--kind", "markdown", "--artifact-id", "trial",
                 "--actor-id", "alice", "--operation-id", "init", "--client-id", str(client))

    def write(self, command, store, operation, *args, **kwargs):
        return self.cli(command, store, "--actor-id", "alice", "--operation-id", operation, *args, **kwargs)

    def test_partial_utf16_clock_round_trip_through_cli_mcp_and_sync(self):
        # Two snapshots of one client before and after a merged Y.Text insertion.
        self.create(self.peer, 1)
        prefix = "初🌏"
        text = prefix + "追加"
        self.write("mutate", self.source, "long", "--mutation", replace("", text))
        prior = self.write("mutate", self.peer, "short", "--mutation", replace("", prefix))
        vector = prior["stateVectorBase64"]
        raw = self.work / "peer.sv"
        clocks = base64.b64decode(vector)
        raw.write_bytes(clocks)
        self.assertEqual(len(clocks), 3)
        split_emoji = base64.b64encode(clocks[:2] + bytes([clocks[2] - 1])).decode()
        self.cli("diff", self.source, "--state-vector", split_emoji, error="state_vector_invalid")
        self.mcp_diff(stateVectorBase64=split_emoji, error="state_vector_invalid")
        original = self.source.read_bytes()
        full = self.cli("diff", self.source)
        self.assertEqual(full, self.mcp_diff())
        self.assertEqual(full, self.cli("diff", self.source, "--state-vector-input", self.empty))
        inline = self.cli("diff", self.source, "--state-vector", vector)
        self.assertEqual(inline, self.mcp_diff(stateVectorBase64=vector))
        delta = base64.b64decode(inline["updateBase64"], validate=True)
        self.assertEqual(inline["updateBytes"], len(delta))
        self.assertEqual(inline["updateSha256"], hashlib.sha256(delta).hexdigest())
        self.assertLess(len(delta), full["updateBytes"])
        self.assertNotIn(prefix.encode(), delta)
        self.assertIn("追加".encode(), delta)
        dest = self.work / "差异 update.bin"
        saved = self.cli("diff", self.source, "--state-vector-input", raw, "--output", dest)
        self.assertEqual(saved, dict(inline, output=str(dest), updateBase64=None))
        self.assertEqual(dest.read_bytes(), delta)
        step1 = self.work / "step1.bin"
        self.cli("sync-step1", self.peer, "--output", step1)
        response = self.cli("handle-message", self.source, "--input", step1)
        self.assertEqual(base64.b64decode(response["responseBase64"]), bytes([0, 1, len(delta)]) + delta)
        self.assertEqual(original, self.source.read_bytes())
        self.write("apply", self.peer, "sync", "--input", dest, "--if-state-vector-input", raw)
        synced = self.cli("read", self.peer)
        self.assertEqual(synced["content"], text)
        self.assertEqual(synced["stateVectorBase64"], full["stateVectorBase64"])
        current = self.cli("diff", self.source, "--state-vector", synced["stateVectorBase64"])
        self.assertEqual(base64.b64decode(current["updateBase64"]), b"\0\0")

    def test_deletions_are_sent_even_when_clocks_match(self):
        self.create(self.peer, 2)
        before = self.write("mutate", self.source, "add", "--mutation", replace("", "gone"))
        full = self.work / "full.bin"
        self.cli("diff", self.source, "--output", full)
        self.write("apply", self.peer, "initial", "--input", full)
        after = self.write("mutate", self.source, "delete", "--mutation", replace("gone", ""))
        self.assertEqual(before["stateVectorBase64"], after["stateVectorBase64"])
        delta = self.work / "delete.bin"
        self.cli("diff", self.source, "--state-vector", before["stateVectorBase64"], "--output", delta)
        self.assertNotEqual(delta.read_bytes(), b"\0\0")
        self.assertNotIn(b"gone", delta.read_bytes())
        self.write("apply", self.peer, "delete", "--input", delta)
        self.assertEqual(self.cli("read", self.peer)["content"], "")

    def test_every_guarded_write_rejects_stale_vectors_before_persisting(self):
        change = ["--mutation", replace("", "ok"), "--if-state-vector-input", self.empty]
        state = self.write("mutate", self.source, "write", *change)
        current = self.work / "current.sv"
        current.write_bytes(base64.b64decode(state["stateVectorBase64"]))
        original = self.source.read_bytes()
        self.assertTrue(self.write("mutate", self.source, "write", *change)["replayed"])
        self.assertEqual(self.source.read_bytes(), original)
        update = self.work / "update.bin"
        update.write_bytes(b"\0\0")
        message = self.work / "message.bin"
        self.cli("encode-update", "--input", update, "--output", message)
        for name, args in [("checkpoint", []), ("apply", ["--input", update]),
                           ("handle-message", ["--input", message]),
                           ("mutate", ["--mutation", replace("ok", "new")]), ("leave", [])]:
            with self.subTest(name=name):
                original = self.source.read_bytes()
                for flags, code in [
                    (["--if-state-vector-input", self.empty], "state_vector_drift"),
                    (["--if-state-vector", "AA=="], "state_vector_drift"),
                    (["--if-state-vector-input", current, "--if-state-vector", "AA=="], "usage"),
                ]:
                    self.write(name, self.source, name, *args, *flags, error=code)
                    self.assertEqual(self.source.read_bytes(), original)
                self.write(name, self.source, name, *args, "--if-state-vector-input", current)
                self.assertNotEqual(self.source.read_bytes(), original)
                state = self.cli("read", self.source)
                current.write_bytes(base64.b64decode(state["stateVectorBase64"]))

    def test_guard_accepts_reordered_clocks_without_merging_duplicate_clients(self):
        original = self.source.read_bytes()
        self.write("leave", self.source, "zero", "--if-state-vector", "AQEA", error="state_vector_drift")
        self.assertEqual(self.source.read_bytes(), original)
        self.create(self.peer, 2)
        for store in (self.source, self.peer):
            self.write("mutate", store, "insert", "--mutation", replace("", "a"))
        update = self.work / "peer.bin"
        self.cli("diff", self.peer, "--output", update)
        state = self.write("apply", self.source, "mix", "--input", update)
        # Two clients, both IDs and clocks fit in one lib0 byte.
        current = base64.b64decode(state["stateVectorBase64"])
        self.assertEqual((current[0], len(current)), (2, 5))
        vector = self.work / "expected.sv"
        vector.write_bytes(current[:1] + current[3:] + current[1:3])
        self.write("checkpoint", self.source, "commit", "--if-state-vector-input", vector)
        original = self.source.read_bytes()
        vector.write_bytes(bytes([3]) + current[1:] + bytes([current[1], current[2] - 1]))
        self.write("leave", self.source, "duplicate", "--if-state-vector-input", vector,
                   error="state_vector_invalid")
        self.assertEqual(self.source.read_bytes(), original)

    def test_malformed_vectors_and_output_collisions_do_not_write(self):
        original = self.source.read_bytes()
        dest = self.work / "output.bin"
        for encoded, error in [("%%%!", "usage"), ("AB==", "usage"), ("AQ==", "state_vector_invalid"),
                               ("AAA=", "state_vector_invalid")]:
            self.cli("diff", self.source, "--state-vector", encoded, "--output", dest, error=error)
            self.mcp_diff(stateVectorBase64=encoded, error=error)
        self.mcp_diff(stateVectorBase64=0, error="usage")
        self.cli("diff", self.source, "--state-vector", "AA==", "--state-vector-input",
                 self.empty, "--output", dest, error="usage")
        self.cli("diff", self.source, "--state-vector-input", self.work, error="input_invalid")
        self.cli("diff", self.source, "--state-vector-input", dest, error="input_unavailable")
        bad = self.work / "bad.sv"
        for size, error in [(0, "state_vector_invalid"), (1048576, "state_vector_invalid"),
                            (1048577, "input_too_large")]:
            bad.write_bytes(bytes(size))
            self.cli("diff", self.source, "--state-vector-input", bad, "--output", dest, error=error)
            self.write("leave", self.source, "reject", "--if-state-vector-input", bad, error=error)
        self.assertFalse(dest.exists())
        for existing in (self.source, self.empty):
            self.cli("diff", self.source, "--output", existing, error="output_exists")
        self.assertEqual(self.source.read_bytes(), original)
        self.assertEqual(self.empty.read_bytes(), b"\0")

    @unittest.skipUnless(os.name == "posix", "Unprivileged symbolic links")
    def test_symlink_input_is_rejected(self):
        link = self.work / "link"
        link.symlink_to(self.empty)
        self.cli("diff", self.source, "--state-vector-input", link, error="input_invalid")


if __name__ == "__main__":
    unittest.main()
