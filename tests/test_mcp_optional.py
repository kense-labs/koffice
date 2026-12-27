"""Exercise nullable MCP options without erasing required or nested fields."""
import json
import subprocess
import unittest

import test_mcp_contract as contract


class OptionalArguments(unittest.TestCase):
    setUp = contract.NativeTools.setUp
    rpc = contract.NativeTools.rpc

    def test_discovery_reports_nullable_options(self):
        tools, = self.rpc(("tools/list", {}))
        actual = set()
        for tool in tools:
            schema = tool["inputSchema"]
            for key, spec in schema["properties"].items():
                if ("null" in spec.get("type", ()) or
                        any(option.get("type") == "null" for option in spec.get("anyOf", ()))):
                    self.assertNotIn(key, schema["required"])
                    actual.add((tool["name"][7:], key))
        options = {
            "get": "path depth", "query": "limit", "find": "path limit", "save": "output",
            "view": "limit issueType output timeoutMs",
            "collaboration_create": "actorKind mode namespace clientId initialUpdateBase64",
            "collaboration_find": "limit", "collaboration_diff": "stateVectorBase64",
            "collaboration_events": "afterSequence limit",
            "collaboration_mutate": "ifStateVectorBase64", "collaboration_apply": "ifStateVectorBase64",
            "collaboration_checkpoint": "ifStateVectorBase64",
        }
        self.assertEqual(actual, {(name, key) for name, fields in options.items() for key in fields.split()})

    def test_session_defaults_and_wrong_types(self):
        session = contract.SESSION
        steps = [contract.CREATE, ("apply_batch", dict(session, mutations=[contract.EDIT]))]
        for method, params, optional in (
            ("get", {}, {"path": None, "depth": None}),
            ("query", {"selector": "paragraph"}, {"limit": None}),
            ("find", {"find": "Hi", "mode": "literal"}, {"path": None, "limit": None}),
            ("view", {"view": "text"}, {"limit": None, "issueType": None, "output": None, "timeoutMs": None}),
        ):
            steps.extend([(method, dict(session, **params)), (method, dict(session, **params, **optional))])
        answers = self.rpc(*steps, ("save", dict(session, output=None)),
                           ("get", dict(session, path=None, unknown=None)),
                           ("get", dict(session=None, depth=None)),
                           ("save", dict(session, output=None, overwrite=None)),
                           ("close", dict(session, discard=None)))
        for before, after in zip(answers[2:10:2], answers[3:10:2]):
            self.assertIsInstance(before, dict)
            self.assertNotIn("code", before)
            self.assertEqual(before, after)
        self.assertTrue(answers[10]["saved"])
        self.assertEqual(answers[11:], ["invalid"] * 4)

    def test_replica_default_transport_and_legacy_codes(self):
        actor = contract.ACTOR
        store = dict(store=actor["store"])
        create = dict(actor, mode=None, actorKind=None, namespace=None, clientId=None,
                      initialUpdateBase64=None, operationId="create")
        change = dict(type="markdown-replace", expectedMarkdown="", markdown="text")
        edit = dict(actor, ifStateVectorBase64=None, operationId="edit", mutation=change)
        created, changed, *results = self.rpc(
            ("collaboration_create", create), ("collaboration_mutate", edit),
            ("collaboration_diff", store), ("collaboration_diff", dict(store, stateVectorBase64=None)),
            ("collaboration_find", dict(store, find="text")),
            ("collaboration_find", dict(store, find="text", limit=None)),
            ("collaboration_events", store),
            ("collaboration_events", dict(store, limit=None, afterSequence=None)),
            ("collaboration_mutate", dict(edit, mode=None)),
            ("collaboration_diff", dict(store, stateVectorBase64=0)),
            ("collaboration_find", dict(store, find="text", limit="1")),
            ("collaboration_events", dict(store, includeUpdates=None)))
        self.assertEqual(created["action"], "created")
        self.assertEqual(changed["action"], "mutated")
        for before, after in zip(results[:6:2], results[1:6:2]):
            self.assertIsInstance(before, dict)
            self.assertNotIn("code", before)
            self.assertEqual(before, after)
        self.assertEqual([r["code"] for r in results[6:9]],
                         ["office.collaboration." + key for key in ("invalid_mode", "usage", "find_limit_invalid")])
        self.assertEqual(results[9], "invalid")
        applied, checkpoint = self.rpc(
            ("collaboration_apply", dict(actor, ifStateVectorBase64=None, updateBase64=results[0]["updateBase64"],
                                         operationId="apply")),
            ("collaboration_checkpoint", dict(actor, ifStateVectorBase64=None, operationId="checkpoint")))
        for response in (applied, checkpoint):
            self.assertIsInstance(response, dict)
            self.assertNotIn("code", response)
            self.assertIn("stateVectorBase64", response)

    def test_duplicate_nullable_options_cannot_create_files(self):
        lines = []
        for i, values in enumerate(("null,1", "1,null", "null,null")):
            args = json.dumps(dict(contract.ACTOR, operationId="bad"))
            repeated = args[:-1] + ',"clientId":' + values.replace(",", ',"clientId":') + "}"
            wire = dict(jsonrpc="2.0", id=i, method="tools/call",
                        params=dict(name="office_collaboration_create", arguments="REPLACE"))
            lines.append(json.dumps(wire).replace('"REPLACE"', repeated))
        proc = subprocess.run([contract.CLI, "mcp"], input="\n".join(lines) + "\n", cwd=self.work,
                              capture_output=True, text=True, timeout=30, check=True)
        self.assertEqual([json.loads(line)["error"]["code"] for line in proc.stdout.splitlines()], [-32602] * 3)
        self.assertEqual(list(self.work.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
