"""Exchange Markdown updates and check durable effects in isolated KOffice and Aster stores."""
import argparse
import base64
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file


def snapshot(store):
    if store.is_file():
        return store.read_bytes()
    return {p.relative_to(store): p.read_bytes() for p in store.rglob("*") if p.is_file()}


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def check(actual, expected):
        if actual != expected:
            raise ValueError((actual, expected))
        totals["checks"] += 1

    def call(peer, cmd, *args, op=None, reject=False):
        binary, store, actor = peer
        identity = [] if op is None else [
            "--artifact-id", "doc", "--kind", "markdown", "--mode", "edit",
            "--actor-id", actor, "--operation-id", op,
        ]
        totals["koffice" if binary == k else "aster"] += 1
        return invoke(binary, "collab", cmd, store, *identity, *args, reject=reject)

    def vector(peer, data):
        return data["stateVectorBase64" if peer[0] == k else "stateVector"]

    def read(peer, expected):
        data = call(peer, "read")
        content = data["content"] if peer[0] == k else data["content"]["source"]
        check(content, expected)
        return vector(peer, data)

    def inspect(peer, client, expected):
        result = call(peer, "inspect")
        state = result["replica"] if peer[0] == k else result
        fields = ("artifactId", "kind", "mode", "actorId", "actorKind", "clientId")
        check([state["manifest"][f] for f in fields], ["doc", "markdown", "edit", peer[2], "human", client])
        check(vector(peer, state), read(peer, expected))
        return state

    with TemporaryDirectory(prefix="KOffice 副本 ") as folder:
        root = Path(folder)
        seed = (k, root / "seed.json", "initial")
        left = (k, root / "k.json", "alice")
        right = (aster, root / "aster", "bob")
        peers = ((left, 44), (right, 46))
        initial = root / "初始 更新.bin"
        current = root / "state.bin"
        stale = root / "stale.bin"
        stale.write_bytes(b"\x00")
        source = "中文🌍中文中文"

        def guarded(peer, cmd, op, before, after, *args, inline=False):
            sv = read(peer, before)
            current.write_bytes(base64.b64decode(sv, validate=True))
            use_file = cmd in ("mutate", "checkpoint") and not inline
            wrong = ["--if-state-vector-input", stale] if use_file else ["--if-state-vector", "AA=="]
            valid = ["--if-state-vector-input", current] if use_file else ["--if-state-vector", sv]
            original = snapshot(peer[1])
            error = call(peer, cmd, *args, *wrong, op=op, reject=True)
            check(error, "office.collaboration." + ("state_vector_drift" if peer[0] == k else "stale_state"))
            check(snapshot(peer[1]) == original, True)
            check(read(peer, before), sv)
            totals["staleRejected"] += 1
            receipt = call(peer, cmd, *args, *valid, op=op)
            check(receipt["replayed" if peer[0] == k else "duplicate"], False)
            check(read(peer, after), vector(peer, receipt))
            return receipt

        def change(peer, op, before, after):
            path = root / (op + ".json")
            mutation = dict(type="markdown-replace", expectedMarkdown=before, markdown=after)
            path.write_text(json.dumps(mutation, ensure_ascii=False), encoding="utf-8")
            guarded(peer, "mutate", op, before, after, "--mutation-input", path)

        call(seed, "create", "--client-id", "42", op="create")
        init = dict(type="markdown-replace", expectedMarkdown="", markdown=source)
        call(seed, "mutate", "--mutation", json.dumps(init), op="seed")
        call(seed, "diff", "--output", initial)
        for peer, client in peers:
            call(peer, "join", "--client-id", str(client), "--actor-kind", "human", "--input", initial, op="join")
            inspect(peer, client, source)

        for sender, receiver, op, after in (
            (left, right, "from-k", "中文🌍中文中文 K"),
            (right, left, "delete-only", ""),
            (right, left, "from-aster", "中文🌍中文中文 Aster"),
        ):
            change(sender, op, source, after)
            # A fresh operation ID must not resurrect the deleted initialization
            # or orphan a newer client's text on reloading a full snapshot.
            guarded(sender, "apply", "older-" + op, after, after, "--input", initial)
            current.write_bytes(base64.b64decode(read(receiver, source), validate=True))
            update = root / (op + ".bin")
            call(sender, "diff", "--state-vector-input", current, "--output", update)
            if op == "delete-only":
                # Yjs v1 omits all structs when only the delete set changed.
                check(update.read_bytes()[:1], b"\x00")
                check(update.stat().st_size > 2, True)
            guarded(receiver, "apply", "receive-" + op, source, after, "--input", update)
            offsets = [0, 4, 6] if after else []
            for limit in (1, 2, 3):
                args = ["--find", "中文", "--limit", str(limit)]
                result = call(left, "find", *args)
                check(result, call(right, "find", *args))
                check((result["matches"], result["truncated"]), (len(offsets), limit < len(offsets)))
                check([hit["indexUtf16"] for hit in result["result"]["matches"]], offsets[:limit])
            source = after
            totals["updates"] += 1

        for peer, client in peers:
            # Both replicas have converged. Check the inline guard and payload
            # independently of the file-based preconditions used above.
            text = source + " / inline"
            mutation = dict(type="markdown-replace", expectedMarkdown=source, markdown=text)
            guarded(peer, "mutate", "inline-edit", source, text, "--mutation", json.dumps(mutation), inline=True)
            guarded(peer, "checkpoint", "inline-checkpoint", text, text, inline=True)
            change(peer, "restore", text, source)
            for cmd in ("checkpoint", "leave"):
                receipt = guarded(peer, cmd, cmd, source, source)
                state = inspect(peer, client, source)
                if peer[0] == k:
                    check((state["sequence"], state["live"]), (receipt["sequence"], cmd != "leave"))
                else:
                    check((state["checkpointSequence"], state["updateCount"]), (receipt["sequence"], 0))
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
