"""Replay the same local watch streams into the other implementation."""
import argparse
import base64
from collections import Counter
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from response_schema import matches
from test_aster_cell_styles import invoke
from test_aster_replica import snapshot
from toolchain import ROOT, aster_office_baseline, sha256_file


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    counts = Counter()
    scope = ["--artifact-id", "watch", "--kind", "markdown", "--actor-id", "writer", "--mode", "edit"]

    def check(label, actual, expected):
        if actual != expected:
            raise AssertionError((label, str(actual)[:400], str(expected)[:400]))
        counts["checks"] += 1

    command, = invoke(k, "schema", "collab", "watch")["commands"]
    stream_options = ["--poll-ms", "--timeout-ms", "--max-events", "--include-updates"]
    check("stream triggers", command["streamOptions"], stream_options)
    options = {opt["name"] for opt in command["options"]}
    check("published stream flags", set(stream_options) <= options, True)
    schema = command["eventSchema"]
    check("record types", {v["properties"]["type"]["const"] for v in schema["oneOf"]},
          {"ready", "update", "reset", "complete"})
    check("ordinary preview", "eventSchema" in invoke(k, "schema", "watch")["commands"][0], False)

    def call(exe, verb, store, *args, op=None):
        counts["koffice" if exe == k else "aster"] += 1
        identity = [*scope, "--operation-id", op] if op else []
        return invoke(exe, "collab", verb, store, *identity, *args)

    def replace(exe, store, op, old, new, vector=None):
        mutation = dict(markdown=new, expectedMarkdown=old, type="markdown-replace")
        guard = ["--if-state-vector", vector] if vector else []
        return call(exe, "mutate", store, "--mutation", json.dumps(mutation, ensure_ascii=False), *guard, op=op)

    def watch(exe, store, after, limit, *, updates=True):
        original = snapshot(store)
        options = ["--after-sequence", str(after)] if after is not None else []
        if updates:
            options.append("--include-updates")
        result = subprocess.run([exe, "collab", "watch", store, *options, "--poll-ms", "50", "--timeout-ms", "250",
                                 "--max-events", str(limit), "--json"], capture_output=True, check=True, timeout=10)
        counts["koffice" if exe == k else "aster"] += 1
        ready, *events, done = [json.loads(line) for line in result.stdout.splitlines()]
        if exe == k:
            for row in [ready, *events, done]:
                check("valid " + row["type"], matches(schema, row), True)
                check("missing cursor", matches(schema, {k: v for k, v in row.items() if k != "cursorSequence"}), False)
            check("invalid tag", matches(schema, dict(done, type="other")), False)
            check("invalid stop", matches(schema, dict(done, reason="idle")), False)
            check("poll below limit", matches(schema, dict(ready, pollMs=49)), False)
            check("bad vector", matches(schema, dict(ready, stateVectorSha256="0")), False)
        check("watch read only", snapshot(store) == original, True)
        check("ready", (ready["schemaVersion"], ready["type"], ready["includeUpdates"], ready["pollMs"],
                        ready["timeoutMs"], ready["maxEvents"]), (1, "ready", updates, 50, 250, limit))
        start = ready["currentSequence"] if after is None else after
        check("cursor", (ready["startingSequence"], ready["cursorSequence"]), (start, start))
        check("complete", done, dict(schemaVersion=1, type="complete", eventCount=len(events),
                                     reason="max-events" if len(events) == limit else "timeout",
                                     cursorSequence=events[-1]["sequence"] if events else start,
                                     currentSequence=ready["currentSequence"]))
        for event in events:
            check("include", "updateBase64" in event, updates)
            check("event cursor", event["cursorSequence"], event["sequence"])
            if updates:
                raw = base64.b64decode(event["updateBase64"], validate=True)
                check("event bytes", (len(raw), sha256(raw).hexdigest()), (event["updateBytes"], event["updateSha256"]))
        return ready, events, done

    def stream(exe, peer, folder):
        folder.mkdir()
        store, target = folder / "协作 库", folder / "接收 方"
        for program, path, client in ((exe, store, "7"), (peer, target, "8")):
            call(program, "join", path, "--input", seed, "--client-id", client, op="join")
        initial = call(exe, "inspect", store)
        start = initial["currentSequence"]
        if exe == k:
            summary = call(k, "watch", store)
            check("summary schema", matches(command["summarySchema"], summary), True)
            check("summary wrapper", matches(command["summarySchema"], dict(summary, action="update")), False)
            check("summary as event", matches(schema, summary), False)
            idle = subprocess.run([k, "collab", "watch", store, "--timeout-ms", "40", "--json"],
                                  check=True, timeout=10, capture_output=True)
            ready, complete = [json.loads(line) for line in idle.stdout.splitlines()]
            check("omitted limit", (ready["maxEvents"], matches(schema, ready), matches(schema, complete)),
                  (None, True, True))
        check("idle", watch(exe, store, None, 1)[1], [])
        vector = initial["stateVector"]
        previous = "seed"
        receipts = []
        for i, text in enumerate(["中文 🌟", "A 页", "终稿", ""]):
            op = 'edit-"三"\\' if i == 2 else f"edit-{i}"
            receipt = replace(exe, store, op, previous, text, vector if i % 2 == 0 else None)
            check("write", (receipt["sequence"], receipt["stateChanged"]), (start + i + 1, True))
            receipts.append(receipt)
            previous, vector = text, receipt["stateVector"]
        retry = replace(exe, store, "edit-0", "seed", "中文 🌟", initial["stateVector"])
        check("retry", (retry["duplicate"], retry["sequence"], retry["updateSha256"]),
              (True, receipts[0]["sequence"], receipts[0]["updateSha256"]))
        ready, batch, capped = watch(exe, store, start, 1)
        check("limited", (ready["checkpointSequence"], capped["cursorSequence"], capped["currentSequence"]),
              (start, start + 1, start + 4))
        _, resumed, _ = watch(exe, store, capped["cursorSequence"], 3)
        events = batch + resumed
        check("replay length", len(events), len(receipts))
        check("metadata", watch(exe, store, start, 4, updates=False)[1],
              [{key: value for key, value in entry.items() if key != "updateBase64"} for entry in events])
        before = initial["stateVectorSha256"]
        for i, (event, receipt) in enumerate(zip(events, receipts)):
            check("event", (event["type"], event["sequence"], event["operationId"], event["operationKind"],
                            event["beforeStateVectorSha256"], event["afterStateVectorSha256"], event["updateSha256"]),
                  ("update", receipt["sequence"], receipt["operationId"], "mutate", before,
                   receipt["stateVectorSha256"], receipt["updateSha256"]))
            before = receipt["stateVectorSha256"]
            payload = folder / f"增量 {i}.bin"
            payload.write_bytes(base64.b64decode(event["updateBase64"], validate=True))
            applied = call(peer, "apply", target, "--input", payload, op=f"apply-{i}")
            check("peer clocks", applied["stateVectorSha256"], before)
            counts["replayed"] += 1
        check("delete-only", events[-1]["beforeStateVectorSha256"], events[-1]["afterStateVectorSha256"])
        check("read back", call(peer, "inspect", target)["documentStateSha256"],
              call(exe, "inspect", store)["documentStateSha256"])

        call(exe, "checkpoint", store, op="checkpoint")
        checkpoint = call(exe, "inspect", store)["currentSequence"]
        full = folder / "全量.bin"
        replace(peer, target, "external", "", "归档")
        call(peer, "diff", target, "--output", full)
        sync = call(exe, "apply", store, "--input", full, "--if-state-vector", vector, op="sync")
        check("sync", sync["stateChanged"], True)
        no_op = call(exe, "apply", store, "--input", full, op="repeat")
        check("already merged", (no_op["stateChanged"], no_op["sequence"]), (False, None))
        _, updates, _ = watch(exe, store, checkpoint, 2)
        check("sync count", len(updates), 1)
        event = updates[0]
        check("sync bytes", (event["operationKind"], event["operationId"], event["sequence"], event["updateSha256"],
                             event["beforeStateVectorSha256"], event["afterStateVectorSha256"]),
              ("synchronize", "sync", checkpoint + 1, sha256_file(full), before, sync["stateVectorSha256"]))
        check("sync raw", base64.b64decode(event["updateBase64"], validate=True) == full.read_bytes(), True)
        _, compacted, _ = watch(exe, store, start, 1)
        reset = compacted[0]
        check("compacted", (reset["type"], reset["reason"], reset["checkpointSequence"],
                            reset["requestedAfterSequence"], reset["sequence"]),
              ("reset", "history-compacted", checkpoint, start, checkpoint + 1))
        snapshot_path = folder / "快照.bin"
        call(exe, "diff", store, "--output", snapshot_path)
        check("reset bytes", base64.b64decode(reset["updateBase64"], validate=True) == snapshot_path.read_bytes(), True)
        return [{k: v for k, v in event.items() if k not in ("sequence", "cursorSequence")} for event in events]

    with TemporaryDirectory(prefix="KOffice 增量 ") as tmp:
        root = Path(tmp)
        seed = root / "种子.bin"
        source = root / "初始化"
        call(k, "create", source, "--client-id", "9", op="create")
        replace(k, source, "init", "", "seed")
        call(k, "diff", source, "--output", seed)
        expected = stream(aster, k, root / "Aster")
        actual = stream(k, aster, root / "KOffice")
        for i, event in enumerate(expected):
            for key in set(event) | set(actual[i]):
                check(f"mutation {i} {key}", actual[i].get(key), event.get(key))
    return dict(hashes=hashes, **counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
