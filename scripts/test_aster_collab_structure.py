"""Exchange structural edits against Aster's list and nested-table fixture."""
import argparse
from collections import Counter
from contextlib import ExitStack
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from aster_mcp import server
from test_aster_cell_styles import invoke
from test_aster_collab_document import browser_seed
from test_aster_replica import snapshot
from toolchain import ROOT, aster_office_baseline, sha256_file


ARTIFACT = "fixture-complex-document"
ACTOR = dict(artifactId=ARTIFACT, kind="document", mode="edit", actorId="writer")


def exercise(cli, reference):
    binaries = cli.resolve(strict=True), reference.resolve(strict=True)
    if sha256_file(binaries[0]) == sha256_file(binaries[1]):
        raise ValueError("Two distinct executables are required")
    totals = Counter()

    def check(actual, expected):
        if actual != expected:
            raise AssertionError((actual, expected))
        totals["checks"] += 1

    for protocol in ("cli", "mcp"):
        with TemporaryDirectory(prefix="KOffice 结构 ") as folder, ExitStack() as stack:
            root = Path(folder)
            seed = root / "浏览器 .bin"
            seed.write_bytes(browser_seed("-complex"))
            stores = root / "文档.json", root / "原版"
            tools = [stack.enter_context(server(app, root, accept_rpc_errors=True))
                     for app in binaries] if protocol == "mcp" else []

            def call(peer, cmd, *args, op=None, reject=False, store=None):
                totals[("koffice", "aster")[peer]] += 1
                identity = [] if op is None else [
                    "--artifact-id", ARTIFACT, "--kind", "document", "--mode", "edit",
                    "--actor-id", "writer", "--operation-id", op,
                ]
                return invoke(binaries[peer], "collab", cmd, store or stores[peer], *identity, *args, reject=reject)

            def read(peer):
                return call(peer, "read", *([] if peer else ["--projection"]))

            def compare():
                current, expected = read(0), read(1)
                check(current["content"], expected["content"])
                check(current["stateVector"], expected["stateVector"])
                return current["content"]

            def mutate(peer, name, change, reject=False):
                if not tools:
                    body = json.dumps(change, ensure_ascii=False)
                    return call(peer, "mutate", "--mutation", body, op=name, reject=reject)
                totals[("mcpKoffice", "mcpAster")[peer]] += 1
                out = tools[peer]("collaboration_mutate", store=str(stores[peer]), **ACTOR,
                                  operationId=name, mutation=change)
                if reject:
                    return out["code"]
                if "code" in out:
                    raise AssertionError((peer, name, out))
                return out

            def exchange(peer, name, change):
                other = 1 - peer
                before = read(other)["stateVector"]
                receipt = mutate(peer, name, change)
                check(receipt["stateChanged"], True)
                check(receipt.get("caret"), None)
                duplicate = mutate(peer, name, change)
                check((duplicate["duplicate"], duplicate["sequence"]), (True, receipt["sequence"]))
                delta = root / (name + ".bin")
                call(peer, "diff", "--state-vector", before, "--output", delta)
                check(delta.stat().st_size > 2, True)
                call(other, "apply", "--input", delta, op="receive-" + name)
                totals[protocol + "Deltas"] += 1
                return compare()

            def refuse(name, change, code):
                for peer in (0, 1):
                    before = snapshot(stores[peer])
                    check(mutate(peer, name, change, True), "office.collaboration." + code)
                    check(snapshot(stores[peer]), before)
                    totals["rejected"] += 1

            for peer in (0, 1):
                call(peer, "join", "--client-id", str(622 + peer), "--input", seed, op="join")
            original = compare()
            check([p["text"] for p in original["paragraphs"]],
                  ["List anchor", "List tail", "Outer cell", "Nested target", "Nested tail"])
            insert = dict(type="document-insert-paragraph", anchorParagraphId="00000311",
                          position="after", paragraphId="00000340", textId="00000341", text="追加 🌏")
            remove = dict(type="document-delete-paragraph", paragraphId="00000340",
                          expectedTextId="00000341", expectedText="追加 🌏")
            added = exchange(0, "insert", insert)
            check(added["paragraphs"][4]["text"], "追加 🌏")
            refuse("duplicate", insert, "mutation_identity_conflict")
            refuse("wrong-text", dict(remove, expectedText="stale"), "mutation_match_conflict")
            refuse("wrong-id", dict(remove, expectedTextId="00000351"), "mutation_match_conflict")
            refuse("bad-anchor", dict(insert, anchorParagraphId="00000FFF"), "mutation_target_missing")
            check(exchange(1, "remove", remove), original)

            replace = dict(type="document-replace-text", search="Nested", replacement="嵌套🌏", expectedMatches=2)
            revised = exchange(0, "revise", replace)
            check([p["textId"] for p in revised["paragraphs"][-2:]], ["00000313", "00000322"])
            # Both edits to the inner row must rotate each ancestor only once.
            row = dict(type="document-insert-table-row", anchorRowId="00000301", expectedRowTextId="00000305",
                       position="before", rowId="00000401", rowTextId="00000402",
                       paragraphId="00000411", textId="00000412", text="新行")
            drop_row = dict(type="document-delete-table-row", rowId="00000401", expectedRowTextId="00000402",
                            paragraphId="00000411", expectedTextId="00000412", expectedText="新行")
            refuse("old-row", dict(row, expectedRowTextId="00000304"), "mutation_match_conflict")
            check(exchange(1, "inner-row", row)["paragraphs"][3]["text"], "新行")
            check(exchange(0, "inner-delete", drop_row), revised)
            outer = dict(row, anchorRowId="00000201", expectedRowTextId="00000207", position="after",
                         rowId="00000501", rowTextId="00000502", paragraphId="00000511", textId="00000512")
            check(exchange(0, "outer-row", outer)["paragraphs"][-1]["text"], "新行")
            check(exchange(1, "outer-delete", dict(drop_row, rowId="00000501", expectedRowTextId="00000502",
                                                   paragraphId="00000511", expectedTextId="00000512")), revised)

            section = dict(type="document-insert-section", anchorSectionId="document-section-complex",
                           expectedParagraphId="00000311", expectedTextId="00000313", position="after",
                           sectionId="next_section", paragraphId="00000601", textId="00000602", text="附录")
            drop_section = dict(type="document-delete-section", sectionId="next_section", paragraphId="00000601",
                                expectedTextId="00000602", expectedText="附录")
            refuse("invalid-name", dict(section, sectionId="bad id"), "mutation_invalid")
            check(exchange(1, "section", section)["paragraphs"][-1]["text"], "附录")
            refuse("section-guard", dict(drop_section, expectedText="变化"), "mutation_match_conflict")
            check(exchange(0, "drop-section", drop_section), revised)
            refuse("last-section", dict(drop_section, sectionId="document-section-complex"),
                   "mutation_structure_conflict")

            new_item = dict(type="document-insert-list-item", anchorParagraphId="00000101",
                            expectedTextId="00000102", position="before",
                            paragraphId="00000701", textId="00000702", text="")
            refuse("not-leading", dict(new_item, anchorParagraphId="00000110", expectedTextId="00000111"),
                   "mutation_structure_conflict")
            check(exchange(0, "list-item", new_item)["paragraphs"][0]["text"], "")
            write_item = dict(type="document-replace-paragraph", paragraphId="00000701",
                              expectedTextId="00000702", expectedText="", replacement="新增项")
            check(exchange(1, "write-empty", write_item)["paragraphs"][0]["textId"], "00000703")
            drop_item = dict(type="document-delete-list-item", paragraphId="00000701",
                             expectedTextId="00000703", expectedText="新增项")
            check(exchange(0, "drop-item", drop_item), revised)
            refuse("last-item", dict(drop_item, paragraphId="00000101", expectedTextId="00000102",
                                     expectedText="List anchor"), "mutation_structure_conflict")

            # A full snapshot contains deleted nodes, new siblings and attributes
            # from both clients. A fresh peer must recover the entire projection.
            for peer in (0, 1):
                call(peer, "checkpoint", op="save")
                check(read(peer)["content"], revised)
                full = root / f"完整 {peer}.bin"
                call(peer, "diff", "--output", full)
                other = 1 - peer
                fresh = root / f"fresh-{other}"
                call(other, "join", "--input", full, "--client-id", str(791 + other), store=fresh, op="reload")
                reopened = call(other, "read", *([] if other else ["--projection"]), store=fresh)
                check(reopened["content"], revised)
                totals["reopened"] += 1
    return dict(totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
