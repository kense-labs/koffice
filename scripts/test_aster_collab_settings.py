"""Cross-check Word document options and deletion-only updates in CLI and MCP."""
import argparse
from base64 import b64encode
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from aster_mcp import server
from test_aster_cell_styles import invoke
from test_aster_collab_presentation import string, uint
from test_aster_replica import snapshot
from toolchain import ROOT, aster_office_baseline, sha256_file


def seed(bad_color=False):
    """Minimal ProseMirror XML and two options in one Yjs v1 client update."""
    items = []

    def add(tag, parent, data, key=None):
        ref = b"\1" + string(parent) if isinstance(parent, str) else b"\0" + uint(78) + uint(parent)
        items.append(bytes([tag | (32 if key else 0)]) + ref + (string(key) if key else b"") + data)

    def field(parent, key, value):
        add(8, parent, b"\1" + (b"w" + string(value) if isinstance(value, str) else value), key)

    for key, value in dict(protocol="aster.office.collaboration", version=b"}\1", artifactId="fixture-document",
                           kind="document", initialized=b"x").items():
        field("aster.office.metadata", key, value)
    field("aster.office.bootstrap.initializers", None, "78:fixture")
    add(7, "aster.office.document.content", b"\3" + string("documentSection"))
    add(7, 6, b"\3" + string("paragraph"))
    add(7, 7, b"\6")
    add(4, 8, string("合同 🌟"))
    field(7, "paragraphId", "00000001")
    field(7, "textId", "00000002")
    field(6, "id", "section-1")
    field("aster.office.document.options", "pageColor", b"x" if bad_color else "#F8FAFC")
    field("aster.office.document.options", "trackChanges", b"x")
    return b"\1" + uint(len(items)) + uint(78) + b"\0" + b"".join(items) + b"\0"


def color(value):
    return dict(type="document-set-page-color", pageColor=value)


def tracking(value):
    return dict(type="document-set-track-changes", trackChanges=value)


CLEAR_COLOR = dict(type="document-clear-page-color")
CLEAR_TRACKING = dict(type="document-clear-track-changes")

INVALID = (
    color(1), color(None), tracking("false"), tracking(0),
    dict(type="document-set-track-changes"), dict(type="document-set-page-color"),
    dict(CLEAR_COLOR, pageColor=""), dict(CLEAR_TRACKING, trackChanges=False), dict(color("x"), extra=True),
)


