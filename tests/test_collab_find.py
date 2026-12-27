"""Keep replica search limits, UTF-16 offsets and existing CLI/MCP clients in sync."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
CLI = Path(os.environ.get("KOFFICE_CLI", ROOT / "target/bin" /
                         ("koffice-cli.exe" if os.name == "nt" else "koffice-cli")))


class ReplicaFindTests(unittest.TestCase):
    def seed(self, text, kind="markdown"):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.store = Path(temp.name) / "协作.json"
        self.call("create", "--actor-id", "alice", "--operation-id", "init", "--artifact-id", "trial",
                  "--kind", kind)
        mutation = (dict(type="markdown-replace", expectedMarkdown="", markdown=text) if kind == "markdown"
                    else dict(type="document-insert-paragraph", text=text))
        self.call("mutate", "--actor-id", "alice", "--operation-id", "edit", "--mutation", json.dumps(mutation))

    def call(self, action, *args, error=None):
        proc = subprocess.run([CLI, "collab", action, self.store, *args, "--json"], capture_output=True, timeout=10)
        self.assertEqual(proc.returncode, int(bool(error)), proc.stderr + proc.stdout)
        response = json.loads(proc.stdout)
        if error:
            self.assertEqual(response["error"]["code"], error)
        return response.get("data")

    def mcp(self, needle, error=None, **kwargs):
        args = dict(store=str(self.store), find=needle, **kwargs)
        req = dict(jsonrpc="2.0", id=1, method="tools/call",
                   params=dict(name="office_collaboration_find", arguments=args))
        proc = subprocess.run([CLI, "mcp"], input=json.dumps(req).encode() + b"\n",
                              capture_output=True, check=True, timeout=10)
        result = json.loads(proc.stdout)["result"]
        self.assertEqual(bool(result.get("isError")), bool(error))
        body = json.loads(result["content"][0]["text"])
        if error:
            self.assertEqual(body["code"], error)
        return body

    def test_non_overlapping_hits_and_utf16_positions(self):
        self.seed("🌏aaa 中文 aa🌏aa")
        before = self.store.read_bytes()
        for limit in (1, 2, 3, 200):
            found = self.call("find", "--find", "aa", "--limit", str(limit))
            self.assertEqual(self.mcp("aa", limit=limit), found)
            self.assertEqual((found["matches"], found["truncated"]), (3, limit < 3))
            detail = dict(search="aa", matchCount=3, truncated=limit < 3, matches=[
                dict(occurrence=i+1, text="aa", indexUtf16=offset) for i, offset in enumerate([2, 9, 13][:limit])
            ])
            self.assertEqual(found["result"], detail)
        self.assertEqual(self.call("find", "--find", "absent", "--limit", "2")["matches"], 0)
        self.assertEqual(self.store.read_bytes(), before)

    def test_default_and_ceiling_preserve_legacy_consumers(self):
        self.seed("a" * 4100)
        cli = self.call("find", "--find", "a")
        mcp = self.mcp("a")
        self.assertEqual(cli["matchCount"], 200)
        self.assertEqual(cli["matches"][-1], dict(occurrence=200, indexUtf16=199))
        self.assertEqual(mcp["matchCount"], 200)
        self.assertEqual(cli["result"], mcp["result"])
        self.assertEqual((len(cli["result"]["matches"]), cli["result"]["matchCount"]), (50, 4096))
        self.assertTrue(cli["result"]["truncated"])

    def test_limit_and_query_validation(self):
        self.seed("foo")
        before = self.store.read_bytes()
        for invalid in (0, -1, 201):
            self.call("find", "--find", "foo", "--limit", str(invalid), error="office.collaboration.usage")
            self.mcp("foo", limit=invalid, error="office.collaboration.find_limit_invalid")
        self.call("find", "--find", "foo", "--limit", "bad", error="use.cli.invalid_usage")
        self.mcp("foo", limit="2", error="office.collaboration.find_limit_invalid")
        self.call("find", "--find", "", "--limit", "1", error="office.collaboration.mutation_invalid")
        self.assertEqual(self.store.read_bytes(), before)

    def test_document_keeps_flat_replica_offsets(self):
        self.seed("line line", "document")
        legacy = self.call("find", "--find", "line")
        self.assertEqual(legacy["matches"][1]["indexUtf16"], 5)
        found = self.call("find", "--find", "line", "--limit", "1")
        self.assertEqual((found["scope"], found["matches"], found["truncated"]), ("replica-content", 2, True))
        self.assertEqual(self.mcp("line", limit=1), found)


if __name__ == "__main__":
    unittest.main()
