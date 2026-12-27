"""Check native Document projection, search and Yjs v1 exchange with pinned Aster."""
import argparse
from base64 import b64decode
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


SEEDS = {
    "-complex": "88faf2d513415ed24f1e7dc1ecf21e5f6eec884109d41bf341a75999c69b73e1",
    "": "2727a8b3299940354ead64bf9fbc5d476d87fa39ec576b58965cdf399ce16001",
    "-formatting": "520e06256d4ec8fa11f839e976ffb65200190297103ef743b5e77d97ed9813ee",
    "-numbering": "8004d98bee7de591f4119abcff8f0b61887c2038dd9076c89a90d39a1c8d8150",
    "-paragraph-formatting": "7be7d155580337d6ce8dbcfe5ac31916d6b2b05b01278011ed2fc9bd29209ada",
}


def browser_seed(suffix=""):
    """The obsolete a3s.office roots are not visible to the current protocol."""
    lock = json.loads((ROOT / "verification/baseline/office.json").read_bytes())
    source = (f"crates/office/tests/fixtures/browser-document{suffix}-change-update.base64"
              if suffix else "crates/office/crates/core/src/collaboration/tests.rs")
    if suffix == "-complex":
        source = "crates/office/crates/core/src/collaboration/tests/document_structure.rs"
    fixture = subprocess.check_output(["git", "--no-optional-locks", "-C", ASTER_ROOT, "show",
                                       lock["revision"] + ":" + source], timeout=30)
    if suffix == "-complex":
        fixture = re.search(rb'const YJS_COMPLEX_DOCUMENT_UPDATE_BASE64: &str = "([^"]+)"', fixture)[1]
    elif not suffix:
        fixture = re.search(rb'const YJS_DOCUMENT_UPDATE_BASE64: &str = "([^"]+)"', fixture)[1]
    data = b64decode(fixture.strip(), validate=True)
    if sha256(data).hexdigest() != SEEDS[suffix]:
        raise ValueError("Review the pinned document fixture before migrating the namespace")
    # These exact samples use one-byte lengths for the root and protocol strings.
    for name in ("metadata", "bootstrap.initializers", "collaboration", "document.content",
                 "document.options", "document.record-claims", "document.change-decisions",
                 "document.change-decision-order"):
        old, new = ("a3s.office." + name).encode(), ("aster.office." + name).encode()
        data = data.replace(bytes([len(old)]) + old, bytes([len(new)]) + new)
    if b"a3s.office." in data:
        raise ValueError("Incomplete namespace migration")
    return data


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    if sha256_file(k) == sha256_file(aster):
        raise ValueError("Two distinct executables are required")
    totals = Counter()

    def check(actual, expected):
        if actual != expected:
            raise AssertionError((actual, expected))
        totals["checks"] += 1

    with TemporaryDirectory(prefix="KOffice 文档协作 ") as folder:
        root = Path(folder)
        artifact = "fixture-document"
        left, right = (k, root / "k.json"), (aster, root / "aster")

        def call(peer, command, *args, op=None, reject=False, aid=artifact, mode="edit"):
            app, store = peer
            identity = [] if op is None else [
                "--artifact-id", aid, "--kind", "document", "--mode", mode,
                "--actor-id", "editor", "--operation-id", op,
            ]
            totals["koffice" if app == k else "aster"] += 1
            return invoke(app, "collab", command, store, *identity, *args, reject=reject)

        def read(peer, reject=False):
            return call(peer, "read", *(["--projection"] if peer[0] == k else []), reject=reject)

        def compare(first=left, second=right):
            projection = read(second)["content"]
            check(read(first)["content"], projection)
            return projection

        def find(needle, limit=10, first=left, second=right):
            args = ["--find", needle, "--limit", str(limit)]
            hits = call(second, "find", *args)
            check(call(first, "find", *args), hits)
            return hits["result"]

        def exchange(sender, target, op, mutation):
            before = read(target)["stateVector"]
            change = root / (op + ".bin")
            request = json.dumps(mutation, ensure_ascii=False)
            receipt = call(sender, "mutate", "--mutation", request, op=op)
            check(receipt["stateChanged"], True)
            if mutation["type"] == "document-splice":
                check(receipt["caret"], caret)
            replay = call(sender, "mutate", "--mutation", request, op=op)
            check((replay["duplicate"], replay["sequence"]), (True, receipt["sequence"]))
            call(sender, "diff", "--state-vector", before, "--output", change)
            check(change.stat().st_size > 2, True)
            call(target, "apply", "--input", change, op="receive-" + op)
            totals["deltas"] += 1
            return compare()

        seed = root / "browser update.bin"
        seed.write_bytes(browser_seed())
        for client, peer in enumerate((left, right), 185):
            call(peer, "join", "--client-id", str(client), "--input", seed, op="join")
        initial = compare()
        check(initial["plainText"], "Hello 😀 world")
        check(initial["paragraphs"][0]["endUtf16"], 14)
        check(find("world")["matches"][0]["indexUtf16"], 9)
        check(find("l", 1)["truncated"], True)
        check(find("missing")["matches"], [])
        for suffix in ("-formatting", "-numbering", "-paragraph-formatting"):
            path = root / (suffix + ".bin")
            path.write_bytes(browser_seed(suffix))
            peers = (k, root / ("k" + suffix)), (aster, root / ("a" + suffix))
            for client, peer in enumerate(peers, 210):
                call(peer, "join", "--client-id", str(client), "--input", path,
                     op="join", aid=artifact + suffix)
            projected = compare(*peers)
            check(projected["changeDecisions"][0]["changeKind"], suffix[1:])
            find("a", 1, *peers)
        wrong = root / "invalid.bin"
        wrong.write_bytes(seed.read_bytes().replace(b"00000002", b"80000000", 1))
        for client, binary in enumerate((k, aster), 240):
            peer = binary, root / f"invalid-{client}"
            call(peer, "join", "--client-id", str(client), "--input", wrong, op="join")
            before = snapshot(peer[1])
            check(read(peer, reject=True), "office.collaboration.content_invalid")
            check(snapshot(peer[1]), before)

        anchor = dict(paragraphId="00000001", textId="00000002")
        splice = dict(type="document-splice", **anchor, indexUtf16=6, deleteUtf16=2,
                      expectedSlice="😀", insert="甲🌟")
        caret = dict(kind="document", **anchor, indexUtf16=9)
        anchored = dict(type="document-replace-text", **anchor, indexUtf16=6, search="😀",
                        replacement="甲🌟", expectedMatches=1)
        expected_find = find("😀")
        edited = []
        for client, binary in enumerate((aster, k), 410):
            peer = binary, root / f"mcp-{client}"
            call(peer, "join", "--input", seed, "--client-id", str(client), op="join")
            with server(binary, root, accept_rpc_errors=True) as tool:
                def mcp(method, **args):
                    totals["mcp"] += 1
                    return tool("collaboration_" + method, store=str(peer[1]), **args)

                opts = {"projection": True} if binary == k else {}
                check(mcp("read", **opts)["content"], initial)
                check(mcp("find", find="😀", limit=10)["result"], expected_find)
                actor = dict(actorId="editor", mode="edit", kind="document", artifactId=artifact)
                before = snapshot(peer[1])
                for i, (bad, code) in enumerate([

                    (dict(anchored, extra=True), -32602),
                    (dict(anchored, indexUtf16=-1), -32602),
                    (dict(anchored, search=False), -32602),
                    (dict(anchored, indexUtf16=7), "office.collaboration.mutation_match_conflict"),
                    (dict(anchored, textId="00000004"), "office.collaboration.mutation_match_conflict"),
                ]):
                    failure = mcp("mutate", **actor, operationId=f"bad-{i}", mutation=bad)
                    check(failure["code"], code)
                    check(snapshot(peer[1]), before)
                if binary == aster:
                    check(mcp("mutate", **actor, operationId="unsupported", mutation=splice)["code"], -32602)
                    check(snapshot(peer[1]), before)
                receipt = mcp("mutate", **actor, operationId="replace", mutation=anchored)
                check(receipt["stateChanged"], True)
                check(mcp("read", **opts)["content"]["plainText"], "Hello 甲🌟 world")
            edited.append(read(peer)["content"])
        check(edited[0], edited[1])

        # MCP splice is an extension. Use the original CLI as its reference.
        other = aster, root / "native splice"
        extra = k, root / "extended splice"
        for client, peer in enumerate((other, extra), 490):
            call(peer, "join", "--input", seed, "--client-id", str(client), op="join")
        native = call(other, "mutate", "--mutation", json.dumps(splice, ensure_ascii=False), op="splice")
        with server(k, root, accept_rpc_errors=True) as tool:
            actual = tool("collaboration_mutate", store=str(extra[1]), **actor, operationId="splice", mutation=splice)
            totals["mcp"] += 1
            check(actual["caret"], native["caret"])
        compare(extra, other)

        replace = dict(type="document-replace-text", search="😀", replacement="Z", expectedMatches=1)
        for i, (bad, code) in enumerate([
            (dict(splice, expectedSlice="ab"), "mutation_match_conflict"),
            (dict(splice, indexUtf16=7), "mutation_range_invalid"),
            (dict(splice, paragraphId="00000009"), "mutation_target_missing"),
            (dict(replace, indexUtf16=7), "mutation_match_conflict"),
            (dict(replace, expectedMatches=2), "mutation_match_conflict"),
            (dict(replace, occurrence=0), "mutation_invalid"),
        ]):
            for peer in (right, left):
                before = snapshot(peer[1])
                check(call(peer, "mutate", "--mutation", json.dumps(bad, ensure_ascii=False),
                           op=f"reject-{i}", reject=True), "office.collaboration." + code)
                check(snapshot(peer[1]), before)

        spliced = exchange(left, right, "splice", splice)
        check(spliced["plainText"], edited[0]["plainText"])
        check(spliced["paragraphs"][0]["textId"], "00000002")
        check(edited[0]["paragraphs"][0]["textId"], "00000003")
        hit = find("甲🌟")["matches"][0]
        revised = exchange(right, left, "replace", dict(replace, **anchor, occurrence=1,
                                                       indexUtf16=hit["indexUtf16"], search=hit["text"]))
        check(revised["paragraphs"][0]["textId"], "00000003")
        final = exchange(left, right, "paragraph", dict(type="document-replace-paragraph",
                         paragraphId="00000001", expectedTextId="00000003", expectedText="Hello Z world",
                         replacement="完成 ✨ 文档"))
        check(final["plainText"], "完成 ✨ 文档")
        check(find("文档")["matches"][0]["textId"], "00000004")
        full = root / "checkpoint.bin"
        call(left, "diff", "--output", full)
        reopened = aster, root / "fresh"
        call(reopened, "join", "--input", full, "--client-id", "187", op="reload")
        check(read(reopened)["content"], final)
        review_mutations(root, seed, k, aster, call, read, compare, check, totals)
    return dict(totals)