def verify_mcp(root, k, aster, initial, counts, check):
    encoded = b64encode(seed()).decode("ascii")
    with server(k, root, accept_rpc_errors=True) as local, server(aster, root, accept_rpc_errors=True) as foreign:
        def actor(peer):
            name = "local" if peer == local else "foreign"
            return dict(store=str(root / ("mcp " + name)), actorId=name, mode="edit",
                        kind="document", artifactId="fixture-document")

        def call(peer, method, **args):
            counts["mcpKoffice" if peer == local else "mcpAster"] += 1
            return peer("collaboration_" + method, **args)

        def read(peer):
            flags = dict(projection=True) if peer == local else {}
            return call(peer, "read", store=actor(peer)["store"], **flags)

        for client, peer in enumerate((local, foreign), 401):
            response = call(peer, "create", **actor(peer), operationId="join", clientId=client, initialUpdateBase64=encoded)
            check(response["action"], "joined")
            check(read(peer)["content"], initial)
            path = Path(actor(peer)["store"])
            before = snapshot(path)
            for index, mutation in enumerate(INVALID):
                failure = call(peer, "mutate", **actor(peer), operationId=f"bad-{index}", mutation=mutation)
                check(failure["code"], -32602)
                check(snapshot(path), before)

        for i, (sender, receiver, mutation, shade, tracking_value) in enumerate([
            (local, foreign, color(""), "", True),
            (foreign, local, tracking(False), "", False),
            (local, foreign, CLEAR_TRACKING, "", None),
            (foreign, local, CLEAR_COLOR, None, None),
            (local, foreign, tracking(True), None, True),
            (foreign, local, color("#abcdef"), "#abcdef", True),
        ]):
            target = read(receiver)["stateVectorBase64"]
            version = read(sender)["stateVectorBase64"]
            reply = call(sender, "mutate", **actor(sender), operationId=f"edit-{i}",
                         ifStateVectorBase64=version, mutation=mutation)
            check(reply["stateChanged"], True)
            check(reply.get("caret"), None)
            if mutation in (CLEAR_COLOR, CLEAR_TRACKING):
                check(reply["stateVectorBase64"], version)
            delta = call(sender, "diff", store=actor(sender)["store"], stateVectorBase64=target)
            call(receiver, "apply", **actor(receiver), operationId=f"receive-{i}",
                 ifStateVectorBase64=target, updateBase64=delta["updateBase64"])
            expected = dict(initial, pageColor=shade, trackChanges=tracking_value)
            for peer in (sender, receiver):
                check(read(peer)["content"], expected)
            counts["mcpUpdates"] += 1


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    if sha256_file(k) == sha256_file(aster):
        raise ValueError("Two distinct executables are required")
    counts = Counter()

    def check(actual, expected):
        if actual != expected:
            raise AssertionError((actual, expected))
        counts["checks"] += 1

    with TemporaryDirectory(prefix="Word 协作选项 ") as folder:
        root = Path(folder)
        source = root / "initial.bin"
        source.write_bytes(seed())
        left, right = (k, root / "local.json"), (aster, root / "foreign")

        def call(peer, action, *args, op=None, reject=False):
            app, path = peer
            identity = [] if op is None else [
                "--artifact-id", "fixture-document", "--kind", "document", "--mode", "edit",
                "--actor-id", "editor", "--operation-id", op,
            ]
            counts["koffice" if app == k else "aster"] += 1
            return invoke(app, "collab", action, path, *identity, *args, reject=reject)

        def read(peer):
            return call(peer, "read", *(["--projection"] if peer[0] == k else []))

        def edit(peer, op, mutation, reject=False):
            return call(peer, "mutate", "--mutation", json.dumps(mutation, ensure_ascii=False), op=op, reject=reject)

        for client, peer in enumerate((left, right), 301):
            call(peer, "join", "--client-id", str(client), "--input", source, op="join")
        initial = read(right)["content"]
        check(read(left)["content"], initial)
        check((initial["plainText"], initial["pageColor"], initial["trackChanges"]), ("合同 🌟", "#F8FAFC", True))
        for i, bad in enumerate(INVALID):
            for peer in (left, right):
                before = snapshot(peer[1])
                check(edit(peer, f"reject-{i}", bad, reject=True), "office.collaboration.mutation_invalid")
                check(snapshot(peer[1]), before)

        # Independent concurrent writes must not replace the other map entry.
        base = read(right)["stateVector"]
        for peer, mutation, name in [(left, color("#101828"), "shade"), (right, tracking(False), "off")]:
            receipt = edit(peer, name, mutation)
            check(receipt["stateChanged"], True)
            check(receipt.get("caret"), None)
            check(edit(peer, name, mutation)["duplicate"], True)
            call(peer, "diff", "--state-vector", base, "--output", root / name)
        for peer, name in [(left, "off"), (right, "shade")]:
            call(peer, "apply", "--input", root / name, op="sync-" + name)
            check(read(peer)["content"], dict(initial, pageColor="#101828", trackChanges=False))
            counts["deltas"] += 1

        for i, (sender, peer, mutation, shade, tracked) in enumerate([
            (left, right, CLEAR_TRACKING, "#101828", None),
            (right, left, CLEAR_COLOR, None, None),
            (left, right, color(""), "", None),
            (right, left, tracking(True), "", True),
            (left, right, color(' 主题"🌟" '), ' 主题"🌟" ', True),
            (right, left, color("#F8FAFC"), "#F8FAFC", True),
        ]):
            vector = read(peer)["stateVector"]
            path = root / f"delta-{i}.bin"
            before = read(sender)["stateVector"]
            result = edit(sender, f"edit-{i}", mutation)
            check(result["stateChanged"], True)
            if mutation in (CLEAR_TRACKING, CLEAR_COLOR):
                check(read(sender)["stateVector"], before)
            call(sender, "diff", "--state-vector", vector, "--output", path)
            call(peer, "apply", "--input", path, op=f"apply-{i}")
            counts["deltas"] += 1
            expected = dict(initial, pageColor=shade, trackChanges=tracked)
            for replica in (sender, peer):
                check(read(replica)["content"], expected)
                repeat = edit(replica, f"unchanged-{i}", mutation)
                check(repeat["stateChanged"], False)
                check(repeat.get("sequence"), None)
                check(edit(replica, f"unchanged-{i}", mutation)["duplicate"], True)

        for i, (sender, receiver) in enumerate(((left, aster), (right, k))):
            full = root / f"full-{i}.bin"
            call(sender, "diff", "--output", full)
            joined = receiver, root / f"fresh-{i}"
            call(joined, "join", "--input", full, "--client-id", str(350 + i), op="reload")
            check(read(joined)["content"], initial)

        corrupt = root / "bad.bin"
        corrupt.write_bytes(seed(bad_color=True))
        for i, peer in enumerate(((k, root / "broken.json"), (aster, root / "broken"))):
            call(peer, "join", "--input", corrupt, "--client-id", str(360 + i), op="join")
            before = snapshot(peer[1])
            for j, mutation in enumerate((CLEAR_COLOR, color("x"))):
                check(edit(peer, f"reject-{j}", mutation, reject=True), "office.collaboration.content_invalid")
                check(snapshot(peer[1]), before)
        verify_mcp(root, k, aster, initial, counts, check)
    return dict(counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
