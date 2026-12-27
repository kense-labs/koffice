"""Exchange presentation updates between two independent local replicas."""

import argparse
from base64 import b64encode
from collections import Counter
import json
import os
from pathlib import Path
import tempfile

from aster_mcp import server
from test_aster_cell_styles import invoke
from test_aster_replica import snapshot
from toolchain import ROOT, aster_office_baseline, sha256_file


def uint(value):
    out = bytearray()
    while value >= 128:
        out.append(128 | (value & 127))
        value >>= 7
    out.append(value)
    return bytes(out)


def string(value):
    data = value.encode("utf-8")
    return uint(len(data)) + data


def seed(claimed_type="text", second_slide=False):
    """Small Yjs v1 scene with repeated IDs across containers and no external fixtures."""
    items = []

    def add(parent, key, tag, body):
        ref = b"\1" + string(parent) if isinstance(parent, str) else b"\0" + uint(77) + uint(parent)
        info = tag | (32 if key else 0)
        items.append(bytes([info]) + ref + (string(key) if key else b"") + body)
        return len(items) - 1

    def encode(field):
        if isinstance(field, str):
            return b"w" + string(field)
        if isinstance(field, bool):
            return b"x" if field else b"y"
        if field is None:
            return b"~"
        if isinstance(field, list):
            return b"u" + uint(len(field)) + b"".join(map(encode, field))
        if isinstance(field, int) and 0 <= field < 64:
            return b"}" + bytes([field])
        raise ValueError(field)

    def value(parent, key, field):
        return add(parent, key, 8, b"\1" + encode(field))

    def canonical(data):
        return json.dumps(data, ensure_ascii=False, sort_keys=True, separators=(",", ":"))

    for key, field in dict(protocol="aster.office.collaboration", version=1,
                           artifactId="fixture-presentation", kind="presentation", initialized=True).items():
        value("aster.office.metadata", key, field)
    value("aster.office.bootstrap.initializers", None, "77:fixture")
    for kind in ("layout", "master", "slide"):
        name = kind + "-1"
        root = "aster.office.presentation." + kind
        container = add(root + "s", name, 7, b"\1")
        if kind != "slide" or not second_slide:
            value(root + "-order", None, name)
        value(container, "id", name)
        elements = add(container, "elements", 7, b"\1")
        order = add(container, "elementOrder", 7, b"\0")
        element = add(elements, "title", 7, b"\1")
        value(order, None, "title")
        fields = dict(id="title", type="text", x=1, y=2, width=32, height=16, text="🌟测试测试",
                      fontSize=16, color="#172033", fill="transparent", bold=True, align="left", extra=[False, None])
        for key, field in fields.items():
            value(element, key, field)
        if kind == "slide":
            claim = dict(containerId=name, containerKind=kind, fingerprint=canonical(dict(fields, type=claimed_type)),
                         id="title", kind="element")
            value("aster.office.presentation.record-claims", None, canonical(claim))
    if second_slide:
        container = add("aster.office.presentation.slides", "slide-2", 7, b"\1")
        value(container, "id", "slide-2")
        add(container, "elements", 7, b"\1")
        add(container, "elementOrder", 7, b"\0")
        add("aster.office.presentation.slide-order", None, 8, b"\2w" + string("slide-1") + b"w" + string("slide-2"))
    return b"\1" + uint(len(items)) + uint(77) + b"\0" + b"".join(items) + b"\0"


def shape(identifier):
    return dict(id=identifier, type="shape", x=1.23, y=2.0, width=12.5, height=16, text="矩形",
                fontSize=16, color="#172033", fill="transparent", bold=True, align="left",
                extra={"\ue000": 1e-7, "🌟": [False, None, "嵌套"]})


