"""Compare closed Markdown edits and round-trip the resulting updates through both Yjs readers."""
import argparse
from base64 import b64decode
from collections import Counter
from contextlib import nullcontext
from hashlib import sha256
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from aster_mcp import server
from test_aster_cell_styles import invoke
from test_aster_replica import snapshot
from toolchain import ROOT, aster_office_baseline, sha256_file


SOURCE = "😀甲乙甲😀甲"


def splice(index, delete, expected, insert):
    return dict(type="markdown-splice", indexUtf16=index, deleteUtf16=delete, expectedSlice=expected, insert=insert)


def replace(before, new):
    return dict(type="markdown-replace", expectedMarkdown=before, markdown=new)


def matches(search="甲", replacement="中", expected=3, **options):
    return dict(type="markdown-replace-text", search=search, replacement=replacement, expectedMatches=expected, **options)


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def check(name, value, expected):
        if value != expected:
            raise AssertionError((name, str(value)[:440], str(expected)[:440]))
        totals["checks"] += 1

    with TemporaryDirectory(prefix="KOffice 片段 ") as tmp:
        root = Path(tmp)
        actor = dict(artifactId="doc", kind="markdown", mode="edit", actorId="editor")

        def command(binary, name, store, *args, op=None, error=False):
            identity = [] if op is None else [
                "--artifact-id", "doc", "--kind", "markdown", "--mode", "edit",
                "--actor-id", "editor", "--operation-id", op,
            ]
            totals["koffice" if binary == k else "aster"] += 1
            return invoke(binary, "collab", name, store, *identity, *args, reject=error)

        def read(binary, store):
            content = command(binary, "read", store)["content"]
            return content if binary == k else content["source"]

        seed, initial = root / "seed", root / "base.bin"
        command(k, "create", seed, "--client-id", "55", op="create")
        command(k, "mutate", seed, "--mutation", json.dumps(replace("", SOURCE)), op="seed")
        seed_vector = command(k, "diff", seed, "--output", initial)["stateVectorBase64"]

        # The last column counts writers in the state vector. Pure deletes
        # and unchanged replacements emit no new insertion clock.
        edits = (
            (splice(2, 1, "甲", "🦀"), "😀🦀乙甲😀甲", 2),
            (splice(0, 0, "", "序 "), "序 " + SOURCE, 2),
            (splice(8, 0, "", "尾"), SOURCE + "尾", 2),
            (splice(2, 5, "甲乙甲😀", ""), "😀甲", 1),
            (splice(2, 0, "", ""), SOURCE, 1),
            (matches(), "😀中乙中😀中", 2),
            (matches(replacement=""), "😀乙😀", 1),
            (matches(replacement="🦀", occurrence=2, indexUtf16=4), "😀甲乙🦀😀甲", 2),
            (matches(search="乙", replacement="🦀", expected=1, indexUtf16=3), "😀甲🦀甲😀甲", 2),
            (matches(occurrence=3), "😀甲乙甲😀中", 2),
            (matches(replacement="甲"), SOURCE, 1),
            (replace(SOURCE, SOURCE), SOURCE, 1),
            (replace(SOURCE, "新内容"), "新内容", 2),
            (splice(0, 2, "😀", "首"), "首甲乙甲😀甲", 2),
            (splice(5, 3, "😀甲", "末"), "😀甲乙甲末", 2),
            (replace(SOURCE, "😀甲啊甲😀甲"), "😀甲啊甲😀甲", 2),
            (replace(SOURCE, "😁甲乙甲😀甲"), "😁甲乙甲😀甲", 2),
        )
        invalid = (
            (splice(1, 0, "", "x"), "range_invalid"),
            (splice(0, 1, "😀", ""), "range_invalid"),
            (splice(8, 1, "", ""), "range_invalid"),
            (splice(9, 0, "", ""), "range_invalid"),
            (splice(1 << 32, 0, "", ""), "schema"),
            (splice(2, -1, "", ""), "schema"),
            (splice(2, 1, "乙", ""), "match_conflict"),
            (splice(2, 0, "甲", "x"), "match_conflict"),
            (dict(splice(2, 1, "甲", ""), insert=None), "schema"),
            (replace("过期", "x"), "match_conflict"),
            (dict(type="markdown-replace", expectedMarkdown=SOURCE), "schema"),
            (matches(occurrence=2, indexUtf16=5), "match_conflict"),
            (matches(expected=2), "match_conflict"),
            (matches(occurrence=0), "invalid"),
            (matches(occurrence=4), "invalid"),
            (matches(indexUtf16=2), "invalid"),
            (matches(expected=0), "invalid"),
            (matches(expected=4097), "invalid"),
            (matches(search=""), "invalid"),
            (matches(extra=True), "schema"),
            (dict(type="unknown", text="x"), "schema"),
        )

        relative_updates = {}
        for binary, other in ((aster, k), (k, aster)):
            label = "k" if binary == k else "a"
            for channel in ("cli", "mcp"):
                with (server(binary, root, accept_rpc_errors=True) if channel == "mcp" else nullcontext()) as tool:
                    def mutate(store, op, change, reject=False):
                        if channel == "cli":
                            return command(binary, "mutate", store, "--mutation", json.dumps(change), op=op, error=reject)
                        totals["mcpCalls"] += 1
                        result = tool("collaboration_mutate", **actor, operationId=op, store=str(store), mutation=change)
                        return result.get("code") if reject else result

                    case = label + "-" + channel
                    refused = root / (case + "-unchanged")
                    command(binary, "join", refused, "--input", initial, "--client-id", "49", op="join")
                    old = snapshot(refused)
                    for i, (change, reason) in enumerate(invalid):
                        code = mutate(refused, "bad", change, True)
                        if reason == "schema":
                            expected = -32602 if channel == "mcp" else "office.collaboration.mutation_invalid"
                        else:
                            expected = "office.collaboration.mutation_" + reason
                        check((case, i, change), code, expected)
                        check("failed edit preserved store", snapshot(refused), old)
                        totals["rejected"] += 1
                    for i, (change, expected, writers) in enumerate(edits):
                        tag = f"{case}-{i}"
                        writer, reader = root / tag, root / (tag + "-reader")
                        command(binary, "join", writer, "--input", initial, "--client-id",
                                "49" if channel == "cli" else "77", op="join")
                        receipt = mutate(writer, "change", change)
                        check((tag, change), receipt["action"], "mutated")
                        if change["type"] == "markdown-splice":
                            caret = change["indexUtf16"] + len(change["insert"].encode("utf-16-le")) // 2
                            check("splice caret", receipt["caret"], dict(kind="markdown", indexUtf16=caret))
                        check("direct", read(binary, writer), expected)
                        delta = root / (tag + "-relative.bin")
                        command(binary, "diff", writer, "--state-vector", seed_vector, "--output", delta)
                        vector = receipt["stateVector" if channel == "cli" else "stateVectorBase64"]
                        update = delta.read_bytes()
                        check(tag + " digest", receipt["updateSha256"], sha256(update).hexdigest())
                        if binary == aster:
                            relative_updates[channel, i] = update
                        else:
                            check(tag + " update bytes", update, relative_updates[channel, i])
                            totals["identicalDeltas"] += 1
                        check(tag + " vector", receipt["stateVectorSha256"],
                              sha256(b64decode(vector, validate=True)).hexdigest())
                        check(tag + " effect", (receipt["duplicate"], receipt["stateChanged"],
                                                receipt["sequence"] is not None, receipt["operationId"]),
                              (False, expected != SOURCE, expected != SOURCE, "change"))
                        before = snapshot(writer)
                        replay = mutate(writer, "change", change)
                        check("replayed", replay.get("duplicate", replay.get("replayed")), True)
                        check("replayed caret", replay.get("caret"), receipt.get("caret"))
                        for field in ("sequence", "updateSha256", "stateChanged", "stateVectorSha256"):
                            check("retry " + field, replay[field], receipt[field])
                        check("no rewrite", snapshot(writer), before)
                        update = root / (tag + ".bin")
                        response = command(binary, "diff", writer, "--output", update)
                        check("clocks", b64decode(response["stateVectorBase64"], validate=True)[0], writers)
                        command(other, "join", reader, "--input", update, "--client-id", "84", op="cross")
                        check(("cross", tag, change), read(other, reader), expected)
                        totals["crossReads"] += 1
        # Two writers type twice in the same gap or replace disjoint
        # intervals. Compare both arrival orders and each full-state reload.
        concurrent = (
            ((splice(0, 0, "", "L"), splice(1, 0, "", "1")),
             (splice(0, 0, "", "R"), splice(1, 0, "", "2")), "L1R2" + SOURCE),
            ((splice(3, 0, "", "L"), splice(4, 0, "", "1")),
             (splice(3, 0, "", "R"), splice(4, 0, "", "2")), "😀甲L1R2乙甲😀甲"),
            ((splice(8, 0, "", "L"), splice(9, 0, "", "1")),
             (splice(8, 0, "", "R"), splice(9, 0, "", "2")), SOURCE + "L1R2"),
            ((splice(2, 1, "甲", "前"),), (splice(5, 2, "😀", "后"),), "😀前乙甲后甲"),
            ((replace(SOURCE, "😀甲左甲😀甲"),), (splice(7, 1, "甲", "右"),), "😀甲左甲😀右"),
            ((splice(0, 2, "😀", ""),), (splice(3, 2, "乙甲", ""),), "甲😀甲"),
        )
        for pair, writers in enumerate(((k, aster), (aster, k), (k, k))):
            for case, (left, right, expected) in enumerate(concurrent):
                directory = root / f"concurrent-{pair}-{case}"
                directory.mkdir()
                for side, changes in enumerate((left, right)):
                    writer = writers[side]
                    path = directory / f"{side}.store"
                    command(writer, "join", path, "--input", initial, "--client-id", ("10", "77")[side], op="join")
                    for step, change in enumerate(changes):
                        command(writer, "mutate", path, "--mutation", json.dumps(change), op=f"change-{step}")
                    command(writer, "diff", path, "--state-vector", seed_vector, "--output", directory / f"{side}.bin")
                for side, writer in enumerate(writers):
                    path = directory / f"{side}.store"
                    command(writer, "apply", path, "--input", directory / f"{1-side}.bin", op="receive")
                    check(("merge", pair, case, side), read(writer, path), expected)
                    update = directory / f"full-{side}.bin"
                    command(writer, "diff", path, "--output", update)
                    reader = directory / f"read-{side}.store"
                    other = k if writer == aster else aster
                    command(other, "join", reader, "--input", update, "--client-id", "90", op="join")
                    check(("merged snapshot", pair, case, side), read(other, reader), expected)
                    totals["crossReads"] += 1
                totals["concurrentPairs"] += 1
        for binary in (k, aster):
            new = root / (binary.name + "-empty")
            command(binary, "create", new, op="create")
            opts = ["--projection"] if binary == k else []
            check("uninitialized", command(binary, "read", new, *opts, error=True), "office.collaboration.not_initialized")

        with server(k, root) as kt, server(aster, root) as at:
            def projection(binary, path, expected):
                before = snapshot(path)
                opts = ["--projection"] if binary == k else []
                data = command(binary, "read", path, *opts)
                check("source", data["content"]["source"], expected)
                check("digest", data["stateVectorSha256"], sha256(b64decode(data["stateVector"], validate=True)).hexdigest())
                lines = data["content"]["slices"]
                check("line numbers", [it["index"] for it in lines], list(range(len(lines))))
                check("newlines", "\n".join(it["text"] for it in lines), expected)
                units = expected.encode("utf-16-le")
                for it in lines:
                    span = units[it["startUtf16"] * 2:it["endUtf16"] * 2]
                    check("UTF-16 slice", span.decode("utf-16-le"), it["text"])
                flags = {"projection": True} if binary == k else {}
                mcp = (kt if binary == k else at)("collaboration_read", store=str(path), **flags)
                totals["mcpCalls"] += 1
                check("MCP vector", mcp.pop("stateVectorBase64"), data["stateVector"])
                check("MCP", mcp, {key: value for key, value in data.items() if key != "stateVector"})
                if binary == k:
                    check("alias", command(binary, "project", path, "--projection"), data)
                    check("prior read", read(binary, path), expected)
                check("read preserved store", snapshot(path), before)
                return data

            for i, text in enumerate(("", "a", "\n\n", "🌏题\r\n\n替换\n", "🦋\nαβγ\n数据🌏", "👩🏿‍🔧e\u0301⚡\r\n续行")):
                directory = root / f"project-{i}"
                directory.mkdir()
                first, second, seed = directory / "k", directory / "a", directory / "seed"
                command(k, "create", first, "--client-id", "555", op="create")
                command(k, "mutate", first, "--mutation", json.dumps(replace("", text)), op="seed")
                command(k, "diff", first, "--output", seed)
                command(aster, "join", second, "--input", seed, "--client-id", "9", op="join")
                left = projection(k, first, text)
                right = projection(aster, second, text)
                # Each replica owns its local journal sequence.
                check("equivalent projection", {**right, "sequence": left["sequence"]}, left)
                line = left["content"]["slices"][-1]
                change = splice(line["startUtf16"], line["endUtf16"] - line["startUtf16"], line["text"], "💬追记")
                receipt = at("collaboration_mutate", **actor, operationId="write", store=str(second),
                             mutation=change, ifStateVectorBase64=left["stateVector"])
                totals["mcpCalls"] += 1
                check("slice caret", receipt["caret"], dict(kind="markdown", indexUtf16=line["startUtf16"] + 4))
                delta = directory / "delta"
                command(aster, "diff", second, "--output", delta, "--state-vector", left["stateVector"])
                command(k, "apply", first, "--input", delta, op="receive")
                revised = text[:len(text) - len(line["text"])] + "💬追记"
                left = projection(k, first, revised)
                right = projection(aster, second, revised)
                check("equivalent after delta", {**right, "sequence": left["sequence"]}, left)
                totals["projectionPairs"] += 1
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
