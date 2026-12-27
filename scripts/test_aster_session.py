"""Exchange JSONL records between two isolated POSIX collaboration sessions."""
import argparse
from collections import Counter
from contextlib import contextmanager
import json
import os
from pathlib import Path
import select
import subprocess
from tempfile import TemporaryDirectory
import time

from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file


@contextmanager
def session(binary, store, display_name):
    proc = subprocess.Popen([binary, "collab", "session", store, "--actor-name", display_name,
                             "--poll-ms", "50", "--timeout-ms", "60000", "--json"],
                            bufsize=0, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        os.set_blocking(proc.stdin.fileno(), False)
        yield proc
    finally:
        if proc.poll() is None:
            proc.kill()
        proc.wait(timeout=5)
        for stream in (proc.stdin, proc.stdout, proc.stderr):
            stream.close()


def send(proc, **record):
    pending = json.dumps(record).encode() + b"\n"
    deadline = time.monotonic() + 10
    while pending:
        remaining = deadline - time.monotonic()
        if remaining <= 0 or not select.select([], [proc.stdin], [], remaining)[1]:
            raise TimeoutError(f"{proc.args[0]} stopped reading session input")
        pending = pending[os.write(proc.stdin.fileno(), pending):]


def exercise(cli, reference):
    if os.name != "posix":
        raise SystemExit("Session interoperability requires POSIX pipe polling")
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()
    pending = {}

    def check(actual, expected):
        if actual != expected:
            raise ValueError((actual, expected))
        totals["checks"] += 1

    def call(binary, command, *args):
        totals["commands"] += 1
        return invoke(binary, "collab", command, *args)

    def read(proc, expected, reason=None):
        # A partial line must not defeat the deadline.
        data = pending.get(proc, b"")
        deadline = time.monotonic() + 10
        while b"\n" not in data:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not select.select([proc.stdout], [], [], remaining)[0]:
                raise TimeoutError(f"{proc.args[0]} failed to emit {expected}")
            chunk = os.read(proc.stdout.fileno(), 65536)
            if not chunk:
                raise EOFError(f"{proc.args[0]} stopped before {expected}")
            data += chunk
        line, pending[proc] = data.split(b"\n", 1)
        record = json.loads(line)
        check((record.get("schemaVersion"), record.get("type")), (1, expected))
        if reason is not None:
            check(record.get("reason"), reason)
        totals["records"] += 1
        return record

    with TemporaryDirectory(prefix="KOffice 会话 ") as folder:
        root = Path(folder)
        local, remote, seed = root / "k.json", root / "aster", root / "initial.bin"
        identity = ["--artifact-id", "doc", "--kind", "markdown", "--mode", "edit"]

        def change(binary, store, actor, op, before, after):
            mutation = json.dumps(dict(type="markdown-replace", expectedMarkdown=before, markdown=after))
            call(binary, "mutate", store, *identity, "--actor-id", actor, "--operation-id", op, "--mutation", mutation)

        call(k, "create", local, *identity, "--actor-id", "alice", "--operation-id", "init", "--client-id", "7")
        change(k, local, "alice", "seed", "", "seed")
        call(k, "diff", local, "--output", seed)
        call(aster, "join", remote, *identity, "--actor-id", "bob", "--operation-id", "join", "--client-id", "8",
             "--input", seed)
        original = local.read_bytes()
        with session(k, local, "Alice") as left, session(aster, remote, "Bob") as right:
            totals["sessions"] += 2
            peers = (left, right)
            handshake = []
            for proc in peers:
                ready = read(proc, "ready")
                check(ready["presenceEnabled"], True)
                check(ready["clientId"] != ready["replicaClientId"], True)
                message = read(proc, "outbound", "initial-connect")["message"]
                check(message["type"], "sync-step-1")
                check(message["senderClientId"], ready["clientId"])
                handshake.append(message)
            for source, dest in ((left, right), (right, left)):
                msg = read(source, "outbound-awareness", "initial-connect")["message"]
                send(dest, type="receive-awareness", message=msg)
            for proc, hello in zip(peers, reversed(handshake)):
                snapshot = read(proc, "presence", "remote-awareness")["snapshot"]
                check(sorted(p["actor"]["name"] for p in snapshot["participants"]), ["Alice", "Bob"])
                send(proc, type="receive", message=hello)
                check(read(proc, "received")["ignored"], False)
                reply = read(proc, "outbound", "peer-sync-step1")["message"]
                check((reply["type"], reply["payloadBase64"]), ("sync-step-2", "AAA="))
            for source, dest in ((left, right), (right, left)):
                location = dict(kind="markdown", anchor=1, head=4, surface="source")
                send(source, type="set-presence", activity="idle", location=location)
                msg = read(source, "outbound-awareness", "local-presence")["message"]
                send(dest, type="receive-awareness", message=msg)
                read(source, "presence", "local-presence")
                snapshot = read(dest, "presence", "remote-awareness")["snapshot"]
                peer, = [p for p in snapshot["participants"] if not p["local"]]
                check((peer["activity"], peer["location"]), ("idle", location))
            check(local.read_bytes() == original, True)

            for binary, store, actor, op, before, after, source, dest in [
                (k, local, "alice", "from-k", "seed", "K 中文 🌏 中文", left, right),
                (aster, remote, "bob", "from-aster", "K 中文 🌏 中文", "Aster 返回", right, left),
            ]:
                change(binary, store, actor, op, before, after)
                msg = read(source, "outbound", "durable-update")["message"]
                check((msg["type"], msg["origin"]["operationId"]), ("update", op))
                send(dest, type="receive", operationId="deliver-" + op, message=msg)
                receipt = read(dest, "received")
                check((receipt["stateChanged"], receipt["duplicate"]), (True, False))
                check(call(k, "read", local)["content"], after)
                check(call(aster, "read", remote)["content"]["source"], after)
                for limit in ("1", "2"):
                    search = ["--find", "中文", "--limit", limit]
                    check(call(k, "find", local, *search), call(aster, "find", remote, *search))
                totals["updates"] += 1
            for proc in peers:
                send(proc, type="close")
                read(proc, "outbound-awareness", "disconnect")
                read(proc, "complete", "host-close")
                check(proc.wait(timeout=5), 0)
                check(pending[proc] + proc.stdout.read() + proc.stderr.read(), b"")
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