def verify_mcp(root, k, aster, source, expected, change, splice, counts, check):
    data = b64encode(source.read_bytes()).decode("ascii")
    with server(k, root, accept_rpc_errors=True) as local, server(aster, root, accept_rpc_errors=True) as foreign:
        def call(peer, operation, **kwargs):
            counts["mcpKoffice" if peer == local else "mcpAster"] += 1
            return peer("collaboration_" + operation, **kwargs)

        def identity(peer):
            actor = "local" if peer == local else "foreign"
            return dict(store=str(root / ("MCP " + actor)), artifactId="fixture-presentation",
                        kind="presentation", actorId=actor, mode="edit")

        def read(peer):
            options = dict(projection=True) if peer == local else {}
            return call(peer, "read", store=identity(peer)["store"], **options)

        for client, peer in enumerate((local, foreign), 211):
            actor = identity(peer)
            joined = call(peer, "create", **actor, clientId=client, operationId="join", initialUpdateBase64=data)
            check(joined["action"], "joined")
            check(read(peer)["content"], expected)
            store = Path(actor["store"])
            before = snapshot(store)
            for i, (bad, code) in enumerate([
                (dict(change, unknown=True), -32602),
                (dict(change, expectedMatches="6"), -32602),
                (dict(change, containerKind="page"), -32602),
                (dict(change, indexUtf16=2**32), -32602),
                ({key: val for key, val in change.items() if key != "replacement"}, -32602),
                (dict(splice, deleteUtf16=-1), -32602),
                (dict(splice, insert=None), -32602),
                (dict(change, occurrence=0), "office.collaboration.mutation_invalid"),
                (dict(splice, indexUtf16=1), "office.collaboration.mutation_range_invalid"),
                (dict(splice, expectedSlice="错字"), "office.collaboration.mutation_match_conflict"),
            ]):
                result = call(peer, "mutate", **actor, operationId="invalid-" + str(i), mutation=bad)
                # Aster's MCP enum omits presentation-splice even though its CLI supports it.
                if peer == foreign and bad["type"] == "presentation-splice":
                    check(result["code"], -32602)
                else:
                    check(result["code"], code)
                check(snapshot(store), before)

        refused = call(foreign, "mutate", **identity(foreign), operationId="splice", mutation=splice)
        check(refused["code"], -32602)
        caret = dict(kind="presentation", containerKind="master", containerId="master-1", elementId="title")
        revise = dict(change, occurrence=3, expectedMatches=5, indexUtf16=2, replacement="正文")
        for sender, recipient, op, mutation, cursor, expected_text in (
            (local, foreign, "replace", change, caret, "🌟测试标题✨"),
            (foreign, local, "revise", revise, caret, "🌟正文标题✨"),
            (local, foreign, "reuse", dict(splice, expectedSlice="正文", insert="A"), dict(caret, indexUtf16=3), "🌟A标题✨"),
        ):
            before = read(recipient)["stateVectorBase64"]
            issue = call(sender, "mutate", **identity(sender), operationId=op, mutation=mutation,
                         ifStateVectorBase64=read(sender)["stateVectorBase64"])
            check(issue["stateChanged"], True)
            check(issue["caret"], cursor)
            current = read(sender)
            check(current["stateVectorBase64"], issue["stateVectorBase64"])
            check(current["content"]["containers"][1]["elements"][0]["element"]["text"], expected_text)
            change_set = call(sender, "diff", store=identity(sender)["store"], stateVectorBase64=before)
            call(recipient, "apply", **identity(recipient), operationId="apply-" + op,
                 updateBase64=change_set["updateBase64"], ifStateVectorBase64=before)
            check(read(recipient)["content"], current["content"])
            found = [call(peer, "find", store=identity(peer)["store"], find="标题✨", limit=1)
                     for peer in (local, foreign)]
            check(found[0], found[1])
            check(found[0]["result"]["matches"][0]["indexUtf16"], 3 if op == "reuse" else 4)
            counts["mcpUpdates"] += 1

        target = dict(containerKind="layout", containerId="layout-1")
        element = shape("mcp")
        revised = dict(element, bold=False, y=8, text="复核")
        create = dict(type="presentation-create-element", element=element, **target)
        update = dict(type="presentation-update-element", elementId="mcp", expectedElement=element,
                      nextElement=revised, **target)
        move = dict(type="presentation-move-element", elementId="mcp", expectedAfterElementId="title", **target)
        remove = dict(type="presentation-delete-element", expectedElement=revised, **target)
        member = dict(elementId="mcp", expectedGroupIds=[], nextGroupIds=["outer", "inner"])
        group = dict(type="presentation-set-group", members=[member], **target)
        clear = dict(group, members=[dict(member, expectedGroupIds=member["nextGroupIds"], nextGroupIds=[])])
        background = dict(type="presentation-set-background", nextBackground="#FFEE00", **target)
        for peer in (local, foreign):
            for i, bad in enumerate((dict(create, afterElementId=42), dict(update, elementId=None),
                                     dict(remove, elementId="mcp"), dict(move, expectedAfterElementId=True),
                                     dict(group, members=[dict(member, extra=1)]),
                                     dict(group, members=[dict(member, nextGroupIds=[False])]),
                                     dict(background, nextBackground=True))):
                result = call(peer, "mutate", **identity(peer), operationId=f"bad-object-{i}", mutation=bad)
                check(result["code"], -32602)
        for sender, recipient, op, mutation, order in (
            (foreign, local, "add", create, ["title", "mcp"]),
            (local, foreign, "move", move, ["mcp", "title"]),
            (local, foreign, "edit", update, ["mcp", "title"]),
            (foreign, local, "group", group, ["mcp", "title"]),
            (local, foreign, "ungroup", clear, ["mcp", "title"]),
            (local, foreign, "background", background, ["mcp", "title"]),
            (foreign, local, "reset", dict(background, expectedBackground="#FFEE00", nextBackground=None), ["mcp", "title"]),
            (foreign, local, "delete", remove, ["title"]),
        ):
            before = read(recipient)["stateVectorBase64"]
            receipt = call(sender, "mutate", **identity(sender), operationId=op, mutation=mutation)
            check(receipt["stateChanged"], True)
            anchor = dict(kind="presentation", elementId="mcp", **target) if op == "edit" else None
            check(receipt.get("caret"), anchor)
            delta = call(sender, "diff", store=identity(sender)["store"], stateVectorBase64=before)
            call(recipient, "apply", **identity(recipient), operationId="receive-" + op,
                 updateBase64=delta["updateBase64"], ifStateVectorBase64=before)
            view = read(sender)["content"]
            check(read(recipient)["content"], view)
            elements = view["containers"][-1]["elements"]
            check([e["elementId"] for e in elements], order)
            if op == "group":
                check(elements[0]["element"], dict(revised, groupIds=["outer", "inner"]))
            if op in ("edit", "ungroup"):
                check(elements[0]["element"], revised)
            counts["mcpUpdates"] += 1


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    if sha256_file(k) == sha256_file(aster):
        raise ValueError("The two programs must be distinct")
    counts = Counter()

    def check(actual, expected):
        if actual != expected:
            raise AssertionError((actual, expected))
        counts["checks"] += 1

    with tempfile.TemporaryDirectory(prefix="KOffice 演示副本 ") as folder:
        base = Path(folder)
        source = base / "seed.bin"
        source.write_bytes(seed())
        left, right = (k, base / "k.json"), (aster, base / "aster")

        def call(peer, cmd, *args, op=None, reject=False):
            binary, store = peer
            flags = [] if op is None else [
                "--artifact-id", "fixture-presentation", "--kind", "presentation", "--mode", "edit",
                "--actor-id", "editor", "--operation-id", op,
            ]
            counts["koffice" if binary == k else "aster"] += 1
            return invoke(binary, "collab", cmd, store, *flags, *args, reject=reject)

        def read(peer):
            return call(peer, "read", *(["--projection"] if peer[0] == k else []))

        def compare():
            content = read(right)["content"]
            check(read(left)["content"], content)
            return content

        def find(needle, limit=20):
            args = ["--find", needle, "--limit", str(limit)]
            found = call(right, "find", *args)
            check(call(left, "find", *args), found)
            return found["result"]

        def exchange(sender, peer, op, mutation, caret=None):
            vector = read(right)["stateVector"]
            path = base / (op + ".bin")
            payload = json.dumps(mutation, ensure_ascii=False)
            response = call(sender, "mutate", "--mutation", payload, op=op)
            check(response["stateChanged"], True)
            if caret:
                check(response["caret"], caret)
                replay = call(sender, "mutate", "--mutation", payload, op=op)
                check(replay["duplicate"], True)
                check(replay["caret"], caret)
            call(sender, "diff", "--state-vector", vector, "--output", path)
            check(path.stat().st_size > 0, True)
            call(peer, "apply", "--input", path, op="receive-" + op)
            counts["deltas"] += 1
            return compare()

        for uid, peer in enumerate((left, right), 185):
            call(peer, "join", "--client-id", str(uid), "--input", source, op="join")
        initial = compare()
        check([item["containerKind"] for item in initial["containers"]], ["slide", "master", "layout"])
        page = find("测试", 1)
        check((page["matchCount"], page["truncated"], len(page["matches"])), (6, True, 1))
        hits = find("测试")["matches"]
        check([h["indexUtf16"] for h in hits], [2, 4] * 3)
        check([h["occurrence"] for h in hits], list(range(1, 7)))
        hit = hits[3]
        anchor = {key: hit[key] for key in ("containerKind", "containerId", "elementId")}
        change = dict(type="presentation-replace-text", search="测试", replacement="标题✨",
                      expectedMatches=6, occurrence=hit["occurrence"], indexUtf16=hit["indexUtf16"], **anchor)
        splice = dict(type="presentation-splice", indexUtf16=2, deleteUtf16=2,
                      expectedSlice="测试", insert="正文", **anchor)
        verify_mcp(base, k, aster, source, initial, change, splice, counts, check)
        for i, (bad, error) in enumerate([
            (dict(splice, indexUtf16=1), "mutation_range_invalid"),
            (dict(splice, deleteUtf16=1), "mutation_invalid"),
            (dict(splice, indexUtf16=4294967296), "mutation_invalid"),
            (dict(splice, expectedSlice="错字"), "mutation_match_conflict"),
            (dict(splice, elementId="missing"), "mutation_match_conflict"),
            (dict(splice, containerId=" slide-1"), "mutation_invalid"),
            (dict(change, extra=1), "mutation_invalid"),
            (dict(change, replacement=7), "mutation_invalid"),
            (dict(change, expectedMatches=7), "mutation_match_conflict"),
            (dict(change, indexUtf16=3), "mutation_match_conflict"),
            (dict(change, containerId="slide-1"), "mutation_match_conflict"),
            (dict(change, elementId="old"), "mutation_match_conflict"),
            (dict(change, occurrence=0), "mutation_invalid"),
            (dict(change, search=""), "mutation_invalid"),
            ({key: val for key, val in change.items() if key != "occurrence"}, "mutation_invalid"),
        ]):
            for peer in (left, right):
                before = snapshot(peer[1])
                check(call(peer, "mutate", "--mutation", json.dumps(bad, ensure_ascii=False),
                           op="reject-" + str(i), reject=True), "office.collaboration." + error)
                check(snapshot(peer[1]), before)

        # Only the complete record exceeds the limit, once geometry and style are included.
        large = base / "oversize.json"
        payload = dict(change, replacement="a" * (8 * 1024 * 1024 - 80))
        large.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
        for peer in (left, right):
            before = snapshot(peer[1])
            check(call(peer, "mutate", "--mutation-input", large, op="large", reject=True),
                  "office.collaboration.mutation_invalid")
            check(snapshot(peer[1]), before)

        initial["containers"][1]["elements"][0]["element"]["text"] = "🌟测试标题✨"
        after = exchange(left, right, "title", change, dict(kind="presentation", **anchor))
        check(after, initial)
        check(find("标题✨")["matches"][0]["indexUtf16"], 4)
        exchange(right, left, "splice", splice, dict(kind="presentation", indexUtf16=4, **anchor))
        check(find("正文")["matchCount"], 1)
        edit = dict(type="presentation-replace-text", search="正文", replacement="🖊", expectedMatches=1)
        exchange(left, right, "fragment", edit)
        check(find("标题✨")["matches"][0]["indexUtf16"], 4)
        exchange(right, left, "reverse", dict(edit, search="🖊", replacement="测试"))
        check(find("测试")["matchCount"], 5)
        exchange(left, right, "all", dict(edit, search="测试", expectedMatches=5, replacement="甲"))
        check(find("甲")["matchCount"], 5)
        check(find("测试")["matchCount"], 0)
        slide = dict(containerKind="slide", containerId="slide-1", elementId="title")
        create = dict(splice, **slide, expectedSlice="甲甲", insert="A🌟")
        exchange(left, right, "create", create, dict(kind="presentation", indexUtf16=5, **slide))
        revise = dict(create, indexUtf16=3, expectedSlice="🌟", insert="B")
        final = exchange(left, right, "reuse", revise, dict(kind="presentation", indexUtf16=4, **slide))
        check(final["containers"][0]["elements"][0]["element"]["text"], "🌟AB")
        full = base / "full.bin"
        call(left, "diff", "--output", full)
        fresh = aster, base / "fresh"
        call(fresh, "join", "--client-id", "191", "--input", full, op="reload")
        check(read(fresh)["content"], final)

        corrupt = base / "wrong identity.bin"
        corrupt.write_bytes(seed("shape"))
        for uid, peer in enumerate(((k, base / "invalid.json"), (aster, base / "invalid")), 192):
            call(peer, "join", "--client-id", str(uid), "--input", corrupt, op="join")
            before = snapshot(peer[1])
            flags = ["--projection"] if peer[0] == k else []
            check(call(peer, "read", *flags, reject=True), "office.collaboration.content_invalid")
            check(call(peer, "mutate", "--mutation", json.dumps(change), op="reject", reject=True),
                  "office.collaboration.content_invalid")
            check(snapshot(peer[1]), before)

        source.write_bytes(seed(second_slide=True))
        left, right = (k, base / "objects.json"), (aster, base / "objects")
        for uid, peer in enumerate((left, right), 231):
            call(peer, "join", "--client-id", str(uid), "--input", source, op="join")
        check([c["containerId"] for c in compare()["containers"]], ["slide-1", "slide-2", "master-1", "layout-1"])
        target = dict(containerKind="slide", containerId="slide-1")
        box = shape("box")
        first = dict(type="presentation-create-element", element=box, **target)
        moved = dict(type="presentation-move-element", elementId="box", expectedAfterElementId="title", **target)
        create = exchange(left, right, "box", first)
        check(create["containers"][0]["elements"][1]["element"], box)
        order = exchange(left, right, "front", moved)
        check([e["elementId"] for e in order["containers"][0]["elements"]], ["box", "title"])
        other = dict(first, element=shape("other"), afterElementId="box")
        inserted = exchange(right, left, "insert", other)
        check([e["elementId"] for e in inserted["containers"][0]["elements"]], ["box", "other", "title"])
        shade = dict(type="presentation-set-background", nextBackground="#FFEE00", **target)
        exchange(left, right, "bg", shade)
        reset = dict(shade, expectedBackground="#FFEE00", nextBackground=None)
        exchange(right, left, "reset", reset)
        members = [dict(elementId=name, expectedGroupIds=[], nextGroupIds=["组合", "inner"])
                   for name in ("box", "other")]
        group = dict(type="presentation-set-group", members=members, **target)
        grouped = exchange(left, right, "group", group)
        for e in grouped["containers"][0]["elements"][:2]:
            check(e["element"]["groupIds"], ["组合", "inner"])
        cleared = [dict(m, expectedGroupIds=m["nextGroupIds"], nextGroupIds=[]) for m in members]
        for peer in (left, right):
            before = snapshot(peer[1])
            partial = dict(group, members=[cleared[0], members[1]])
            check(call(peer, "mutate", "--mutation", json.dumps(partial), op="partial", reject=True),
                  "office.collaboration.mutation_match_conflict")
            check(snapshot(peer[1]), before)
        check(exchange(right, left, "ungroup", dict(group, members=cleared)), inserted)
        changed = dict(box, x=10.5, width=25)
        update = dict(type="presentation-update-element", elementId="box", expectedElement=box, nextElement=changed, **target)
        cursor = dict(kind="presentation", elementId="box", **target)
        exchange(left, right, "geometry", update, cursor)
        # A peer editing only the fill can keep an older geometry snapshot.
        style = dict(box, fill="yellow")
        style.pop("extra")
        merged = dict(style, x=10.5, width=25)
        result = exchange(right, left, "style", dict(update, nextElement=style), cursor)
        check(result["containers"][0]["elements"][0]["element"], merged)
        restore = exchange(left, right, "restore", dict(update, expectedElement=merged, nextElement=changed), cursor)
        check(restore["containers"][0]["elements"][0]["element"], changed)
        delete = dict(type="presentation-delete-element", expectedElement=changed, **target)
        deck = dict(type="presentation-move-slide", slideId="slide-2", expectedAfterSlideId="slide-1", afterSlideId=None)
        reordered = exchange(left, right, "deck", deck)
        check([c["containerId"] for c in reordered["containers"]], ["slide-2", "slide-1", "master-1", "layout-1"])
        for i, (bad, reason) in enumerate([
            (dict(first, element=dict(box, id="thin", width="25")), "mutation_invalid"),
            (dict(first, element=shape("middle"), afterElementId="missing"), "mutation_match_conflict"),
            (dict(update, nextElement=dict(box, id="replacement")), "mutation_invalid"),
            (dict(update, nextElement=dict(box, x=99)), "mutation_match_conflict"),
            (dict(delete, expectedElement=box), "mutation_match_conflict"),
            (dict(moved, afterElementId="box"), "mutation_invalid"),
            (dict(moved, afterElementId="other"), "mutation_match_conflict"),
            (deck, "mutation_match_conflict"),
            (dict(group, members=[]), "mutation_invalid"),
            (dict(group, members=members * 2), "mutation_invalid"),
            (dict(group, members=[dict(members[0], nextGroupIds=["a"] * 9)]), "mutation_invalid"),
            (dict(shade, nextBackground=" blue"), "mutation_invalid"),
            (dict(shade, nextBackground="red\nblue"), "mutation_invalid"),
            (reset, "mutation_match_conflict"),
        ]):
            for peer in (left, right):
                before = snapshot(peer[1])
                check(call(peer, "mutate", "--mutation", json.dumps(bad, ensure_ascii=False),
                           op=f"invalid-{i}", reject=True), "office.collaboration." + reason)
                check(snapshot(peer[1]), before)
        result = exchange(left, right, "delete", delete)
        check([e["elementId"] for e in result["containers"][1]["elements"]], ["other", "title"])
        for peer in (left, right):
            repeat = call(peer, "mutate", "--mutation", json.dumps(delete, ensure_ascii=False), op="already-deleted")
            check(repeat["stateChanged"], False)
            check(call(peer, "mutate", "--mutation", json.dumps(first, ensure_ascii=False),
                       op="reuse-id", reject=True), "office.collaboration.mutation_match_conflict")
        exchange(right, left, "return", dict(deck, expectedAfterSlideId=None, afterSlideId="slide-1"))
        check(find("矩形")["matchCount"], 1)
    return dict(counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
