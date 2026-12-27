"""Exercise PDF Yjs v1 fields, annotations and review records across fresh KOffice and Aster processes."""
import argparse
from base64 import b64decode, b64encode
from collections import Counter
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

from aster_mcp import server
from test_aster_cell_styles import invoke
from test_aster_replica import snapshot
from toolchain import ASTER_ROOT, ROOT, aster_office_baseline, sha256_file


def browser_seed():
    """Change only the obsolete namespace and protocol in the pinned test fixture."""
    lock = json.loads((ROOT / "verification/baseline/office.json").read_bytes())
    source = "crates/office/crates/core/src/collaboration/tests/pdf.rs"
    fixture = subprocess.check_output(["git", "--no-optional-locks", "-C", ASTER_ROOT, "show",
                                       lock["revision"] + ":" + source], timeout=30)
    match = re.search(rb'const YJS_PDF_UPDATE_BASE64: &str = "([^"]+)"', fixture)
    data = b64decode(match[1], validate=True) if match else b""
    if sha256(data).hexdigest() != "fefbe61832c903dc5117ed1e7bf11464d0b20477bb3b4f1daef9702f87a10293":
        raise ValueError("Review the pinned PDF seed before migrating its namespace")
    # In this specific update the affected lib0 strings all have one-byte lengths.
    for suffix in ("metadata", "collaboration", "bootstrap.initializers", "pdf.source",
                   "pdf.source-identities", "pdf.form-values.presence",
                   "pdf.form-values.order", "pdf.form-values.fields"):
        old = ("a3s.office." + suffix).encode()
        new = ("aster.office." + suffix).encode()
        data = data.replace(bytes([len(old)]) + old, bytes([len(new)]) + new)
    if b"a3s.office." in data:
        raise ValueError("Unconverted Office namespace")
    return data


def field(identifier, expected, value, **options):
    return dict(type="pdf-set-form-value", fieldId=identifier, expectedValue=expected, value=value, **options)


def review_actions():
    stamp = "2024-02-29T00:00:00.123Z"
    mark = dict(type="pdf-propose-redaction", proposalId="A", pageIndex=2, proposedAt=stamp,
                rects=[dict(left=-1.5, top=2.5, right=10.25, bottom=30)], reason='私人 "A"', text="名🌟")
    turn = dict(type="pdf-propose-page-rotation", pageOperationId="A", pageIndices=[2, 0],
                degrees=90, proposedAt=stamp)
    delete = dict(type="pdf-propose-page-deletion", pageOperationId="B", pageIndices=[0], proposedAt=stamp)
    order = dict(type="pdf-propose-page-reorder", pageOperationId="C", pageOrder=[2, 0, 1], proposedAt=stamp)
    approve = dict(type="pdf-decide-review", decisionId="yes", targetKind="redaction",
                   targetId="A", decision="approve", createdAt=stamp)
    reject = dict(approve, decisionId="no", targetKind="page-operation", decision="reject")
    return mark, turn, delete, order, approve, reject


