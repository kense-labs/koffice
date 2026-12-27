"""Cross-check collaboration session presence and update preconditions via both native CLIs."""
import argparse
from base64 import b64decode
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from test_aster_cell_styles import invoke
from test_aster_replica import snapshot
from toolchain import ROOT, aster_office_baseline, sha256_file


def check(actual, expected):
    if actual != expected:
        raise AssertionError((actual, expected))


def scoped(exe, store, command, op, *args, reject=False):
    return invoke(exe, "collab", command, store, "--actor-id", "alice", "--operation-id", op,
                  "--artifact-id", "doc", "--kind", "markdown", "--mode", "edit", *args, reject=reject)


def guards(binary, store, local, updates):
    def state():
        data = invoke(binary, "collab", "read", store)
        return (data["content"], data["stateVectorBase64"]) if local else (data["content"]["source"], data["stateVector"])

    vector_file = store.parent / "前置 条件.bin"
    previous = "初始"
    for index, (cmd, flag, path, after) in enumerate(updates):
        text, current = state()
        check(text, previous)
        original = snapshot(store)
        args = ["--input", path] if path else []
        op = f"op-{index}"

        def execute(sv, reject):
            if flag == "--if-state-vector":
                guard = ["--if-state-vector", sv]
            else:
                vector_file.write_bytes(b64decode(sv, validate=True))
                guard = ["--if-state-vector-input", vector_file]
            return scoped(binary, store, cmd, op, *args, *guard, reject=reject)

        check(execute("AA==", True), "office.collaboration." + ("state_vector_drift" if local else "stale_state"))
        check(snapshot(store) == original, True)
        receipt = execute(current, False)
        if cmd == "handle-message":
            check(receipt["kind"], "update")
            receipt = receipt["apply"]
        if cmd == "leave":
            check(receipt["replayed" if local else "duplicate"], False)
            check(receipt["action"], "leave" if local else "left")
        else:
            check(receipt["operationId"], op)
            check(receipt["stateChanged"], True)
        check(state(), (after, receipt["stateVectorBase64" if local else "stateVector"]))
        previous = after


def sessions(peers):
    import select

    for index, (exe, store) in enumerate(peers):
        original = snapshot(store)
        actor = dict(id="alice", name="甲🌍", color="#123456", avatarUrl="https://example.invalid/a", kind="agent")
        args = [exe, "collab", "session", store, "--json", "--poll-ms", "50", "--timeout-ms", "200",
                "--actor-name", actor["name"], "--actor-color", actor["color"], "--actor-avatar-url", actor["avatarUrl"]]
        # Aster waits for its stdin reader even after emitting the timeout record.
        records = []
        with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0) as proc:
            try:
                for _ in range(5):
                    if not select.select([proc.stdout], [], [], 10)[0]:
                        raise TimeoutError(exe)
                    records.append(json.loads(proc.stdout.readline()))
                proc.stdin.close()
                check(proc.wait(timeout=10), 0)
                check(proc.stdout.read(), b"")
            finally:
                if proc.poll() is None:
                    proc.kill()
        check([r["type"] for r in records], ["ready", "outbound", "outbound-awareness", "outbound-awareness", "complete"])
        ready, sync, initial, end, complete = records
        check([ready[k] for k in ("pollMs", "timeoutMs", "actorName", "presenceEnabled")], [50, 200, actor["name"], True])
        check(sync["message"]["type"], "sync-step-1")
        check([r["reason"] for r in (initial, end, complete)], ["initial-connect", "disconnect", "timeout"])
        check(complete["cursorSequence"], ready["startingSequence"])
        check(snapshot(store) == original, True)
        peer, other = peers[1 - index]
        original = snapshot(other)
        messages = [dict(type="receive-awareness", message=r["message"]) for r in (initial, end)]
        data = b"".join(json.dumps(m).encode() + b"\n" for m in messages + [dict(type="close")])
        output = subprocess.run([peer, "collab", "session", other, "--poll-ms", "50", "--actor-name", "Bob", "--json"],
                                input=data, capture_output=True, timeout=10, check=True)
        rows = [json.loads(line) for line in output.stdout.splitlines()]
        check(rows[-1]["reason"], "host-close")
        found = [[p["actor"] for p in row["snapshot"]["participants"] if p["clientId"] == ready["clientId"]]
                 for row in rows if row["type"] == "presence"]
        check(found, [[actor], []])
        check(snapshot(other) == original, True)
        for flag, value in (("--actor-avatar-url", actor["avatarUrl"]), ("--actor-color", "#fff"),
                            ("--poll-ms", "49"), ("--timeout-ms", "0")):
            check(invoke(exe, "collab", "session", store, flag, value, reject=True), "office.collaboration.usage")


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    with TemporaryDirectory(prefix="KOffice 协作 ") as tmp:
        root = Path(tmp)
        source = root / "source"
        scoped(k, source, "create", "init", "--client-id", "8")

        def update(op, before, after):
            mutation = dict(type="markdown-replace", expectedMarkdown=before, markdown=after)
            scoped(k, source, "mutate", op, "--mutation", json.dumps(mutation))
            path = root / f"{op}.bin"
            invoke(k, "collab", "diff", source, "--output", path)
            return path

        seed = update("seed", "", "初始")
        delta = update("first", "初始", "一")
        updates = [("apply", "--if-state-vector-input", delta, "一")]
        for op, flag, before, after in (("inline", "--if-state-vector", "一", "二"),
                                        ("file", "--if-state-vector-input", "二", "三🌍")):
            frame = root / f"message-{op}.bin"
            invoke(aster, "collab", "encode-update", "--input", update(op, before, after), "--output", frame)
            updates.append(("handle-message", flag, frame, after))
        updates.append(("leave", "--if-state-vector-input", None, "三🌍"))
        peers = [(k, root / "local"), (aster, root / "reference")]
        for exe, store in peers:
            scoped(exe, store, "join", "join", "--input", seed, "--client-id", "7")
        if os.name == "posix":
            sessions(peers)
        for exe, store in peers:
            guards(exe, store, exe == k, updates)
    return dict(hashes=hashes, guardedOperations=len(updates) * len(peers), presenceDirections=2 if os.name == "posix" else 0)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
