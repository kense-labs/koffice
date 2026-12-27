"""Check the native stdio tool server with real, isolated documents and replicas."""
import base64
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
CLI = Path(os.environ.get("KOFFICE_CLI", ROOT / "target/bin" /
                          ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))).resolve()
SESSION = {"session": "test"}
CREATE = ("create", dict(SESSION, file="文档.docx"))
EDIT = {"operation": "add-paragraph", "parent": "/body", "text": "Hi 世界 Hi"}
ACTOR = dict(store="replica.json", artifactId="trial", actorId="alice", mode="edit", kind="markdown")


class NativeTools(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(prefix="KOffice MCP ")
        self.addCleanup(folder.cleanup)
        self.work = Path(folder.name)

    def rpc(self, *steps):
        lines = []
        for number, (name, args) in enumerate(steps, 1):
            method = "tools/list" if name == "tools/list" else "tools/call"
            params = {} if name == method else dict(name="office_" + name, arguments=args)
            lines.append(json.dumps(dict(jsonrpc="2.0", id=number, method=method, params=params)))
        env = dict(os.environ, HOME=str(self.work), USERPROFILE=str(self.work), TMPDIR=str(self.work))
        proc = subprocess.run([CLI, "mcp"], input=("\n".join(lines) + "\n").encode(), cwd=self.work,
                              env=env, capture_output=True, timeout=30, check=True)
        records = [json.loads(line) for line in proc.stdout.splitlines()]
        self.assertEqual([r["id"] for r in records], list(range(1, len(lines) + 1)))
        results = []
        for row in records:
            self.assertEqual(row["jsonrpc"], "2.0")
            if "error" in row:
                self.assertEqual(row["error"]["code"], -32602, row)
                results.append(row["error"].get("data", "invalid"))
                continue
            result = row["result"]
            if "tools" in result:
                results.append(result["tools"])
                continue
            payload = result["structuredContent"]
            self.assertEqual(result["content"][0]["type"], "text")
            self.assertEqual(payload, json.loads(result["content"][0]["text"]))
            self.assertEqual(result["isError"], "code" in payload)
            results.append(payload)
        return results

    def test_overwrite_discovery_and_template_replacement(self):
        dest = self.work / "已有.docx"
        dest.write_bytes(b"existing")
        options = dict(SESSION, output=dest.name, data={"name": "KOffice"})
        tools, _, _, refused, merged, same, current = self.rpc(
            ("tools/list", {}), CREATE,
            ("apply_batch", dict(SESSION, mutations=[dict(EDIT, text="{{name}}")])),
            ("merge_template", options),
            ("merge_template", dict(options, overwrite=True)),
            ("merge_template", dict(options, output=CREATE[1]["file"], overwrite=True)),
            ("save", dict(SESSION, output=CREATE[1]["file"])))
        by_name = {tool["name"]: tool for tool in tools}
        for name in ("office_merge_template", "office_save"):
            self.assertTrue(by_name[name]["annotations"]["destructiveHint"])
            self.assertIn("overwrite", by_name[name]["description"])
            self.assertIs(by_name[name]["inputSchema"]["properties"]["overwrite"]["default"], False)
        self.assertEqual(refused["code"], "use.office.package_exists")
        self.assertEqual(merged["revision"]["sha256"], sha256(dest.read_bytes()).hexdigest())
        self.assertNotEqual(dest.read_bytes(), b"existing")
        self.assertEqual(same["code"], "use.office.template_output_same_file")
        self.assertEqual(current["code"], "use.office.package_exists")

    def test_discovery_and_argument_rejection(self):
        tools, = self.rpc(("tools/list", {}))
        by_name = {t["name"]: t for t in tools}
        reference = json.loads((ROOT / "verification/baseline/office.json").read_bytes())["mcp"]
        self.assertEqual(sorted(by_name), sorted(reference))
        self.assertEqual(len(tools), 23)
        for tool in tools:
            spec = tool["inputSchema"]
            self.assertEqual(spec["type"], "object")
            self.assertLessEqual(set(spec.get("required", [])), spec["properties"].keys())
            if spec["properties"]:
                self.assertFalse(spec["additionalProperties"])
            self.assertEqual(set(tool["annotations"]),
                             {"readOnlyHint", "destructiveHint", "idempotentHint", "openWorldHint"})
        find = by_name["office_find"]["inputSchema"]
        self.assertIn("mode", find["required"])
        self.assertEqual(find["properties"]["mode"]["enum"], ["literal", "regex"])
        self.assertEqual(find["properties"]["limit"]["maximum"], 200)
        batch = by_name["office_apply_batch"]["inputSchema"]
        self.assertEqual(batch["properties"]["mutations"]["items"]["$ref"], "#/definitions/OfficeMutation")
        variants = batch["definitions"]["OfficeMutation"]["oneOf"]
        operations = {v["properties"]["operation"]["const"] for v in variants}
        self.assertEqual(len(operations), 48)
        self.assertIn("dataBase64", batch["definitions"]["OfficeImage"]["properties"])
        listing = subprocess.check_output([CLI, "schema", "batch", "--json"], cwd=self.work, timeout=30)
        command, = json.loads(listing)["data"]["commands"]
        file_schema = command["inputSchema"]
        self.assertEqual(file_schema["required"], ["schemaVersion", "mutations"])
        self.assertEqual(file_schema["properties"]["mutations"], batch["properties"]["mutations"])
        self.assertEqual(file_schema["definitions"]["OfficeMutation"], batch["definitions"]["OfficeMutation"])
        self.assertEqual(file_schema["definitions"]["OfficeImage"]["required"], ["format", "data"])
        self.assertEqual(self.rpc(*[(n[7:], {"unexpected": True}) for n in by_name]), ["invalid"] * 23)
        self.assertEqual(list(self.work.iterdir()), [])

    def test_duplicate_arguments_and_invalid_envelopes_do_not_execute(self):
        args = '{"session":"s","file":"one.docx","file":"two.docx"}'
        params = '{"name":"office_create","arguments":' + args + '}'
        request = '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":' + params + '}'
        duplicate = request.replace(',"file":"two.docx"', '').replace('"id":1', '"id":1,"id":2')
        wire = ("{\n" + request + "\n" + duplicate + "\n").encode()
        result = subprocess.run([CLI, "mcp"], input=wire, cwd=self.work, capture_output=True, timeout=30, check=True)
        errors = [json.loads(line)["error"]["code"] for line in result.stdout.splitlines()]
        self.assertEqual(errors, [-32700, -32602, -32600])
        self.assertEqual(list(self.work.iterdir()), [])

    def test_validation_archive_and_package_hashes(self):
        source = self.work / "notes.md"
        source.write_text("# 记录\n", encoding="utf-8")
        created, word, markdown = self.rpc(CREATE, ("validate", {"file": "文档.docx"}),
                                           ("validate", {"file": source.name}))
        self.assertEqual(word["revision"], created["revision"])
        self.assertEqual(word["contentSha256"], word["revision"]["sha256"])
        self.assertEqual(word["packageSha256"], created["contentSha256"])
        self.assertEqual(markdown["kind"], "markdown")
        self.assertEqual(markdown["contentSha256"], sha256(source.read_bytes()).hexdigest())

    def test_invalid_parameters_do_not_write_or_close_sessions(self):
        bad = ("create", dict(CREATE[1], unexpected=True))
        self.assertEqual(self.rpc(bad, ("create", dict(CREATE[1], session=7))), ["invalid", "invalid"])
        self.assertFalse((self.work / "文档.docx").exists())
        steps = [
            ("open", dict(CREATE[1], session="another", readOnly="yes")),
            ("save", dict(SESSION, output=42)),
            ("save", dict(SESSION, output="copy.docx", overwrite="true")),
            ("save", dict(SESSION, output="")),
            ("close", dict(SESSION, discard="false")),
            ("get", dict(SESSION, depth=-1)),
            ("query", dict(SESSION, selector="paragraph", limit=True)),
            ("find", dict(SESSION, find="Hi")),
            ("find", dict(SESSION, find="Hi", mode="pattern")),
            ("apply_batch", dict(SESSION, mutations={})),
        ]
        created, staged, *tail = self.rpc(CREATE, ("apply_batch", dict(SESSION, mutations=[EDIT])),
                                          *steps, ("list", {}), ("save", dict(SESSION, output="bad.xlsx")))
        self.assertEqual(tail[:-2], ["invalid"] * len(steps))
        self.assertEqual(tail[-2]["sessions"], [staged["document"]])
        self.assertEqual(tail[-1]["code"], "use.office.package_kind_mismatch")
        self.assertTrue(staged["document"]["dirty"])
        self.assertEqual(created["revision"]["sha256"], sha256((self.work / "文档.docx").read_bytes()).hexdigest())
        self.assertEqual([p.name for p in self.work.iterdir()], ["文档.docx"])

    def test_selector_errors_are_consistent_with_the_command_line(self):
        malformed = ("p[0]", "p[", "tbl tr tc", "[attr]", "p,,table", "//", "*", "p:contains(")
        for extension, valid in (("docx", "body > p"), ("xlsx", "Sheet1!row"), ("pptx", "slide > shape")):
            file = "查询 验证." + extension
            records = self.rpc(("create", dict(SESSION, file=file)),
                               *(("query", dict(SESSION, selector=s)) for s in (*malformed, valid)))
            for selector, result in zip(malformed, records[1:]):
                with self.subTest(extension=extension, selector=selector):
                    cli = subprocess.run([CLI, "query", file, selector, "--json"], cwd=self.work,
                                         capture_output=True, timeout=10)
                    self.assertNotEqual(cli.returncode, 0)
                    self.assertEqual(json.loads(cli.stdout)["error"]["code"], "use.office.selector_invalid")
                    self.assertEqual(result["code"], "use.office.selector_invalid")
            self.assertIn("matches", records[-1])

    def test_batch_atomicity_receipts_and_stale_session(self):
        invalid = dict(EDIT, text=123)
        records = self.rpc(CREATE, ("open", dict(CREATE[1], session="older")),
                           ("apply_batch", dict(SESSION, mutations=[EDIT, invalid])),
                           ("list", {}), ("apply_batch", dict(SESSION, mutations=[EDIT, EDIT])),
                           ("query", dict(SESSION, selector="paragraph", limit=1)),
                           ("find", dict(SESSION, find="Hi", mode="literal", limit=1)),
                           ("save", SESSION), ("save", {"session": "older"}))
        created, opened, failed, before, batch, query, found, saved, stale = records
        self.assertEqual(failed["code"], "use.office.batch_input_invalid")
        self.assertEqual(failed["details"]["index"], 1)
        self.assertEqual(before["sessions"], [created, opened])
        self.assertEqual(batch["result"]["applied"], 2)
        self.assertEqual(len(batch["result"]["paths"]), 2)
        self.assertEqual((batch["atomic"], batch["persisted"]), (True, False))
        self.assertEqual((query["returned"], query["truncated"], len(query["results"])), (1, True, 1))
        self.assertEqual((found["result"]["matchCount"], found["result"]["truncated"]), (4, True))
        self.assertEqual(saved["document"]["contentSha256"], batch["document"]["contentSha256"])
        self.assertNotEqual(created["contentSha256"], saved["document"]["contentSha256"])
        self.assertEqual(stale["code"], "use.office.revision_mismatch")
        stored = (self.work / "文档.docx").read_bytes()
        self.assertEqual(saved["document"]["revision"], dict(archiveBytes=len(stored), sha256=sha256(stored).hexdigest()))

    def test_reports_and_bounds(self):
        checks = [
            ("view", dict(SESSION, view="text", output="ignored.txt"), "view_options_invalid"),
            ("view", dict(SESSION, view="stats", timeoutMs=3), "view_options_invalid"),
            ("view", dict(SESSION, view="text", limit=1), "view_options_invalid"),
            ("view", dict(SESSION, view="annotated", issueType="format"), "view_options_invalid"),
            ("view", dict(SESSION, view="issues", limit=0), "issue_limit_invalid"),
            ("view", dict(SESSION, view="annotated", limit=1001), "annotated_limit_invalid"),
            ("view", dict(SESSION, view="screenshot"), "screenshot_output_invalid"),
            ("get", dict(SESSION, depth=65), "depth_invalid"),
            ("query", dict(SESSION, selector="paragraph", limit=0), "query_limit_invalid"),
            ("find", dict(SESSION, mode="regex", find=".", limit=201), "text_find_limit_invalid"),
        ]
        _, _, annotated, issues, *errors = self.rpc(
            CREATE, ("apply_batch", dict(SESSION, mutations=[EDIT, EDIT])),
            ("view", dict(SESSION, view="annotated", limit=1)),
            ("view", dict(SESSION, view="issues", limit=1, issueType="format")),
            *[(n, a) for n, a, _ in checks])
        self.assertEqual(annotated["result"]["returned"], 1)
        self.assertTrue(annotated["result"]["truncated"])
        self.assertEqual(issues["result"], dict(kind="word", filter="format", count=0, returned=0, truncated=False, issues=[]))
        self.assertEqual([e["code"] for e in errors], ["use.office." + row[2] for row in checks])
        self.assertFalse((self.work / "ignored.txt").exists())

    def test_png_preview_uses_staged_session_and_rejects_overwrite(self):
        capture = ("view", dict(SESSION, view="screenshot", output="预览 图.PnG", timeoutMs=30000))
        initial, staged, html, png, collision, second, listing = self.rpc(
            CREATE, ("apply_batch", dict(SESSION, mutations=[EDIT])), ("view", dict(SESSION, view="html")),
            capture, capture, ("view", dict(SESSION, view="screenshot", output="second.png", timeoutMs=0)),
            ("list", {}))
        self.assertIn("Hi 世界", html["result"]["content"])
        receipt = png["result"]
        raw = (self.work / "预览 图.PnG").read_bytes()
        self.assertEqual(png["view"], "screenshot")
        self.assertEqual(raw[:8], b"\x89PNG\r\n\x1a\n")
        self.assertEqual(receipt["mediaType"], "image/png")
        self.assertEqual(receipt["byteLength"], len(raw))
        self.assertEqual(receipt["sha256"], sha256(raw).hexdigest())
        self.assertEqual(receipt["sourceHtmlSha256"], sha256(html["result"]["content"].encode()).hexdigest())
        self.assertEqual(collision["code"], "use.office.screenshot_output_exists")
        self.assertEqual(second["code"], "use.office.screenshot_timeout_invalid")
        self.assertFalse((self.work / "second.png").exists())
        self.assertEqual(listing["sessions"], [staged["document"]])
        self.assertEqual(initial["revision"]["sha256"], sha256((self.work / "文档.docx").read_bytes()).hexdigest())

    def test_unversioned_actions_in_mixed_batches(self):
        for suffix, actions, text in (
            ("docx", [dict(type="addParagraph", text="One"), EDIT], "One\nHi 世界 Hi"),
            ("xlsx", [dict(command="set-number", path="/Sheet1/A1", value=12)], "12"),
            ("pptx", [dict(operation="add-slide")] * 2, ""),
        ):
            with self.subTest(suffix=suffix):
                _, applied, view = self.rpc(("create", dict(SESSION, file="prior." + suffix)),
                                            ("apply_batch", dict(SESSION, mutations=actions)),
                                            ("view", dict(SESSION, view="text")))
                self.assertEqual(applied["applied"], len(actions))
                self.assertEqual(view["result"]["text"], text)
                self.assertEqual(len(view["result"]["blocks"]), len(actions))

    def test_wrong_artifact_never_creates_store(self):
        seed = (ROOT / "verification/baseline/markdown-bootstrap.base64").read_text(encoding="utf-8").strip()
        options = dict(ACTOR, artifactId="other", initialUpdateBase64=seed, operationId="init")
        error, = self.rpc(("collaboration_create", options))
        self.assertEqual(error["code"], "office.collaboration.artifact_mismatch")
        self.assertFalse((self.work / ACTOR["store"]).exists())

    def test_compacted_events_and_guarded_writes(self):
        store = {"store": ACTOR["store"]}
        change = dict(type="markdown-replace", expectedMarkdown="", markdown="变更")
        actor = dict(ACTOR, operationId="edit", mutation=change)
        _, edit, read, empty, head, full, limit, ahead = self.rpc(
            ("collaboration_create", dict(ACTOR, operationId="create", clientId=3)),
            ("collaboration_mutate", actor), ("collaboration_read", store),
            ("collaboration_events", store), ("collaboration_events", dict(store, afterSequence=0)),
            ("collaboration_events", dict(store, afterSequence=0, includeUpdates=True, limit=1)),
            ("collaboration_events", dict(store, limit=257)), ("collaboration_events", dict(store, afterSequence=999)))
        self.assertEqual(read["content"], "变更")
        self.assertEqual(read["frameCaret"]["headUtf16"], 2)
        self.assertEqual(empty["eventCount"], 0)
        self.assertIsNone(empty["reset"])
        self.assertEqual((full["cursorSequence"], full["eventCount"], full["hasMore"]), (edit["sequence"], 1, False))
        self.assertNotIn("updateBase64", head["reset"])
        reset = full["reset"]
        raw = base64.b64decode(reset["updateBase64"], validate=True)
        self.assertEqual((len(raw), sha256(raw).hexdigest()), (reset["updateBytes"], reset["updateSha256"]))
        self.assertEqual(limit["code"], "office.collaboration.event_limit_invalid")
        self.assertEqual(ahead["code"], "office.collaboration.sequence_ahead")
        before = (self.work / ACTOR["store"]).read_bytes()
        invalid = dict(actor, operationId="bad", mutation=dict(type="markdown-replace", expectedMarkdown="变更"))
        errors = self.rpc(("collaboration_mutate", invalid),
                          ("collaboration_mutate", dict(invalid, mutation={"type": "unrecognized"})),
                          ("collaboration_checkpoint", dict(ACTOR, operationId="leave", leave=True, ifStateVectorBase64="")))
        self.assertTrue(all("code" in e for e in errors))
        self.assertEqual((self.work / ACTOR["store"]).read_bytes(), before)


if __name__ == "__main__":
    unittest.main()
