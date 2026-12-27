"""Exercise scoped binary receipt, y-sync framing and output protection."""
import argparse
import base64
from collections import Counter
from hashlib import sha256
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from aster_mcp import server
from test_aster_cell_styles import invoke
from test_aster_collab_sheet import EMPTY_SHEET, SHEET, set_cell
from test_aster_replica import snapshot
from toolchain import ROOT, aster_office_baseline, sha256_file


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    counts = Counter()
    identity = dict(actorId="alice", artifactId="fixture-spreadsheet", kind="spreadsheet")
    options = dict(actorId="--actor-id", artifactId="--artifact-id", kind="--kind", mode="--mode")

    def check(label, actual, expected):
        if actual != expected:
            raise AssertionError((binary.name, label, str(actual)[:300], str(expected)[:300]))
        counts["checks"] += 1

    def direct(exe, method, *args, op=None, mode="edit", reject=False, **scope):
        counts["koffice" if exe == k else "aster"] += 1
        flags = []
        if op:
            flags.extend(["--operation-id", op])
            for key, value in dict(identity, mode=mode, **scope).items():
                flags.extend([options[key], value])
        return invoke(exe, "collab", method, *args, *flags, reject=reject)

    def run(root, tool):
        local = binary == k
        seed = root / "初始.bin"
        source = root / "source"
        delta = root / "change.bin"
        message = root / "消息.bin"
        step1 = root / "request.bin"
        step2 = root / "response.bin"
        seed.write_bytes(base64.b64decode(EMPTY_SHEET, validate=True))
        joined = direct(aster, "join", source, "--client-id", "61", "--input", seed, op="join")
        initial = joined["replica"]["stateVector"]
        cell = dict(v="金额", m="金额")
        direct(aster, "mutate", source, "--mutation", json.dumps(set_cell(2, 4, None, cell)), op="first")
        direct(aster, "diff", source, "--state-vector", initial, "--output", delta)
        change = base64.b64encode(delta.read_bytes()).decode("ascii")
        checksum = sha256_file(delta)

        def rpc(method, op, **extra):
            counts["mcpKoffice" if local else "mcpAster"] += 1
            args = dict(identity, mode=role, store=str(store), operationId=op)
            args.update(extra)
            return tool("collaboration_" + method, **args)

        def assert_rejected(label, code, send):
            before = snapshot(store)
            check(label, send(), "office.collaboration." + code)
            check(label + " preserved", snapshot(store) == before, True)

        def projection():
            flags = ["--projection"] if local else []
            state = direct(binary, "read", store, *flags)
            check("cells", state["content"]["sheets"], [dict(sheetId=SHEET, cells=[dict(row=2, column=4, cell=cell)])])
            return state["stateVector"]

        def verify_receipt(result, duplicate, state, operation):
            check("receipt", (result["operationId"], result["duplicate"], result["stateChanged"],
                              result["updateSha256"], result["checkpointed"]),
                  (operation, duplicate, True, checksum, False))
            check("vector", result.get("stateVector", result.get("stateVectorBase64")), state)
            check("vector digest", result["stateVectorSha256"], sha256(base64.b64decode(state)).hexdigest())

        for role in ("view", "comment", "suggest", "edit"):
            store = root / (role + ".store")
            direct(binary, "join", store, "--client-id", "62", "--input", seed, mode=role, op="join")
            if role == "view":
                for method, args, path, field in (
                    ("encode-update", ["--input", delta], message, "message"),
                    ("sync-step1", [store], step1, "message"),
                    ("handle-message", [store, "--input", step1], step2, "response"),
                ):
                    inline = direct(binary, method, *args)
                    file = direct(binary, method, *args, "--output", path)
                    check(method + " output", (file["output"], file[field + "Base64"]), (str(path), None))
                    check(method + " wire", base64.b64decode(inline[field + "Base64"], validate=True), path.read_bytes())
                    if method != "encode-update":
                        check(method + " digest", file[field + "Sha256"], sha256_file(path))
                    if local:
                        assert_rejected(method, "output_exists",
                                        lambda: direct(binary, method, *args, "--output", store, reject=True))
                    path.write_bytes(b"preserve")
                    check(method + " overwrite", direct(binary, method, *args, "--output", path, reject=True),
                          "office.collaboration.output_exists")
                    check(method + " preserved", path.read_bytes(), b"preserve")
                    path.unlink()
                    direct(binary, method, *args, "--output", path)
                assert_rejected("step1 identity", "sync_message_invalid",
                                lambda: direct(binary, "handle-message", store, "--input", step1, op="bad",
                                               mode=role, reject=True))
                assert_rejected("missing identity", "sync_identity_required",
                                lambda: direct(binary, "handle-message", store, "--input", message, reject=True))
                if local:
                    # Reject an unused output path before changing the store.
                    assert_rejected("update output", "usage",
                                    lambda: direct(k, "handle-message", store, "--input", message, "--output", step2,
                                                   op="bad-output", mode=role, reject=True))

            for override, code in ((dict(actorId="bob"), "actor_mismatch"), (dict(kind="document"), "kind_mismatch"),
                                   (dict(artifactId="other"), "artifact_mismatch"),
                                   (dict(mode="edit" if role != "edit" else "view"), "mode_mismatch")):
                flags = {"mode": role, **override}
                for method, args in (("apply", ["--input", delta]), ("handle-message", ["--input", message]),
                                     ("checkpoint", []), ("leave", [])):
                    assert_rejected(method, code, lambda: direct(binary, method, store, *args, op="bad",
                                                                 reject=True, **flags))
                for method, args in (("apply", dict(updateBase64=change)), ("checkpoint", {}), ("checkpoint", dict(leave=True))):
                    assert_rejected(method, code, lambda: rpc(method, "bad", **args, **override).get("code"))

            if role in ("comment", "edit"):
                written = rpc("apply", "receive", updateBase64=change, ifStateVectorBase64=initial)
                replay = direct(binary, "apply", store, "--input", delta, "--if-state-vector", initial,
                                mode=role, op="receive")
            else:
                written = direct(binary, "apply", store, "--input", delta, "--if-state-vector", initial,
                                 mode=role, op="receive")
                replay = rpc("apply", "receive", updateBase64=change, ifStateVectorBase64=initial)
            current = projection()
            verify_receipt(written, False, current, "receive")
            verify_receipt(replay, True, current, "receive")
            check("original sequence", replay["sequence"], written["sequence"])
            assert_rejected("changed precondition", "operation_conflict",
                            lambda: rpc("apply", "receive", updateBase64=change, ifStateVectorBase64=current).get("code"))
            check("checkpoint", rpc("checkpoint", "cp", ifStateVectorBase64=current)["duplicate"], False)
            assert_rejected("checkpoint retry", "operation_conflict", lambda: rpc("checkpoint", "cp").get("code"))
            check("leave", rpc("checkpoint", "leave", leave=True, ifStateVectorBase64=current)["duplicate"], False)
            assert_rejected("leave retry", "operation_conflict", lambda: rpc("checkpoint", "leave", leave=True).get("code"))
            check("checkpoint state", projection(), current)

            store = root / (role + "-messages.store")
            direct(binary, "join", store, "--client-id", "63", "--input", seed, mode=role, op="join")
            for frame, kind in ((step2, "sync-step2"), (message, "update")):
                reply = direct(binary, "handle-message", store, "--input", frame, op=kind, mode=role)
                check("type", (reply["kind"], reply["responseBase64"]), (kind, None))
                check("applied", reply["apply"]["stateChanged"], kind == "update")
            verify_receipt(reply["apply"], False, projection(), "update")
            replay = rpc("apply", "update", updateBase64=change)
            verify_receipt(replay, True, current, "update")
            if role == "edit":
                # Both clients and clocks in this seed use one-byte varints.
                raw = base64.b64decode(current, validate=True)
                check("two compact clocks", (len(raw), raw[0], max(raw) < 128), (5, 2, True))
                reversed_guard = base64.b64encode(raw[:1] + raw[3:] + raw[1:3]).decode("ascii")
                more = root / "more.bin"
                direct(aster, "mutate", source, "--mutation", json.dumps(set_cell(5, 4, None, dict(v="B"))),
                       op="write-more")
                direct(aster, "diff", source, "--output", more)
                written = direct(binary, "apply", store, "--input", more, "--if-state-vector", reversed_guard, op="more")
                check("more changed", (written["stateChanged"], written["duplicate"]), (True, False))
                more64 = base64.b64encode(more.read_bytes()).decode("ascii")
                for guard in (reversed_guard, current):
                    original = snapshot(store)
                    retry = rpc("apply", "more", updateBase64=more64, ifStateVectorBase64=guard)
                    check("reordered replay", (retry["duplicate"], retry["sequence"], retry["updateSha256"]),
                          (True, written["sequence"], sha256_file(more)))
                    check("reordered preserved", snapshot(store) == original, True)
                # Pure Yjs deletions update the document without advancing clocks.
                drop = root / "delete.bin"
                delete = dict(type="spreadsheet-delete-cell", sheetId=SHEET, row=5, column=4, expectedCell=dict(v="B"))
                direct(aster, "mutate", source, "--mutation", json.dumps(delete), op="delete-cell")
                direct(aster, "diff", source, "--state-vector", written["stateVector"], "--output", drop)
                check("deletion only", drop.read_bytes()[0], 0)
                removed = rpc("apply", "delete", updateBase64=base64.b64encode(drop.read_bytes()).decode("ascii"))
                check("deleted", (removed["stateChanged"], removed["duplicate"], removed["updateSha256"]),
                      (True, False, sha256_file(drop)))
                check("unchanged clocks", projection(), written["stateVector"])


    for binary in (aster, k):
        with TemporaryDirectory(prefix="KOffice 同步 ") as home, server(binary, Path(home)) as tool:
            run(Path(home), tool)
    return dict(hashes=hashes, **counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
