"""Verify inbound collaboration receipts, watch events and independent session forwarding."""
import argparse
from base64 import b64decode
from hashlib import sha256
import json
import os
from pathlib import Path
import select
import subprocess
from tempfile import TemporaryDirectory

from response_schema import matches
from test_aster_cell_styles import invoke
from test_aster_replica import snapshot
from test_aster_session import send, session
from toolchain import ROOT, aster_office_baseline, sha256_file


PROTOCOL = "aster.office.collaboration"
SCOPE = ["--actor-id", "local", "--mode", "edit", "--kind", "markdown", "--artifact-id", "doc"]


def check(label, actual, expected):
    if actual != expected:
        raise AssertionError((label, actual, expected))


def record(proc, expected):
    if not select.select([proc.stdout], [], [], 10)[0]:
        raise TimeoutError((proc.args[0], expected))
    row = json.loads(proc.stdout.readline())
    check("record", (row["schemaVersion"], row["type"]), (1, expected))
    return row


def receive(binary, store, op, message, *, error=None, duplicate=False, sequence=None):
    original = snapshot(store)
    request = dict(type="receive", operationId=op, message=message)
    proc = subprocess.run([binary, "collab", "session", store, "--poll-ms", "50", "--json"],
                          input=json.dumps(request).encode() + b'\n{"type":"close"}\n', capture_output=True, timeout=10)
    rows = [json.loads(line) for line in proc.stdout.splitlines()]
    if duplicate or error:
        check("unchanged", snapshot(store) == original, True)
    check("exit", proc.returncode, int(error is not None))
    check("startup", [r["type"] for r in rows[:2]], ["ready", "outbound"])
    if error:
        check("error", [r["type"] for r in rows[2:]], ["error"])
        check(op, rows[2]["error"]["code"], "office.collaboration." + error)
        return
    check("no echo", [r["type"] for r in rows[2:]], ["received", "complete"])
    ack = rows[2]
    check(op, (ack["messageType"], ack["operationId"], ack["ignored"], ack["duplicate"], ack["stateChanged"], ack["sequence"]),
          (message["type"], op, False, duplicate, sequence is not None, sequence))
    return ack["stateVectorBase64"]


def observe(binary, store, updates, listener, watcher, schema):
    client = record(listener, "ready")["clientId"]
    record(listener, "outbound")
    record(listener, "outbound-awareness")
    ready = record(watcher, "ready")
    start = ready["startingSequence"]
    vector = ready["stateVectorBase64"]
    payloads = []
    origin = dict(protocol=PROTOCOL, kind="editor", actorId="真正作者", operationId="original")
    envelope = dict(protocol=PROTOCOL, version=1, artifactId="doc", artifactKind="markdown", namespace="aster.office")
    update = dict(envelope, senderClientId=901, type="update", origin=origin, payloadBase64=updates[0])
    step = dict(envelope, senderClientId=901, type="sync-step-2", payloadBase64=updates[1])
    for offset, (op, message) in enumerate((("delivery", update), ("step", step)), 1):
        sequence = start + offset
        if message is step:
            receive(binary, store, op, dict(step, origin=origin), error="transport_message_invalid")
        current = receive(binary, store, op, message, sequence=sequence)
        event = record(watcher, "update")
        check("event schema", matches(schema, event), True)
        check("invalid origin", matches(schema, dict(event, origin={"kind": "unknown"})), False)
        check("identity", (event["actorId"], event["actorKind"], event["operationId"], event["operationKind"]),
              ("local", "agent", op, "synchronize"))
        check("position", (event["sequence"], event["cursorSequence"]), (sequence, sequence))
        check("watch origin", event.get("origin"), message.get("origin"))
        data = b64decode(message["payloadBase64"], validate=True)
        check("wire bytes", (event["updateBase64"], event["updateBytes"], event["updateSha256"]),
              (message["payloadBase64"], len(data), sha256(data).hexdigest()))
        for side, value in (("before", vector), ("after", current)):
            check(side, event[side + "StateVectorSha256"], sha256(b64decode(value, validate=True)).hexdigest())
        payloads.append(event["payloadSha256"])
        vector = current
        outbound = record(listener, "outbound")
        check("delta", outbound["reason"], "durable-update")
        forwarded = message.get("origin", dict(protocol=PROTOCOL, kind="agent", actorId="local", operationId=op))
        check("forward", outbound["message"], dict(envelope, type="update", senderClientId=client,
                                                   origin=forwarded, payloadBase64=message["payloadBase64"]))
        check("retry", receive(binary, store, op, message, duplicate=True, sequence=sequence), vector)
        if message is update:
            check("no-op", receive(binary, store, "different", update), vector)
            check("retry no-op", receive(binary, store, "different", update, duplicate=True), vector)
            changed = dict(update, origin=dict(origin, actorId="变更"))
            receive(binary, store, op, changed, error="operation_conflict")

    check("retry after another edit", receive(binary, store, "delivery", update, duplicate=True, sequence=start + 1), vector)
    end = record(watcher, "complete")
    check("watch end", (end["reason"], end["eventCount"], end["cursorSequence"]), ("max-events", 2, start + 2))
    check("watch exit", watcher.wait(timeout=5), 0)
    send(listener, type="close")
    check("disconnect", record(listener, "outbound-awareness")["reason"], "disconnect")
    check("session end", record(listener, "complete")["cursorSequence"], start + 2)
    check("session exit", listener.wait(timeout=5), 0)
    return payloads


def exercise(cli, reference):
    if os.name != "posix":
        raise SystemExit("Session interoperability requires POSIX pipe polling")
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    schema = invoke(k, "schema", "collab", "watch")["commands"][0]["eventSchema"]
    with TemporaryDirectory(prefix="KOffice 来源 ") as tmp:
        root = Path(tmp)
        source, seed = root / "source", root / "seed.bin"
        invoke(k, "collab", "create", source, *SCOPE, "--operation-id", "init", "--client-id", "9")
        before = ""
        updates = []
        for i, text in enumerate(("seed", "中文 🌏", "第二次")):
            change = dict(type="markdown-replace", expectedMarkdown=before, markdown=text)
            invoke(k, "collab", "mutate", source, *SCOPE, "--operation-id", f"write{i}", "--mutation", json.dumps(change))
            if i:
                updates.append(invoke(k, "collab", "diff", source, "--state-vector", vector)["updateBase64"])
            else:
                invoke(k, "collab", "diff", source, "--output", seed)
            vector = invoke(k, "collab", "read", source)["stateVectorBase64"]
            before = text

        results = []
        for binary, key in ((aster, "reference"), (k, "local")):
            store = root / key
            invoke(binary, "collab", "join", store, *SCOPE, "--operation-id", "join", "--input", seed, "--client-id", "31")
            args = [binary, "collab", "watch", store, "--poll-ms", "50", "--timeout-ms", "30000",
                    "--max-events", "2", "--include-updates", "--json"]
            with session(binary, store, "Listener") as listener, subprocess.Popen(args, stdout=subprocess.PIPE, bufsize=0) as watcher:
                try:
                    results.append(observe(binary, store, updates, listener, watcher, schema))
                except AssertionError as exc:
                    raise AssertionError((key, exc.args)) from exc
                finally:
                    if watcher.poll() is None:
                        watcher.kill()
            content = invoke(binary, "collab", "read", store)["content"]
            check("reopen", content if binary == k else content["source"], "第二次")
        check("watch payload digests", results[1], results[0])
    return dict(hashes=hashes, updates=4, retries=8, noops=2, rejections=4)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / "koffice-cli")
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