def mcp_exchange(k, aster, root, seed, totals, check):
    with server(k, root, accept_rpc_errors=True) as local, server(aster, root, accept_rpc_errors=True) as foreign:
        def call(peer, method, **args):
            totals["mcp"] += 1
            store = root / ("review_k" if peer == local else "review_aster")
            if method in ("create", "mutate", "apply"):
                args.update(artifactId="fixture-pdf", kind="pdf", actorId="editor", mode="edit")
            if method == "read" and peer == local:
                args.update(projection=True)
            return peer("collaboration_" + method, store=str(store), **args)

        note = dict(id="new", pageIndex=0, type=3, contents="🌟1")
        add = dict(type="pdf-create-annotation", pageIndex=0, annotationId="new", annotation=note)
        patch = dict(type="pdf-update-annotation", annotationId="new", expectedAnnotation=note,
                     nextAnnotation=dict(note, contents="2"), search="1", indexUtf16=2)
        delete = dict(type="pdf-delete-annotation", annotationId="new", expectedSource="created",
                      expectedPageIndex=0, expectedType=3)
        mark, turn, _, order, approve, _ = review_actions()
        for client, peer in enumerate((local, foreign), 525):
            joined = call(peer, "create", clientId=client, operationId="join",
                          initialUpdateBase64=b64encode(seed.read_bytes()).decode("ascii"))
            check(joined["action"], "joined")
            before = call(peer, "read")
            for i, bad in enumerate((dict(add, pageIndex=-1), dict(delete, expectedSource="missing"),
                                     dict(mark, rects=[dict(mark["rects"][0], extra=True)]),
                                     dict(turn, degrees=65536), dict(order, pageOrder=[None]),
                                     dict(approve, decision="maybe"), dict(approve, createdAt=None))):
                refused = call(peer, "mutate", operationId=f"bad-{i}", mutation=bad)
                check(refused["code"], -32602)
            check(call(peer, "read"), before)
        for i, entry in enumerate((add, patch, delete, *review_actions())):
            sender, receiver = (local, foreign) if i % 2 == 0 else (foreign, local)
            before = call(receiver, "read")["stateVectorBase64"]
            receipt = call(sender, "mutate", operationId=f"change-{i}", mutation=entry)
            check(receipt["stateChanged"], True)
            check(receipt.get("caret"), dict(kind="pdf-annotation", annotationId="new") if i < 2 else None)
            diff = call(sender, "diff", stateVectorBase64=before)
            call(receiver, "apply", operationId=f"receive-{i}", updateBase64=diff["updateBase64"],
                 ifStateVectorBase64=before)
            current = call(receiver, "read")["content"]
            check(current, call(sender, "read")["content"])
            if i == 1:
                check(current["annotations"][0]["annotation"]["contents"], "🌟2")
            if i >= 2:
                check(current["annotations"], [])
                duplicate = call(receiver, "mutate", operationId=f"repeat-{i}", mutation=entry)
                check(duplicate["stateChanged"], False)
            totals["mcpDeltas"] += 1


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    if sha256_file(k) == sha256_file(aster):
        raise ValueError("Two distinct executables are required")
    totals = Counter()

    def check(actual, expected):
        if actual != expected:
            raise AssertionError((actual, expected))
        totals["checks"] += 1

    with TemporaryDirectory(prefix="KOffice PDF 副本 ") as folder:
        root = Path(folder)
        seed = root / "browser update.bin"
        seed.write_bytes(browser_seed())
        left, right = (k, root / "k.json"), (aster, root / "aster")

        def call(peer, command, *args, op=None, reject=False):
            app, store = peer
            identity = [] if op is None else [
                "--artifact-id", "fixture-pdf", "--kind", "pdf", "--mode", "edit",
                "--actor-id", "editor", "--operation-id", op,
            ]
            totals["koffice" if app == k else "aster"] += 1
            return invoke(app, "collab", command, store, *identity, *args, reject=reject)

        def read(peer):
            return call(peer, "read", *(["--projection"] if peer[0] == k else []))

        def compare():
            projection = read(right)["content"]
            check(read(left)["content"], projection)
            return projection

        def find(needle, limit=10):
            args = ["--find", needle, "--limit", str(limit)]
            hits = call(right, "find", *args)
            check(call(left, "find", *args), hits)
            return hits["result"]

        def exchange(sender, target, op, mutation):
            before = read(right)["stateVector"]
            change = root / (op + ".bin")
            request = json.dumps(mutation, ensure_ascii=False)
            receipt = call(sender, "mutate", "--mutation", request, op=op)
            check(receipt["stateChanged"], True)
            if mutation["type"] == "pdf-set-form-value":
                check(receipt["caret"], dict(kind="pdf-field", fieldId=mutation["fieldId"]))
                replay = call(sender, "mutate", "--mutation", request, op=op)
                check((replay["duplicate"], replay["sequence"]), (True, receipt["sequence"]))
            elif mutation["type"] in ("pdf-create-annotation", "pdf-update-annotation"):
                check(receipt["caret"], dict(kind="pdf-annotation", annotationId=mutation["annotationId"]))
                replay = call(sender, "mutate", "--mutation", request, op=op)
                check(replay["caret"], receipt["caret"])
                check(replay["duplicate"], True)
            else:
                check(receipt.get("caret"), None)
            call(sender, "diff", "--state-vector", before, "--output", change)
            # The recipient must already have the causal base for a partial update.
            check(0 < change.stat().st_size, True)
            call(target, "apply", "--input", change, op="receive-" + op)
            totals["deltas"] += 1
            return compare()

        # Valid wire updates may still disagree on a source or record identity.
        # Keep all string lengths fixed, changing just one of the redundant values.
        for label, old, new in (("pages", b'"pageCount":3', b'"pageCount":4'),
                                ("presence", b"Applicant.Name", b"Applicant.Null")):
            wrong = root / (label + ".bin")
            original = seed.read_bytes()
            check(old in original and len(old) == len(new), True)
            wrong.write_bytes(original.replace(old, new, 1))
            for client, binary in enumerate((k, aster), 300):
                peer = binary, root / f"{label}-{client}"
                call(peer, "join", "--input", wrong, "--client-id", str(client), op="join")
                before = snapshot(peer[1])
                projection = ["--projection"] if binary == k else []
                check(call(peer, "read", *projection, reject=True), "office.collaboration.content_invalid")
                check(call(peer, "find", "--find", "Ada", "--limit", "1", reject=True),
                      "office.collaboration.content_invalid")
                check(snapshot(peer[1]), before)

        for client, peer in enumerate((left, right), 185):
            call(peer, "join", "--client-id", str(client), "--input", seed, op="join")
        check(compare(), dict(kind="pdf", pageCount=3, annotations=[],
                              formFields=[dict(fieldId="Applicant.Name", value="Ada")]))
        check(find("Ada")["matches"], [dict(occurrence=1, text="Ada", fieldId="Applicant.Name", indexUtf16=0)])

        note = dict(id="note", pageIndex=1, type=3, contents="🌟Ada Ada", fontSize=12,
                    rect=dict(origin=dict(x=40, y=50), size=dict(width=220, height=36)))
        annotated = exchange(right, left, "note", dict(type="pdf-create-annotation", annotationId="note",
                                                       pageIndex=1, annotation=note))
        check(annotated["annotations"][0]["annotation"], note)
        page = find("Ada", 1)
        check((page["matchCount"], page["truncated"], len(page["matches"])), (2, True, 1))
        check(find("Ada")["matches"][1], dict(occurrence=2, text="Ada", annotationId="note",
                                             annotationType=3, pageIndex=1, indexUtf16=2))

        # Start both MCP processes from the same annotated snapshot, then
        # reopen their independently written stores through the respective CLIs.
        annotated_seed = root / "with note.bin"
        call(right, "diff", "--output", annotated_seed)
        expected_search = find("Ada", 2)
        edited = []
        for client, binary in enumerate((k, aster), 410):
            peer = binary, root / f"mcp-{client}"
            call(peer, "join", "--input", annotated_seed, "--client-id", str(client), op="join")
            with server(binary, root, accept_rpc_errors=True) as tool:
                def mcp(method, **args):
                    totals["mcp"] += 1
                    return tool("collaboration_" + method, store=str(peer[1]), **args)

                opts = {"projection": True} if binary == k else {}
                view = mcp("read", **opts)
                check((view["schema"], view["version"], view["artifactId"], view["artifactKind"], view["content"]),
                      ("aster.office.collaboration.projection", 4, "fixture-pdf", "pdf", annotated))
                check(mcp("find", find="Ada", limit=2)["result"], expected_search)
                actor = dict(actorId="editor", mode="edit", kind="pdf", artifactId="fixture-pdf")
                mutation = field("Applicant.Name", "Ada", "甲🌟")
                before = snapshot(peer[1])
                invalid = "office.collaboration.mutation_invalid"
                for i, (bad, code) in enumerate([
                    (dict(mutation, extra=True), -32602),
                    ({key: val for key, val in mutation.items() if key != "expectedValue"}, -32602),
                    (dict(mutation, search=False), -32602),
                    (dict(mutation, indexUtf16=2**32), -32602),
                    (dict(mutation, fieldId=" left"), invalid),
                    (dict(mutation, indexUtf16=0), invalid),
                    (dict(mutation, indexUtf16=0, search=""), invalid),
                ]):
                    failure = mcp("mutate", **actor, operationId=f"bad-{i}", mutation=bad)
                    check(failure["code"], code)
                    check(snapshot(peer[1]), before)
                receipt = mcp("mutate", **actor, operationId="replace", mutation=mutation)
                check(receipt["caret"], dict(kind="pdf-field", fieldId="Applicant.Name"))
                before = snapshot(peer[1])
                refused = mcp("mutate", **actor, operationId="stale", mutation=mutation)
                check(refused["code"], "office.collaboration.mutation_match_conflict")
                check(snapshot(peer[1]), before)
                check(mcp("read", **opts)["content"]["formFields"][0]["value"], "甲🌟")
            edited.append(read(peer)["content"])
        check(edited[0], edited[1])

        name = "Applicant.Name"
        for peer in (left, right):
            before = read(peer)
            same = call(peer, "mutate", "--mutation", json.dumps(field(name, "Ada", "Ada")), op="same")
            check((same["stateChanged"], same["sequence"]), (False, None))
            check(read(peer), before)
        exchange(left, right, "whole", field(name, "Ada", "甲🌟Ada Ada"))
        hit = find("Ada")["matches"][0]
        check(hit["indexUtf16"], 3)
        for i, (bad, error) in enumerate([
            (field(name, "Ada", "wrong"), "mutation_match_conflict"),
            (field(name, "甲🌟Ada Ada", "wrong", search="Ada", indexUtf16=2), "mutation_match_conflict"),
            (field(name, "甲🌟Ada Ada", "wrong", indexUtf16=3), "mutation_invalid"),
            (field(" left", "", "wrong"), "mutation_invalid"),
            (field(name, "甲🌟Ada Ada", "wrong", extra=True), "mutation_invalid"),
            (field("🌟" * 257, "", "wrong"), "mutation_invalid"),
            (dict(type="pdf-set-form-value", fieldId=name, value="wrong"), "mutation_invalid"),
        ]):
            for peer in (left, right):
                before = snapshot(peer[1])
                check(call(peer, "mutate", "--mutation", json.dumps(bad, ensure_ascii=False),
                           op="invalid-" + str(i), reject=True), "office.collaboration." + error)
                check(before, snapshot(peer[1]))

        changed = exchange(left, right, "span", field(hit["fieldId"], "甲🌟Ada Ada", "乙",
                                                     search=hit["text"], indexUtf16=hit["indexUtf16"]))
        check(changed["formFields"][0]["value"], "甲🌟乙 Ada")
        check(changed["annotations"], annotated["annotations"])
        identifier = '申请人."名字".' + "X" * 72
        exchange(left, right, "create", field(identifier, "", "第二项 Ada"))
        check([h.get("fieldId") for h in find("Ada")["matches"]], [name, identifier, None])
        final = exchange(right, left, "return", field(identifier, "第二项 Ada", ""))
        check(final["formFields"][-1], dict(fieldId=identifier, value=""))
        next_note = dict(note, contents="updated text")
        revised = exchange(right, left, "revise", dict(type="pdf-update-annotation", annotationId="note",
                                                       expectedAnnotation=note, nextAnnotation=next_note))
        check(revised["annotations"][0]["annotation"], next_note)
        check(find("updated")["matches"][0]["annotationId"], "note")
        final = exchange(right, left, "remove", dict(type="pdf-delete-annotation", annotationId="note",
                                                     expectedSource="created", expectedPageIndex=1, expectedType=3))
        check(final["annotations"], [])
        check(find("updated")["matches"], [])
        # Start the next record in KOffice so its claim, typed arrays and
        # independent object leaves are all checked by Aster's native reader.
        mark = dict(id='备注."B"🌟', pageIndex=2, type=3, contents="🌟read read",
                    rect=dict(origin=dict(x=1.23, y=22), size=dict(width=30.5, height=44)),
                    data={"\ue000": [True, 1e-7], "🌟": []}, extra={})
        create = dict(type="pdf-create-annotation", annotationId=mark["id"], pageIndex=2, annotation=mark)
        change = dict(type="pdf-update-annotation", annotationId=mark["id"],
                      expectedAnnotation=mark, nextAnnotation=dict(mark, contents="已阅"))
        remove = dict(type="pdf-delete-annotation", annotationId=mark["id"], expectedSource="created",
                      expectedPageIndex=2, expectedType=3)
        fresh = exchange(left, right, "mark", create)
        check(fresh["annotations"][0]["annotation"], mark)
        check(find("read")["matches"][0]["indexUtf16"], 2)
        for i, (bad, code) in enumerate([
            (dict(create, pageIndex=3, annotation=dict(mark, pageIndex=3)), "mutation_range_invalid"),
            (dict(create, annotation=dict(mark, type=13)), "mutation_invalid"),
            (dict(create, annotation=dict(mark, contents="new")), "mutation_match_conflict"),
            (dict(change, nextAnnotation=dict(mark, type=9)), "mutation_invalid"),
            (dict(change, nextAnnotation=dict(mark, extra={"": {}})), "mutation_invalid"),
            (dict(change, indexUtf16=2), "mutation_invalid"),
            (dict(change, search="read", indexUtf16=1), "mutation_match_conflict"),
            (dict(change, search="changed", indexUtf16=2), "mutation_match_conflict"),
            (dict(remove, expectedSource="base"), "mutation_match_conflict"),
            (dict(remove, expectedPageIndex=1), "mutation_match_conflict"),
        ]):
            for peer in (left, right):
                before = snapshot(peer[1])
                check(call(peer, "mutate", "--mutation", json.dumps(bad, ensure_ascii=False),
                           op=f"invalid-note-{i}", reject=True), "office.collaboration." + code)
                check(snapshot(peer[1]), before)

        moved = dict(mark, rect=dict(mark["rect"], origin=dict(x=12, y=22)))
        exchange(right, left, "shift", dict(change, nextAnnotation=moved))
        span = dict(change, search="read", indexUtf16=2)
        span["nextAnnotation"]["rect"] = dict(mark["rect"], origin=dict(x=1.23, y=9))
        span["nextAnnotation"].pop("extra")
        merged = exchange(left, right, "patch", span)
        after = dict(moved, contents="🌟已阅 read", rect=dict(moved["rect"], origin=dict(x=12, y=9)))
        after.pop("extra")
        check(merged["annotations"][0]["annotation"], after)
        for peer in (left, right):
            before = snapshot(peer[1])
            stale = dict(change, nextAnnotation=dict(mark, rect=dict(mark["rect"], origin=dict(x=25, y=22))))
            check(call(peer, "mutate", "--mutation", json.dumps(stale), op="stale-note", reject=True),
                  "office.collaboration.mutation_match_conflict")
            check(snapshot(peer[1]), before)
        final = exchange(left, right, "tombstone", remove)
        check(final["annotations"], [])
        for peer in (left, right):
            for i, repeat in enumerate([remove, create]):
                unchanged = call(peer, "mutate", "--mutation", json.dumps(repeat), op=f"nochange-{i}")
                check(unchanged["stateChanged"], False)
            check(read(peer)["content"], final)
        mark, turn, deletion, order, approve, reject = review_actions()
        for i, entry in enumerate(review_actions()):
            sender, receiver = (left, right) if i % 2 == 0 else (right, left)
            check(exchange(sender, receiver, f"review-{i}", entry), final)
            # These records are intentionally outside the read projection.
            same = call(receiver, "mutate", "--mutation", json.dumps(entry), op=f"duplicate-{i}")
            check(same["stateChanged"], False)
        for i, (bad, code) in enumerate([
            (dict(mark, pageIndex=3), "mutation_range_invalid"),
            (dict(mark, proposedAt="2023-02-29T00:00:00.123Z"), "mutation_invalid"),
            (dict(mark, rects=[dict(mark["rects"][0], left=11)]), "mutation_invalid"),
            (dict(mark, reason="edited"), "mutation_match_conflict"),
            (dict(turn, degrees=360), "mutation_invalid"),
            (dict(turn, pageIndices=[1, 1]), "mutation_invalid"),
            (dict(deletion, pageIndices=[1, 2, 0]), "mutation_range_invalid"),
            (dict(order, pageOrder=[0, 1]), "mutation_range_invalid"),
            (dict(approve, targetId="absent", decisionId="new"), "mutation_match_conflict"),
            (dict(approve, decisionId="again"), "mutation_match_conflict"),
            (dict(reject, decision="approve"), "mutation_match_conflict"),
        ]):
            for peer in (left, right):
                before = snapshot(peer[1])
                check(call(peer, "mutate", "--mutation", json.dumps(bad),
                           op=f"invalid-review-{i}", reject=True), "office.collaboration." + code)
                check(snapshot(peer[1]), before)
        full = root / "checkpoint.bin"
        call(left, "diff", "--output", full)
        reopened = aster, root / "fresh"
        call(reopened, "join", "--input", full, "--client-id", "187", op="reload")
        check(read(reopened)["content"], final)
        for i, entry in enumerate(review_actions()):
            same = call(reopened, "mutate", "--mutation", json.dumps(entry), op=f"reload-{i}")
            check(same["stateChanged"], False)
        mcp_exchange(k, aster, root, seed, totals, check)
    return dict(totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
