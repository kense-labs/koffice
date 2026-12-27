"""Compare the logical contents of fresh, imported and re-encoded replicas."""
import argparse
from base64 import b64decode
from collections import Counter
from hashlib import sha256
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from test_aster_cell_styles import invoke
from test_aster_collab_document import browser_seed
from test_aster_collab_pdf import browser_seed as pdf_seed
from test_aster_collab_presentation import seed
from test_aster_collab_sheet import EMPTY_SHEET
from test_aster_replica import snapshot
from toolchain import ROOT, aster_office_baseline, sha256_file


STATE_FIELDS = (
    "manifest", "metadata", "metadataFieldsPresent", "metadataComplete",
    "bootstrapInitializerCount", "bootstrapValid", "rootNames", "stateVector",
    "stateVectorSha256", "stateVectorEntries", "documentStateSha256", "pendingUpdates",
)


def exercise(cli, reference):
    koffice, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(p) for p in (koffice, aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("Two distinct programs are required")
    counts = Counter()

    def call(app, action, store, *args):
        counts["koffice" if app == koffice else "aster"] += 1
        return invoke(app, "collab", action, store, *args)

    def check(key, actual, expected):
        if actual != expected:
            raise AssertionError((key, str(actual)[:350], str(expected)[:350]))
        counts["checks"] += 1

    def identity(kind, artifact):
        return ["--artifact-id", artifact, "--kind", kind, "--mode", "edit", "--actor-id", "writer"]

    def compare(key, kind, artifact, binary=None):
        source = root / (key + ".bin")
        action, extra = "create", []
        if binary is not None:
            source.write_bytes(binary)
            action, extra = "join", ["--input", source]
        scope = identity(kind, artifact)
        stores = []
        for app in (aster, koffice):
            path = root / (key + "-" + app.name + ".store")
            call(app, action, path, *scope, "--operation-id", action, "--client-id", "552", *extra)
            original = snapshot(path)
            row = call(app, "inspect", path)
            check(key + " inspect read-only", snapshot(path), original)
            check(key + " vector", sha256(b64decode(row["stateVector"], validate=True)).hexdigest(),
                  row["stateVectorSha256"])
            if app == koffice:
                for field in STATE_FIELDS:
                    check(key + " compatibility " + field, row["replica"][field], row[field])
                check(key + " compacted", (row["checkpointSequence"], row["updateCount"], row["updateBytes"]),
                      (row["currentSequence"], 0, 0))
            stores.append((path, row))
        native, local = stores[0][1], stores[1][1]
        for field in STATE_FIELDS:
            check(key + " " + field, local[field], native[field])
        counts["replicas"] += 1
        if binary is None:
            return
        # Re-encode with KOffice and let the independent engine decode the
        # result. The wire payload may be split into a different item count.
        exported = root / (key + "-out.bin")
        reopened = root / (key + "-reopened.store")
        # A nonempty remote vector forces a fresh encoding. Client 99 is
        # absent from these inputs, so the delta includes every item.
        check(key + " writer", 99 in {r["clientId"] for r in native["stateVectorEntries"]}, False)
        call(koffice, "diff", stores[1][0], "--state-vector", "AWMB", "--output", exported)
        call(aster, "join", reopened, *scope, "--operation-id", "join",
             "--input", exported, "--client-id", "552")
        again = call(aster, "inspect", reopened)
        for field in STATE_FIELDS:
            check(key + " reopened " + field, again[field], native[field])
        counts["reopened"] += 1

    with TemporaryDirectory(prefix="KOffice 状态 ") as tmp:
        root = Path(tmp)
        for kind in ("markdown", "document", "spreadsheet", "presentation", "pdf"):
            compare(kind + "-empty", kind, "fixture-" + kind)

        writer, update = root / "writer", root / "markdown.seed"
        scope = identity("markdown", "fixture-markdown")
        call(koffice, "create", writer, *scope, "--operation-id", "create", "--client-id", "691")
        change = dict(type="markdown-replace", expectedMarkdown="", markdown="文档🌟\r\n😀")
        call(koffice, "mutate", writer, *scope, "--operation-id", "m1", "--mutation", json.dumps(change))
        call(koffice, "diff", writer, "--output", update)
        for kind, binary in (("markdown", update.read_bytes()), ("document", browser_seed()),
                             ("pdf", pdf_seed()), ("presentation", seed()),
                             ("spreadsheet", b64decode(EMPTY_SHEET, validate=True))):
            compare(kind + "-live", kind, "fixture-" + kind, binary)
        for suffix in ("-formatting", "-numbering", "-paragraph-formatting", "-complex"):
            artifact = "fixture-complex-document" if suffix == "-complex" else "fixture-document" + suffix
            compare("document" + suffix, "document", artifact, browser_seed(suffix))
    return dict(hashes=hashes, **counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
