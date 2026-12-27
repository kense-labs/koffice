"""Merge real spreadsheet edits in both arrival orders and reopen each result."""
import argparse
from base64 import b64decode
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from test_aster_cell_styles import invoke
from test_aster_collab_sheet import EMPTY_SHEET, SHEET, set_cell
from toolchain import ROOT, aster_office_baseline, sha256_file


def deletion_ranges(raw):
    # A diff against the full state vector has no insertions. Yrs and Yjs
    # can serialize the same DeleteSet with clients in different orders.
    wire = iter(raw)

    def integer():
        value = 0
        for shift in range(0, 56, 7):
            b = next(wire)
            value |= (b & 127) << shift
            if b < 128:
                return value
        raise ValueError("Oversize lib0 integer")

    if integer() != 0:
        raise AssertionError("Unexpected insertions after synchronization")
    result = []
    for _ in range(integer()):
        client = integer()
        for _ in range(integer()):
            result.append((client, integer(), integer()))
    if next(wire, None) is not None:
        raise AssertionError("Trailing bytes in DeleteSet")
    return sorted(result)


def exercise(cli, reference):
    koffice, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(p) for p in (koffice, aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("Two distinct programs are required")
    scope = ["--artifact-id", "fixture-spreadsheet", "--kind", "spreadsheet",
             "--mode", "edit", "--actor-id", "writer"]
    counts = Counter()

    def check(label, actual, expected):
        if actual != expected:
            raise AssertionError((case, label, str(actual)[:400], str(expected)[:400]))
        counts["checks"] += 1

    def call(app, store, action, *args, op=None, reject=False):
        counts["aster" if app == aster else "koffice"] += 1
        identity = [*scope, "--operation-id", op] if op else []
        return invoke(app, "collab", action, store, *args, *identity, reject=reject)

    def join(app, name, source, client):
        store = root / (name + ".store")
        call(app, store, "join", "--input", source, "--client-id", str(client), op="join")
        return store

    def view(app, store):
        projected = ["--projection"] if app == koffice else []
        error = case == "delete-write"
        row = call(app, store, "read", *projected, reject=error)
        if error:
            check("orphaned cell", row, "office.collaboration.content_invalid")
            return row
        return row["content"]["sheets"][0]["cells"]

    def inspect(app, store):
        row = call(app, store, "inspect")
        return row["documentStateSha256"], row["stateVector"]

    with TemporaryDirectory(prefix="KOffice 并发 ") as tmp:
        for case in ("same-cell", "distinct", "replace", "same-text", "delete-write"):
            root = Path(tmp) / case
            root.mkdir()
            original = root / "empty.bin"
            original.write_bytes(b64decode(EMPTY_SHEET, validate=True))
            setup = join(aster, "setup", original, 75)
            previous = None
            if case not in ("same-cell", "distinct"):
                previous = dict(v="before")
                call(aster, setup, "mutate", "--mutation", json.dumps(set_cell(1, 3, None, previous)), op="seed")
            seed = root / "base.bin"
            call(aster, setup, "diff", "--output", seed)
            _, initial = inspect(aster, setup)
            edits = []
            for i, app in enumerate((aster, koffice)):
                writer = join(app, f"writer-{i}", seed, (151, 65)[i])
                col = 3 + i if case == "distinct" else 3
                value = dict(v="相同" if case == "same-text" else ("甲", "乙")[i])
                mutation = set_cell(1, col, previous, value)
                if case == "delete-write" and i == 0:
                    mutation = dict(type="spreadsheet-delete-cell", sheetId=SHEET, row=1, column=col,
                                    expectedCell=previous)
                call(app, writer, "mutate", "--mutation", json.dumps(mutation), op="edit")
                wire = root / f"edit-{i}.bin"
                call(app, writer, "diff", "--state-vector", initial, "--output", wire)
                edits.append(wire)
            reference_state = None
            for app, other in ((aster, koffice), (koffice, aster)):
                for first in range(2):
                    name = f"{app.name}-{first}"
                    peer = join(app, name, seed, 201)
                    for i in (first, 1 - first):
                        call(app, peer, "apply", "--input", edits[i], op=f"apply-{i}")
                    current = inspect(app, peer)
                    cells = view(app, peer)
                    delta = root / (name + ".delta")
                    call(app, peer, "diff", "--state-vector", current[1], "--output", delta)
                    state = (current, cells, deletion_ranges(delta.read_bytes()))
                    if reference_state is None:
                        reference_state = state
                    check(name, state, reference_state)
                    full = root / (name + ".bin")
                    call(app, peer, "diff", "--output", full)
                    reader = join(other, name + "-reopen", full, 202)
                    check(name + " reopened", (inspect(other, reader), view(other, reader)), (current, cells))
                    counts["reopened"] += 1
    return dict(hashes=hashes, **counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