def review_mutations(root, seed, k, aster, call, read, compare, check, totals):
    """Produce native review marks on both sides. The other editor opens the actual delta."""
    when = "2026-08-17T10:00:00.000Z"
    selection = dict(paragraphId="00000001", expectedTextId="00000002", startUtf16=6,
                     endUtf16=8, expectedText="😀", author="审阅者", createdAt=when)
    comment = dict(selection, type="document-comment-create", commentId="c1", text="核对表情 ✓")
    reply = dict(type="document-comment-reply", commentId="c1", replyId="r1", text="已确认",
                 author="同事", createdAt=when)
    resolve = dict(type="document-comment-set-resolved", commentId="c1", resolved=True)
    remove = dict(type="document-comment-delete", commentId="c1")
    propose = dict(selection, type="document-suggestion-create", replacement="地球🌟",
                   insertionId="insert", deletionId="delete")
    matches = [dict(id=key, kind=kind, expectedActorId="editor", expectedAuthor="审阅者",
                    expectedCreatedAt=when, expectedText=text)
               for key, kind, text in (("delete", "deletion", "😀"), ("insert", "insertion", "地球🌟"))]
    decide = dict(type="document-suggestion-decide", suggestions=matches,
                  decidedBy="编辑", decidedAt="2026-08-17T10:01:00.000Z")

    def peer(binary, client, role):
        item = binary, root / f"review-{client}"
        call(item, "join", "--input", seed, "--client-id", str(client), op="join", mode=role)
        return item

    def mutate(item, role, command, change, error=None):
        before = snapshot(item[1]) if error else None
        result = call(item, "mutate", "--mutation", json.dumps(change, ensure_ascii=False),
                      mode=role, op=command, reject=bool(error))
        if error:
            check(result, "office.collaboration." + error)
            check(snapshot(item[1]), before)
        elif change["type"] == "document-splice":
            check(result["caret"], dict(kind="document", paragraphId="00000001", textId="00000002", indexUtf16=7))
        else:
            check(result.get("caret"), None)
        return result

    def sync(sender, recipient, label):
        delta = root / (label + ".bin")
        call(sender, "diff", "--state-vector", read(recipient)["stateVector"], "--output", delta)
        call(recipient, "apply", "--input", delta, op="apply-" + label)
        totals["deltas"] += 1
        return compare(sender, recipient)

    for offset, (source, target) in enumerate(((aster, k), (k, aster))):
        base = 550 + offset * 10
        writer, reader = peer(source, base, "comment"), peer(target, base + 1, "edit")
        mutate(writer, "comment", "invalid-date", dict(comment, createdAt="2026-02-29T00:00:00.000Z"),
               "mutation_invalid")
        mutate(writer, "comment", "surrogate", dict(comment, startUtf16=7), "mutation_range_invalid")
        mutate(writer, "comment", "add", comment)
        mutate(writer, "comment", "collision", dict(comment, text="另一个"), "mutation_identity_conflict")
        mutate(writer, "comment", "reply", reply)
        mutate(writer, "comment", "resolve", resolve)
        check(mutate(writer, "comment", "resolved-again", resolve)["stateChanged"], False)
        view = sync(writer, reader, f"discussion-{base}")
        note = view["comments"][0]
        check((note["resolved"], note["replies"][0]["text"], note["anchors"][0]["text"]),
              (True, "已确认", "😀"))
        check(view["paragraphs"][0]["replaceable"], False)
        # Replacing from outside the marked range leaves a detached, readable comment.
        edit = peer(target, 700 + offset, "edit")
        sync(writer, edit, f"original-comment-{base}")
        mutate(edit, "edit", "detach", dict(type="document-replace-text", search="Hello 😀",
                                              expectedMatches=1, replacement="你好"))
        detached = read(edit)["content"]["comments"][0]
        check((detached["detached"], detached["anchors"]), (True, []))
        mutate(writer, "comment", "remove-reply", dict(remove, replyId="r1"))
        check(sync(writer, reader, f"reply-{base}")["comments"][0]["replies"], [])
        mutate(writer, "comment", "remove", remove)
        empty = sync(writer, reader, f"comment-{base}")
        check(empty["comments"], [])
        check(empty["paragraphs"][0]["replaceable"], True)
        mutate(writer, "comment", "missing", remove, "mutation_match_conflict")

        writer = peer(source, base + 2, "suggest")
        mutate(writer, "suggest", "wrong-id", dict(propose, deletionId=None), "mutation_invalid")
        mutate(writer, "suggest", "bad-range", dict(propose, startUtf16=7, endUtf16=9), "mutation_range_invalid")
        mutate(writer, "suggest", "propose", propose)
        check(mutate(writer, "suggest", "same", propose)["stateChanged"], False)
        for branch, decision in enumerate(("accept", "reject")):
            editor = peer(target, base + 3 + branch * 2, "edit")
            mirror = peer(source, base + 4 + branch * 2, "edit")
            slug = f"{decision}-{base}"
            live = sync(writer, editor, slug + "-suggest")
            check(live["plainText"], "Hello 😀地球🌟 world")
            check([item["placements"][0]["startUtf16"] for item in live["suggestions"]], [6, 8])
            mutate(editor, "edit", "forbidden", propose, "mutation_forbidden")
            action = dict(decide, decision=decision)
            stale = [matches[0], dict(matches[1], expectedText="stale")]
            mutate(editor, "edit", "stale-batch", dict(action, suggestions=stale), "mutation_match_conflict")
            mutate(editor, "edit", "decide", action)
            check(mutate(editor, "edit", "again", action)["stateChanged"], False)
            opposite = "reject" if decision == "accept" else "accept"
            mutate(editor, "edit", "conflict", dict(action, decision=opposite), "mutation_identity_conflict")
            final = sync(editor, mirror, slug + "-review")
            check(final["suggestions"], [])
            check([item["decision"] for item in final["changeDecisions"]], [decision, decision])
            check(final["paragraphs"][0]["textId"], "00000003")
            check(final["plainText"], "Hello 地球🌟 world" if decision == "accept" else "Hello 😀 world")
        inside = peer(target, 702 + offset, "edit")
        sync(writer, inside, f"original-suggestion-{base}")
        mutate(inside, "edit", "typed", dict(type="document-splice", paragraphId="00000001", textId="00000002",
                                             indexUtf16=6, deleteUtf16=2, expectedSlice="😀", insert="改"))
        check([s["text"] for s in read(inside)["content"]["suggestions"]], ["改", "地球🌟"])
        adjacent = dict(propose, startUtf16=8, endUtf16=8, expectedText="", deletionId=None,
                        insertionId="adjacent", replacement="Z")
        mutate(writer, "suggest", "adjacent", adjacent)
        editor = peer(target, base + 8, "edit")
        view = sync(writer, editor, f"adjacent-{base}")
        check([(item["id"], item["text"]) for item in view["suggestions"]],
              [("delete", "😀"), ("adjacent", "Z"), ("insert", "地球🌟")])
        mutate(editor, "edit", "partial", dict(decide, decision="accept"))
        retained = sync(editor, peer(source, base + 9, "edit"), f"partial-{base}")
        check(retained["plainText"], "Hello Z地球🌟 world")
        check([item["id"] for item in retained["suggestions"]], ["adjacent"])

        space = peer(source, 710 + offset * 3, "suggest")
        mutate(space, "suggest", "space", dict(propose, startUtf16=5, endUtf16=6, expectedText=" ",
                                                replacement="", insertionId=None))
        editor = peer(target, 711 + offset * 3, "edit")
        sync(space, editor, f"space-{base}")
        mutate(editor, "edit", "accept-space", dict(decide, decision="accept",
                                                     suggestions=[dict(matches[0], expectedText=" ")]))
        checked = sync(editor, peer(source, 712 + offset * 3, "edit"), f"accept-space-{base}")
        check(checked["plainText"], "Hello😀 world")
        check(checked["changeDecisions"][0]["text"], " ")
        item = peer(source, base + 7, "comment")
        with server(source, root, accept_rpc_errors=True) as tool:
            actor = dict(store=str(item[1]), actorId="editor", kind="document",
                         mode="comment", artifactId="fixture-document")
            before = snapshot(item[1])
            bad = tool("collaboration_mutate", **actor, operationId="invalid", mutation=dict(comment, extra=True))
            check(bad["code"], -32602)
            check(snapshot(item[1]), before)
            result = tool("collaboration_mutate", **actor, operationId="add", mutation=comment)
            check(result["stateChanged"], True)
            opts = {"projection": True} if source == k else {}
            view = tool("collaboration_read", store=str(item[1]), **opts)
            check(view["content"]["comments"][0]["text"], "核对表情 ✓")
            totals["mcp"] += 3
        check(read(item)["content"], view["content"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
