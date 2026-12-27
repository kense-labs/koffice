"""Check durable spreadsheet receipts and permissions across CLI and MCP."""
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


def digest(encoded):
    return sha256(base64.b64decode(encoded, validate=True)).hexdigest()


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    counts = Counter()
    native = {}

    def check(label, actual, expected):
        if actual != expected:
            raise AssertionError((program.name, label, str(actual)[:400], str(expected)[:400]))
        counts["checks"] += 1

    def run(root, tool):
        seed = root / "初始 表格.bin"
        seed.write_bytes(base64.b64decode(EMPTY_SHEET, validate=True))
        local = program == k
        owner = "alice"
        actor = dict(actorId=owner, artifactId="fixture-spreadsheet", kind="spreadsheet", mode="edit")
        put = set_cell(2, 4, None, dict(v="甲", m="甲"))
        first = dict(put)
        del first["expectedCell"]
        second = set_cell(3, 4, None, dict(v=42))

        def rpc(method, **params):
            counts["mcpKoffice" if local else "mcpAster"] += 1
            return tool("collaboration_" + method, store=str(store), **params)

        def direct(method, *args, op=None, user=owner, mode="edit", reject=False):
            counts["koffice" if local else "aster"] += 1
            ident = [] if op is None else [
                "--operation-id", op, "--actor-id", user, "--mode", mode, "--kind", actor["kind"],
                "--artifact-id", actor["artifactId"],
            ]
            return invoke(program, "collab", method, store, *ident, *args, reject=reject)

        def join(mode):
            joined = direct("join", "--client-id", "53", "--actor-kind", "agent", "--input", seed,
                            op="join", mode=mode)
            check("join", joined["action"], "joined")
            return joined["replica"]["stateVectorBase64" if local else "stateVector"]

        def edit(mcp, op, mutation, guard=None, user=owner, mode="edit", error=None):
            before = snapshot(store) if error else None
            if mcp:
                params = dict(actor, operationId=op, actorId=user, mode=mode, mutation=mutation)
                if guard is not None:
                    params["ifStateVectorBase64"] = guard
                response = rpc("mutate", **params)
                result = response.get("code") if error else response
            else:
                flags = [] if guard is None else ["--if-state-vector", guard]
                result = direct("mutate", "--mutation", json.dumps(mutation, ensure_ascii=False), *flags,
                                op=op, user=user, mode=mode, reject=bool(error))
            if error:
                check(op, result, "office.collaboration." + error)
                check(op + " unchanged", snapshot(store) == before, True)
            return result

        def read(expected):
            direct_result = direct("read", *(["--projection"] if local else []))
            mcp_result = rpc("read", **({"projection": True} if local else {}))
            cells = [dict(row=change["row"], column=change["column"], cell=change["nextCell"])
                     for change in expected]
            for result in (direct_result, mcp_result):
                check("cells", result["content"], dict(kind="spreadsheet", sheets=[dict(sheetId=SHEET, cells=cells)]))
            vector = direct_result["stateVector"]
            check("vector", mcp_result["stateVectorBase64"], vector)
            check("vector digest", mcp_result["stateVectorSha256"], digest(vector))
            check("current sequence", direct_result["sequence"], mcp_result["sequence"])
            return vector, direct_result["sequence"]

        def update_hash(op, prior):
            path = root / (op + ".bin")
            direct_delta = direct("diff", "--state-vector", prior, "--output", path)
            remote_delta = rpc("diff", stateVectorBase64=prior)
            raw = path.read_bytes()
            check(op + " wire", base64.b64decode(remote_delta["updateBase64"], validate=True), raw)
            actual = sha256(raw).hexdigest()
            for response in (direct_delta, remote_delta):
                check(op + " delta", (response["updateSha256"], response["updateBytes"]), (actual, len(raw)))
            return actual

        def receipt(value, op, change, duplicate, vector, seq, update_sha):
            check(op + " action", (value["action"], value["operationId"], value["duplicate"]),
                  ("mutated", op, duplicate))
            check(op + " effect", (value["stateChanged"], value["sequence"], value["checkpointed"]),
                  (True, seq, False))
            check(op + " caret", value["caret"], dict(kind="spreadsheet", sheetId=SHEET,
                                                       row=change["row"], column=change["column"]))
            check(op + " update", value["updateSha256"], update_sha)
            check(op + " state", value.get("stateVector", value.get("stateVectorBase64")), vector)
            check(op + " digest", value["stateVectorSha256"], digest(vector))

        for mode in ("view", "comment", "suggest"):
            store = root / (mode + ".store")
            vector = join(mode)
            for mcp in (False, True):
                edit(mcp, "forbidden", put, mode=mode, error="mutation_forbidden")
                edit(mcp, "identity", put, mode=mode, user="bob", error="actor_mismatch")
                edit(mcp, "mode", put, error="mode_mismatch")
            check("restricted vector", read([])[0], vector)
            sealed = direct("checkpoint", op="seal", mode=mode)
            check("restricted checkpoint", sealed["action"], "checkpoint" if local else "checkpointed")
            check("sealed state", read([]), (vector, sealed["sequence"]))

        store = root / "编辑.store"
        start = join("edit")
        check("initial", read([])[0], start)
        for mcp in (False, True):
            edit(mcp, "different-actor", first, start, user="bob", error="actor_mismatch")
            edit(mcp, "different-mode", first, start, mode="view", error="mode_mismatch")
        written = edit(False, "first", first, start)
        current, seq = read([put])
        first_sha = update_hash("first", start)
        receipt(written, "first", put, False, current, seq, first_sha)
        # Only the typed envelope is reorderable. nextCell is user JSON
        # whose field order is part of the persisted operation identity.
        reordered = dict(reversed(list(first.items())))
        for mcp, equivalent in ((True, reordered), (False, put)):
            duplicate = edit(mcp, "first", equivalent, start)
            receipt(duplicate, "first", put, True, current, seq, first_sha)
        for mcp in (False, True):
            edit(mcp, "first", first, start, user="bob", error="actor_mismatch")
            edit(mcp, "first", first, start, mode="view", error="mode_mismatch")
            edit(mcp, "first", dict(put, nextCell=dict(v="乙", m="乙")), start, error="operation_conflict")
            edit(mcp, "first", first, current, error="operation_conflict")
            edit(mcp, "first", first, error="operation_conflict")
            edit(mcp, "stale", second, start, error="state_vector_drift" if local else "stale_state")

        changed = edit(True, "second", second, current)
        latest, seq2 = read([put, second])
        second_sha = update_hash("second", current)
        receipt(changed, "second", second, False, latest, seq2, second_sha)
        check("separate deltas", first_sha != second_sha, True)
        check("one more update", seq2, seq + 1)
        receipt(edit(False, "first", put, start), "first", put, True, latest, seq, first_sha)
        unchanged = dict(second, expectedCell=second["nextCell"])
        noop = edit(False, "unchanged", unchanged, latest)
        check("no change", (noop["stateChanged"], noop["sequence"], noop["duplicate"]), (False, None, False))
        check("no-op delta", noop["updateSha256"], update_hash("unchanged", latest))
        check("no-op state", read([put, second]), (latest, seq2))
        checkpoint = rpc("checkpoint", **actor, operationId="checkpoint", ifStateVectorBase64=latest)
        check("checkpoint", (checkpoint["action"], checkpoint["duplicate"], checkpoint["stateVectorBase64"]),
              ("checkpoint" if local else "checkpointed", False, latest))
        after, saved_seq = read([put, second])
        check("checkpoint read", (after, saved_seq), (latest, checkpoint["sequence"]))
        replay = direct("checkpoint", "--if-state-vector", latest, op="checkpoint")
        check("checkpoint replay", (replay["replayed" if local else "duplicate"], replay["sequence"]),
              (True, saved_seq))
        receipt(edit(True, "first", reordered, start), "first", put, True, latest, seq, first_sha)
        receipt(edit(False, "second", second, current), "second", second, True, latest, seq2, second_sha)
        check("duplicate sequence", read([put, second]), (latest, saved_seq))
        for mcp in (False, True):
            edit(mcp, "first", dict(put, nextCell=dict(m="甲", v="甲")), start, error="operation_conflict")
            edit(mcp, "second", dict(second, nextCell=dict(v=42.0)), current, error="operation_conflict")

        inspected = direct("inspect")
        remote = rpc("inspect")
        for state, vector_key in ((inspected, "stateVector"), (remote, "stateVectorBase64")):
            check("inspect vector", state[vector_key], latest)
            check("inspect digest", state["stateVectorSha256"], digest(latest))
            check("inspect sequence", state["currentSequence"], saved_seq)
            for key, value in dict(actor, actorKind="agent", clientId=53).items():
                check("manifest " + key, state["manifest"][key], value)
            for key, value in dict(kind="spreadsheet", artifactId=actor["artifactId"], initialized=True).items():
                check("metadata " + key, state["metadata"][key], value)
            check("checkpoint state", (state["checkpointSequence"], state["updateCount"], state["updateBytes"]),
                  (saved_seq, 0, 0))
            check("bootstrap", (state["metadataComplete"], state["bootstrapValid"], state["metadataFieldsPresent"],
                                state["bootstrapInitializerCount"], state["pendingUpdates"]), (True, True, 5, 1, False))
            for key in ("manifest", "metadata", "currentSequence", "stateVectorSha256", "stateVectorEntries",
                        "documentStateSha256", "rootNames", "operationCount"):
                check("inspect " + key, state[key], inspected[key])
                if local:
                    check("legacy " + key, state["replica"][key], state[key])
            if local:
                check("legacy vector", state["replica"]["stateVectorBase64"], latest)
        # The same seed, client and edits produce the same logical document
        # even when replicas count checkpoint and initialization differently.
        for key in ("manifest", "metadata", "stateVectorEntries", "rootNames", "documentStateSha256"):
            if local:
                check("native " + key, inspected[key], native[key])
            else:
                native[key] = inspected[key]

    for program in (aster, k):
        with TemporaryDirectory(prefix="KOffice 回执 ") as home, server(program, Path(home)) as tool:
            run(Path(home), tool)
    return dict(hashes=hashes, **counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
