"""Exercise automatic collaboration identities on independently edited Yjs replicas."""
import argparse
from base64 import b64decode, b64encode
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from aster_mcp import server
from test_aster_cell_styles import invoke
from test_aster_replica import snapshot
from toolchain import ROOT, aster_office_baseline, sha256_file


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    counts = Counter()

    def check(label, actual, expected):
        if actual != expected:
            raise AssertionError((label, str(actual)[:500], str(expected)[:500]))
        counts["checks"] += 1

    with TemporaryDirectory(prefix="KOffice 客户端 ") as work:
        root = Path(work)
        seed = root / "initial.bin"
        item = dict(artifactId="doc", kind="markdown", mode="edit")

        def call(binary, peer, command, *args, op=None, kind="markdown", actor=None, art="doc", mode="edit", error=None):
            identity = [] if op is None else [
                "--mode", mode, "--artifact-id", art, "--kind", kind,
                "--actor-id", actor or peer, "--operation-id", op,
            ]
            counts["koffice" if binary == k else "aster"] += 1
            data = invoke(binary, "collab", command, root / peer, *identity, *args, reject=bool(error))
            if error:
                check((command, peer), data, "office.collaboration." + error)
            return data

        def edit(binary, peer, before, after):
            mutation = dict(type="markdown-replace", expectedMarkdown=before, markdown=after)
            call(binary, peer, "mutate", "--mutation", json.dumps(mutation), op="edit")

        def inspect(binary, peer):
            reply = call(binary, peer, "inspect")
            identifier = reply.get("replica", reply)["manifest"]["clientId"]
            check("in range", 0 < identifier < 2**53, True)
            return identifier

        def read(binary, peer):
            result = call(binary, peer, "read")["content"]
            return result if binary == k else result["source"]

        call(k, "initial", "create", "--client-id", "55", op="init")
        edit(k, "initial", "", "Seed")
        call(k, "initial", "diff", "--output", seed)
        update = b64encode(seed.read_bytes()).decode("ascii")
        empty, bad = root / "empty.bin", root / "truncated.bin"
        empty.write_bytes(b"")
        bad.write_bytes(b"X")
        huge = root / "large.bin"
        with huge.open("wb") as out:
            out.truncate(64 * 1024 * 1024 + 33)
        if os.name == "posix":
            (root / "link.bin").symlink_to(seed)
        message = root / "seed.msg"
        invoke(k, "collab", "encode-update", "--input", seed, "--output", message)
        counts["koffice"] += 1
        for label, binary in (("aster", aster), ("k", k)):
            for arg, error in (("0", "client_id_invalid"), ("-1", "usage"), (str(2**53), "client_id_invalid")):
                call(binary, "failed", "create", "--client-id", arg, op="init", error=error)
                check(arg, (root / "failed").exists(), False)
            call(binary, "failed", "create", op="init", kind="docx", error="usage")
            check("unsupported kind", (root / "failed").exists(), False)
            for i, identifier in enumerate((1, 2**53 - 1)):
                peer = f"{label}-id-{i}"
                call(binary, peer, "create", "--client-id", str(identifier), op="init")
                check(peer, inspect(binary, peer), identifier)
            rejected = [(root / "missing", "input_unavailable"), (empty, "update_invalid"),
                        (bad, "update_invalid"), (huge, "input_too_large")]
            if os.name == "posix":
                rejected.append((root / "link.bin", "input_invalid"))
            for path, error in rejected:
                call(binary, "failed", "join", "--input", path, op="init", error=error)
                check(path.name, (root / "failed").exists(), False)
            call(binary, "failed", "join", "--input", seed, kind="document", op="init", error="kind_mismatch")
            check("wrong kind", (root / "failed").exists(), False)

            foreign = label + "-foreign"
            call(binary, foreign, "create", art="other", op="init")
            before = snapshot(root / foreign)
            for command, path in (("apply", seed), ("handle-message", message)):
                call(binary, foreign, command, "--input", path, op="foreign", art="other", error="artifact_mismatch")
            with server(binary, root) as tool:
                result = tool("collaboration_apply", **dict(item, artifactId="other"), store=str(root / foreign),
                              actorId=foreign, operationId="foreign", updateBase64=update)
                check("MCP identity", result.get("code"), "office.collaboration.artifact_mismatch")
                counts["mcpCalls"] += 1
            for blob, error in ((b"", "sync_message_invalid"), (b"\0\3\2\0\0", "sync_message_invalid"),
                                (b"\1\1\0", "sync_message_unsupported"), (b"\0\2\1X", "update_invalid")):
                malformed = root / "broken.msg"
                malformed.write_bytes(blob)
                call(binary, foreign, "handle-message", "--input", malformed, op="bad", art="other", error=error)
            check("rejected updates", snapshot(root / foreign), before)

            left, right = label + "-cli", label + "-mcp"
            call(binary, left, "join", "--input", seed, op="init")
            with server(binary, root) as tool:
                result = tool("collaboration_create", **item, store=str(root / right), actorId=right,
                              operationId="init", initialUpdateBase64=update)
                check("MCP join", "code" in result, False)
                counts["mcpCalls"] += 1
            ids = [inspect(binary, peer) for peer in (left, right)]
            check("independent clients", len({55, *ids}), 3)
            for peer, text in ((left, "消息甲"), (right, "消息乙")):
                check(peer, read(binary, peer), "Seed")
                edit(binary, peer, "Seed", text)
                call(binary, peer, "diff", "--output", root / (peer + ".bin"))
            contents = []
            for peer, other in ((left, right), (right, left)):
                call(binary, peer, "apply", "--input", root / (other + ".bin"), op="receive")
                contents.append(read(binary, peer))
                before = snapshot(root / peer)
                for command, flag in (("mutate", "--mutation-input"), ("apply", "--input"),
                                      ("handle-message", "--input")):
                    call(binary, peer, command, flag, huge, op="reject", error="input_too_large")
                    check(command, snapshot(root / peer), before)
            check("both edits survived", contents[0] in ("消息甲消息乙", "消息乙消息甲"), True)
            check("convergence", contents[0], contents[1])
            check("identity persisted", [inspect(binary, peer) for peer in (left, right)], ids)
            counts["converged"] += 1

            for cmd in ("create", "join"):
                store = label + "-retry-" + cmd
                flags = ("--input", seed) if cmd == "join" else ()
                call(binary, store, cmd, *flags, "--client-id", "99", op="init")
                if cmd == "join":
                    edit(binary, store, "Seed", "改后")
                before = snapshot(root / store)
                call(binary, store, cmd, *flags, op="init")
                check("retry kept identity", inspect(binary, store), 99)
                initial = {"initialUpdateBase64": update} if cmd == "join" else {}
                with server(binary, root) as tool:
                    for client_id in (99, 100):
                        result = tool("collaboration_create", **item, store=str(root / store), actorId=store,
                                      operationId="init", clientId=client_id, **initial)
                        counts["mcpCalls"] += 1
                        check("MCP retry", result.get("code"),
                              None if client_id == 99 else "office.collaboration.client_id_mismatch")
                for options, identity, reason in (
                    ([], {"actor": "bob"}, "actor_mismatch"),
                    ([], {"op": "new"}, "store_exists"),
                    ([], {"kind": "document"}, "kind_mismatch"),
                    ([], {"art": "other"}, "artifact_mismatch"),
                    ([], {"mode": "view"}, "mode_mismatch"),
                    (["--client-id", "100"], {}, "client_id_mismatch"),
                    (["--namespace", "project"], {}, "namespace_mismatch"),
                    (["--actor-kind", "human"], {}, "actor_mismatch"),
                ):
                    call(binary, store, cmd, *flags, *options, error=reason, **{"op": "init", **identity})
                if cmd == "join":
                    call(binary, store, cmd, "--input", root / (left + ".bin"), op="init", error="operation_conflict")
                    call(binary, store, cmd, *flags, op="edit", error="operation_conflict")
                    call(binary, store, "mutate", op="bad", error="usage")
                    change = json.dumps(dict(type="markdown-replace", expectedMarkdown="改后", markdown="意外"))
                    call(binary, store, "mutate", "--mutation", change, "--mutation-input", bad, op="bad", error="usage")
                    check("updated content retained", read(binary, store), "改后")
                else:
                    call(binary, store, "join", "--input", seed, op="init", error="operation_conflict")
                check("retries and conflicts leave store intact", snapshot(root / store), before)
                counts["retries"] += 1

        # Each writer changes the document once. The base64 vector exceeds
        # 256 characters on the 22nd edit with full-width client numbers.
        current, text = seed, "Seed"
        for i in range(34):
            binary = (k, aster)[i % 2]
            name = f"writer-{i}"
            call(binary, name, "join", "--client-id", str(2**52 + i), "--input", current, op="init")
            edit(binary, name, text, str(i))
            current, text = root / (name + ".bin"), str(i)
            snapshot_result = call(binary, name, "diff", "--output", current)
            vector = snapshot_result["stateVectorBase64"]
            check("client entries", b64decode(vector, validate=True)[0], i + 2)
            check("over 256", len(vector) > 256, i >= 21)
            counts["writers"] += 1
        call(k, "merged", "join", "--input", current, op="start")
        check("full update", read(k, "merged"), text)
        call(k, "merged", "checkpoint", "--if-state-vector", vector, op="confirm")
        call(k, "initial", "apply", "--input", current, op="receive")
        check("apply and reload", read(k, "initial"), text)
        call(k, "initial", "checkpoint", "--if-state-vector", vector, op="guard")
    return dict(hashes=hashes, **counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
