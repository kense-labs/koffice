"""Check durable checkpoint and leave receipts across both CLI and MCP retries."""
import argparse
from base64 import b64decode
from hashlib import sha256
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from aster_mcp import server
from test_aster_cell_styles import invoke
from test_aster_collab_sheet import EMPTY_SHEET, set_cell
from test_aster_replica import snapshot
from toolchain import ROOT, aster_office_baseline, sha256_file


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    identity = dict(actorId="alice", mode="edit", artifactId="fixture-spreadsheet", kind="spreadsheet")

    def check(label, actual, expected):
        if actual != expected:
            raise AssertionError((binary.name, label, actual, expected))

    def direct(cmd, op, *args):
        return invoke(binary, "collab", cmd, store, "--operation-id", op, "--actor-id", identity["actorId"],
                      "--mode", identity["mode"], "--artifact-id", identity["artifactId"], "--kind", identity["kind"], *args)

    def state():
        replica = invoke(binary, "collab", "read", store)
        return replica["stateVectorBase64" if local else "stateVector"]

    def receipt(cmd, via_mcp, original=None):
        op = cmd + '-"中文"'
        replay = original is not None
        if replay:
            before = snapshot(store)
            prior = store.stat()
        if via_mcp:
            result = tool("collaboration_checkpoint", **identity, store=str(store), operationId=op, leave=cmd == "leave")
        else:
            result = direct(cmd, op)
        if replay:
            check("same bytes", before == snapshot(store), True)
            if local:
                after = store.stat()
                check("no replacement", (after.st_ino, after.st_mtime_ns), (prior.st_ino, prior.st_mtime_ns))
            check("original sequence", result["sequence"], original)
        expected = cmd if local else {"checkpoint": "checkpointed", "leave": "left"}[cmd]
        check("receipt", (result["action"], result["operationId"], result["duplicate"]), (expected, op, replay))
        check("current vector", result["stateVectorBase64" if via_mcp else "stateVector"], current)
        check("digest", result["stateVectorSha256"], sha256(b64decode(current, validate=True)).hexdigest())
        if local:
            check("KOffice fields", (result["stateVectorBase64"], result["stateVector"], result["replayed"], result["live"]),
                  (current, current, replay, cmd == "checkpoint" and not replay))
        return result["sequence"]

    for binary in (aster, k):
        local = binary == k
        with TemporaryDirectory(prefix="KOffice 检查点 ") as tmp, server(binary, Path(tmp)) as tool:
            root = Path(tmp)
            seed, store = root / "表格.bin", root / "副本"
            seed.write_bytes(b64decode(EMPTY_SHEET, validate=True))
            direct("join", "join", "--client-id", "53", "--input", seed)
            current = state()
            first = receipt("checkpoint", False)
            cell = set_cell(2, 4, None, dict(v="甲", m="甲"))
            written = direct("mutate", "edit", "--mutation", json.dumps(cell))
            old, current = current, state()
            check("mutation advanced state", old != current, True)
            last = receipt("leave", True)
            check("sequence", (first + 1, written["sequence"] + int(local)), (written["sequence"], last))
            next_seq = direct("checkpoint", "later")["sequence"]
            check("checkpoint sequence", next_seq, last + int(local))
            for via_mcp in (True, False):
                receipt("checkpoint", via_mcp, first)
                receipt("leave", via_mcp, last)
    return dict(hashes=hashes, receipts=14, retries=8)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
