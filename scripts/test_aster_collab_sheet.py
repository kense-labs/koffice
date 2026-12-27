"""Cross-read actual spreadsheet updates from Aster and KOffice in fresh CLI processes."""
import argparse
import base64
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from aster_mcp import server
from test_aster_cell_styles import invoke
from test_aster_replica import snapshot
from toolchain import ROOT, aster_office_baseline, sha256_file

# Aster creates uninitialized replicas and has no worksheet-create mutation.
# This independent Yjs v1 seed has only metadata, one bootstrap initializer,
# and sheet-data with id, empty cells, cellPresence and dataRowLengths.
# The first actual cell and the update that both peers join come from Aster.
EMPTY_SHEET = (
    "AQspACgBFWFzdGVyLm9mZmljZS5tZXRhZGF0YQhwcm90b2NvbAF3GmFzdGVyLm9mZmljZS5jb2xsYWJvcmF0aW9uKAEV"
    "YXN0ZXIub2ZmaWNlLm1ldGFkYXRhB3ZlcnNpb24BfQEoARVhc3Rlci5vZmZpY2UubWV0YWRhdGEKYXJ0aWZhY3RJZAF3"
    "E2ZpeHR1cmUtc3ByZWFkc2hlZXQoARVhc3Rlci5vZmZpY2UubWV0YWRhdGEEa2luZAF3C3NwcmVhZHNoZWV0KAEVYXN0"
    "ZXIub2ZmaWNlLm1ldGFkYXRhC2luaXRpYWxpemVkAXgIASNhc3Rlci5vZmZpY2UuYm9vdHN0cmFwLmluaXRpYWxpemVy"
    "cwF3BjQxOmpvZScBH2FzdGVyLm9mZmljZS5zcHJlYWRzaGVldC5zaGVldHMKc2hlZXQtZGF0YQEoACkGAmlkAXcKc2hl"
    "ZXQtZGF0YScAKQYFY2VsbHMBJwApBgxjZWxsUHJlc2VuY2UBJwApBg5kYXRhUm93TGVuZ3RocwAA"
)
SHEET = "sheet-data"


def set_cell(row, column, before, after):
    return dict(type="spreadsheet-set-cell", sheetId=SHEET, row=row, column=column,
                expectedCell=before, nextCell=after)


def batch(*changes):
    return dict(type="spreadsheet-batch-cells", sheetId=SHEET,
                changes=[dict(row=row, column=col, expectedCell=old, nextCell=new)
                         for row, col, old, new in changes])


def axis(action, at=1, count=1):
    return dict(type="spreadsheet-" + action, sheetId=SHEET, at=at, count=count)


def swap_rows(row, column, expected):
    return dict(type="spreadsheet-sort-rows", sheetId=SHEET, row=row, column=column,
                rowCount=2, columnCount=len(expected) // 2, sourceRows=[1, 0], expectedCells=expected)


def verify_mcp(root, k, aster, initial, original, counts, check, table, revised):
    seed = base64.b64encode(initial.read_bytes()).decode("ascii")
    with server(k, root, accept_rpc_errors=True) as local, server(aster, root, accept_rpc_errors=True) as foreign:
        def tool(peer, method, **args):
            counts["mcpKoffice" if peer == local else "mcpAster"] += 1
            return peer("collaboration_" + method, **args)

        def identity(peer):
            actor = "local" if peer == local else "foreign"
            return dict(store=str(root / ("MCP " + actor)), artifactId="fixture-spreadsheet",
                        kind="spreadsheet", actorId=actor, mode="edit")

        def read(peer, expected):
            options = dict(projection=True) if peer == local else {}
            result = tool(peer, "read", store=identity(peer)["store"], **options)
            check(result["content"], dict(kind="spreadsheet", sheets=[dict(sheetId=SHEET, cells=expected)]))
            return result["stateVectorBase64"]

        title = dict(row=1, column=2, cell=original)
        for peer, client in ((local, 70), (foreign, 71)):
            joined = tool(peer, "create", **identity(peer), operationId="join",
                          clientId=client, initialUpdateBase64=seed)
            check(joined["action"], "joined")
            read(peer, [title])
            base = set_cell(8, 6, None, dict(m="valid"))
            missing = dict(base)
            del missing["nextCell"]
            for i, malformed in enumerate((
                axis("insert-columns", count=-1), dict(axis("delete-rows"), unknown=True),
                dict(swap_rows(0, 0, [None, None]), sourceRows=[-1, 0]),
                dict(swap_rows(0, 0, []), expectedCells={}),
                missing, dict(base, row=-1), dict(base, row="1"), dict(base, column=2**32),
                dict(base, sheetId=2), dict(base, ignored=1), dict(base, type="spreadsheet-splice"),
                dict(type="spreadsheet-batch-cells", sheetId=SHEET, changes=[dict(row=1, column=0)]),
            )):
                result = tool(peer, "mutate", **identity(peer), operationId=f"malformed-{i}", mutation=malformed)
                check(result["code"], -32602)
            for i, (invalid, code) in enumerate((
                (dict(base, nextCell=12), "mutation_invalid"),
                (dict(base, nextCell=None), "mutation_invalid"),
                (dict(base, row=1048576), "mutation_range_invalid"),
            )):
                result = tool(peer, "mutate", **identity(peer), operationId=f"invalid-{i}", mutation=invalid)
                check(result["code"], "office.collaboration." + code)
            read(peer, [title])

        value = dict(v="🌏金额", m="🌏金额", ct=dict(t="s"))
        secondary = dict(row=3, column=8, cell=value)
        splice = dict(type="spreadsheet-splice", sheetId=SHEET, row=3, column=8, deleteUtf16=2)
        first = dict(secondary, cell=dict(value, v="🌍金额", m="🌍金额"))
        second = dict(secondary, cell=dict(value, v="🌍金额金额", m="🌍金额金额"))
        rows = [title]
        create = dict(type="spreadsheet-create-table", sheetId=SHEET, table=table)
        update = dict(type="spreadsheet-update-table", sheetId=SHEET, tableId=table["id"],
                      expectedTable=table, nextTable=revised)
        remove = dict(type="spreadsheet-delete-table", sheetId=SHEET, tableId=table["id"],
                      expectedTable=revised)
        for sender, recipient, op, edit, after in (
            (local, foreign, "shift", axis("insert-rows"), [dict(title, row=2)]),
            (foreign, local, "swap", swap_rows(1, 2, [None, original]), [title]),
            (local, foreign, "append", set_cell(3, 8, None, value), [title, secondary]),
            (foreign, local, "remove", batch((1, 2, original, None)), [secondary]),
            (local, foreign, "rename", dict(splice, indexUtf16=0, expectedSlice="🌏", insert="🌍"), [first]),
            (foreign, local, "text", dict(splice, indexUtf16=2, expectedSlice="金额", insert="金额金额"), [second]),
            (local, foreign, "create-table", create, [second]),
            (foreign, local, "update-table", update, [second]),
            (local, foreign, "delete-table", remove, [second]),
        ):
            version = read(recipient, rows)
            changed = tool(sender, "mutate", **identity(sender), operationId=op,
                           ifStateVectorBase64=read(sender, rows), mutation=edit)
            check(changed["stateChanged"], True)
            caret = dict(kind="spreadsheet", sheetId=SHEET, row=1 if op == "remove" else 3,
                         column=2 if op == "remove" else 8)
            if op in ("shift", "swap"):
                caret.update(row=1, column=0 if op == "shift" else 2)
            if op in ("rename", "text"):
                caret["indexUtf16"] = 2 if op == "rename" else 6
            if op.endswith("-table"):
                caret.update(row=1 if op == "create-table" else 2, column=2 if op == "create-table" else 3)
            check(changed["caret"], caret)
            check(read(sender, after), changed["stateVectorBase64"])
            delta = tool(sender, "diff", store=identity(sender)["store"], stateVectorBase64=version)
            tool(recipient, "apply", **identity(recipient), operationId="receive-" + op,
                 updateBase64=delta["updateBase64"], ifStateVectorBase64=version)
            read(recipient, after)
            found = [tool(peer, "find", store=identity(peer)["store"], find="金额", limit=1)
                     for peer in (local, foreign)]
            check(found[0], found[1])
            check(found[0]["matches"], len(after))
            check(found[0]["result"]["matches"][0]["indexUtf16"], 2)
            rows = after
            counts["mcpUpdates"] += 1


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    counts = Counter()

    def check(actual, expected):
        if actual != expected:
            raise AssertionError(str((actual, expected))[:1400])
        counts["checks"] += 1

    def call(peer, cmd, *args, op=None, reject=False):
        exe, store, actor = peer
        identity = [] if op is None else [
            "--artifact-id", "fixture-spreadsheet", "--kind", "spreadsheet", "--actor-id", actor,
            "--mode", "edit", "--operation-id", op,
        ]
        counts["koffice" if exe == k else "aster"] += 1
        return invoke(exe, "collab", cmd, store, *identity, *args, reject=reject)

    def read(peer, expected):
        options = ["--projection"] if peer[0] == k else []
        view = call(peer, "read", *options)
        cells = [dict(row=r, column=c, cell=value) for (r, c), value in sorted(expected.items())]
        check(view["content"], dict(kind="spreadsheet", sheets=[dict(sheetId=SHEET, cells=cells)]))
        return view["stateVector"]

    def join(peer, path, client):
        call(peer, "join", "--input", path, "--actor-kind", "agent", "--client-id", str(client), op="join")

    def mutate(peer, op, mutation, reject=False):
        return call(peer, "mutate", "--mutation", json.dumps(mutation, ensure_ascii=False), op=op, reject=reject)

    with TemporaryDirectory(prefix="协作 表格 ") as folder:
        root = Path(folder)
        seed = (aster, root / "初始化", "init")
        left = (k, root / "K 副本.json", "left")
        right = (aster, root / "Aster 副本", "right")
        source = root / "空白.bin"
        initial = root / "初始状态.bin"
        source.write_bytes(base64.b64decode(EMPTY_SHEET, validate=True))
        join(seed, source, 42)
        read(seed, {})
        original = dict(v="金额", m="🌍金额金额", ct=dict(t="s", fa="General"))
        mutate(seed, "first", set_cell(1, 2, None, original))
        call(seed, "diff", "--output", initial)
        state = {(1, 2): original}
        for peer, client in ((left, 43), (right, 44)):
            join(peer, initial, client)
            read(peer, state)

        def sync(sender, receiver, op, mutation, after):
            vector = root / f"{op}.vector"
            vector.write_bytes(base64.b64decode(read(receiver, state), validate=True))
            receipt = mutate(sender, op, mutation)
            check(receipt["stateChanged"], True)
            if mutation["type"] == "spreadsheet-delete-cell":
                check("caret" in receipt, False)
            elif "at" in mutation:
                index = mutation["at"]
                rows = mutation["type"].endswith("-rows")
                check(receipt["caret"], dict(kind="spreadsheet", sheetId=SHEET,
                                             row=index if rows else 0, column=0 if rows else index))
            elif mutation["type"].endswith("-table"):
                record = mutation.get("table") or mutation.get("nextTable") or mutation["expectedTable"]
                region = record["range"]
                check(receipt["caret"], dict(kind="spreadsheet", sheetId=SHEET,
                                             row=region["row"][0], column=region["column"][0]))
            else:
                last = mutation["changes"][-1] if "changes" in mutation else mutation
                caret = dict(kind="spreadsheet", sheetId=SHEET, row=last["row"], column=last["column"])
                if mutation["type"] == "spreadsheet-splice":
                    caret["indexUtf16"] = mutation["indexUtf16"] + len(mutation["insert"].encode("utf-16-le")) // 2
                check(receipt["caret"], caret)
            read(sender, after)
            wire = root / f"{op}.update"
            call(sender, "diff", "--state-vector-input", vector, "--output", wire)
            if mutation["type"] == "spreadsheet-delete-cell":
                check(wire.read_bytes()[:1], b"\x00")
                check(wire.stat().st_size > 2, True)
            call(receiver, "apply", "--input", wire, op="receive-" + op)
            read(receiver, after)
            state.clear()
            state.update(after)
            counts["updates"] += 1

        number = dict(v=12.5, m="12.50", ct=dict(t="n", fa="0.00"), f="=25/2")
        note = dict(v="金额", m="金额", ps=dict(value="保留", left=None, isShow=False),
                    custom=[True, -123, 1.23, None, {"label": "导入"}])
        sync(left, right, "axis-down", axis("insert-rows"), {(2, 2): original})
        sync(left, right, "axis-right", axis("insert-columns", at=2, count=2), {(2, 4): original})
        sync(right, left, "axis-fill", set_cell(1, 4, None, note), {(2, 4): original, (1, 4): note})
        swap = swap_rows(1, 4, [note, None, original, None])
        sync(left, right, "axis-swap", swap, {(2, 4): note, (1, 4): original})
        for peer in (left, right):
            for op, edit, code in (
                ("axis-stale", swap, "mutation_match_conflict"),
                ("axis-repeat", dict(swap, sourceRows=[0, 0]), "mutation_invalid"),
                ("axis-oversize", dict(swap, columnCount=257), "mutation_invalid"),
                ("axis-empty", axis("insert-columns", count=0), "mutation_invalid"),
                ("axis-bounds", axis("delete-rows", at=1048575, count=2), "mutation_too_large"),
            ):
                before = snapshot(peer[1])
                check(mutate(peer, op, edit, reject=True), "office.collaboration." + code)
                check(snapshot(peer[1]), before)
        sync(left, right, "axis-left", axis("delete-columns", at=1, count=2), {(1, 2): original, (2, 2): note})
        sync(left, right, "axis-drop", axis("delete-rows", at=2), {(1, 2): original})
        sync(left, right, "batch", batch((100, 5, None, note), (2, 0, None, number)),
             {**state, (100, 5): note, (2, 0): number})
        for limit in (1, 2):
            args = ["--find", "金额", "--limit", str(limit)]
            result = call(left, "find", *args)
            check(result, call(right, "find", *args))
            check((result["matches"], result["truncated"]), (2, limit == 1))
            check([hit["indexUtf16"] for hit in result["result"]["matches"]], [2, 0][:limit])

        before = snapshot(left[1])
        check(mutate(left, "axis-formula", axis("insert-rows"), reject=True), "office.collaboration.mutation_invalid")
        check(snapshot(left[1]), before)
        sync(left, right, "axis-cache", swap_rows(2, 0, [number, None]),
             {(1, 2): original, (3, 0): number, (100, 5): note})
        sync(right, left, "axis-cache-back", swap_rows(2, 0, [None, number]),
             {(1, 2): original, (2, 0): number, (100, 5): note})
        modified = dict(number, v=1.23, m="1.23", f="=123/100", ct=dict(t="n", fa="0.000"))
        sync(right, left, "amount", set_cell(2, 0, number, modified), {**state, (2, 0): modified})
        # The old amount is stale but untouched. A format edit must preserve it.
        style = dict(number, ct=dict(number["ct"], style="currency"))
        merged = dict(modified, ct=dict(modified["ct"], style="currency"))
        sync(left, right, "format", set_cell(2, 0, number, style), {**state, (2, 0): merged})

        for peer in (left, right):
            current = read(peer, state)
            unchanged = set_cell(2, 0, merged, merged)
            receipt = mutate(peer, "unchanged", unchanged)
            check((receipt["stateChanged"], receipt["sequence"]), (False, None))
            check(read(peer, state), current)
            before = snapshot(peer[1])
            error = call(peer, "mutate", "--mutation", json.dumps(unchanged), "--if-state-vector", "AA==",
                         op="stale", reject=True)
            check(error, "office.collaboration." + ("state_vector_drift" if peer[0] == k else "stale_state"))
            check(snapshot(peer[1]), before)
            for op, mutation, code in (
                ("conflict", batch((1, 2, original, None), (2, 0, None, original)), "mutation_match_conflict"),
                ("duplicate", batch((0, 1, None, note), (0, 1, None, note)), "mutation_invalid"),
                ("uncomputed", set_cell(7, 2, None, dict(f="=2+2")), "mutation_invalid"),
                ("outside", set_cell(1048576, 0, None, note), "mutation_range_invalid"),
            ):
                before = snapshot(peer[1])
                check(mutate(peer, op, mutation, reject=True), "office.collaboration." + code)
                check(snapshot(peer[1]), before)
                read(peer, state)

        splice = dict(type="spreadsheet-splice", sheetId=SHEET, row=100, column=5, deleteUtf16=2)
        first = dict(note, v="🌍数据数据", m="🌍数据数据")
        sync(left, right, "splice", dict(splice, expectedSlice="金额", indexUtf16=0, insert=first["v"]),
             {**state, (100, 5): first})
        for peer in (left, right):
            before = snapshot(peer[1])
            error = mutate(peer, "split", dict(splice, indexUtf16=1, expectedSlice="数据", insert=""), reject=True)
            check(error, "office.collaboration.mutation_range_invalid")
            check(snapshot(peer[1]), before)
        second = dict(note, v="🌍新数据数据", m="🌍新数据数据")
        sync(right, left, "resplice", dict(splice, expectedSlice="数据", indexUtf16=2, insert="新数据"),
             {**state, (100, 5): second})
        adjacent = dict(v=42, m="42", ct=dict(t="n", fa="0"))
        sync(right, left, "adjacent", set_cell(101, 5, None, adjacent), {**state, (101, 5): adjacent})
        sync(left, right, "move-spliced", swap_rows(100, 5, [second, adjacent]),
             {**state, (100, 5): adjacent, (101, 5): second})
        moved = dict(note, v="🌍新数值数据", m="🌍新数值数据")
        sync(right, left, "edit-moved", dict(splice, row=101, expectedSlice="数据", indexUtf16=3, insert="数值"),
             {**state, (101, 5): moved})
        sync(left, right, "move-back", swap_rows(100, 5, [adjacent, moved]),
             {**state, (100, 5): moved, (101, 5): adjacent})
        sync(right, left, "unfill", batch((101, 5, adjacent, None)),
             {pos: cell for pos, cell in state.items() if pos != (101, 5)})
        third = dict(note, v="替换值", m="替换值")
        sync(left, right, "replace", set_cell(100, 5, moved, third), {**state, (100, 5): third})

        for sender, receiver, label, address in (
            (left, right, "remove-note", (100, 5)), (right, left, "remove-title", (1, 2)),
        ):
            remove = dict(type="spreadsheet-delete-cell", sheetId=SHEET, row=address[0], column=address[1],
                          expectedCell=state[address])
            sync(sender, receiver, label, remove, {p: item for p, item in state.items() if p != address})
            call(receiver, "apply", "--input", initial, op="older-" + label)
            read(receiver, state)

        for peer, reader, client in ((left, aster, 45), (right, k, 46)):
            call(peer, "checkpoint", op="checkpoint")
            read(peer, state)
            saved = root / f"{client}.bin"
            call(peer, "diff", "--output", saved)
            reopened = (reader, root / f"重开 {client}", "third")
            join(reopened, saved, client)
            read(reopened, state)
        # Initialize a separate dense sheet with dataRowLengths [3, 2].
        # After either side extends it the other side must still load every
        # cell, including rows that previously had length zero.
        dense_a = (aster, root / "稠密表", "source")
        dense_k = (k, root / "稠密表.json", "receiver")
        join(dense_a, source, 48)
        shape = root / "rows.bin"
        shape.write_bytes(base64.b64decode("AQIvACgAKQYIY2VsbE1vZGUBdwRkYXRhCAApCgJ9A30CAA==", validate=True))
        call(dense_a, "apply", "--input", shape, op="shape")
        mutate(dense_a, "header", set_cell(1, 1, None, original))
        dense_seed = root / "dense.bin"
        call(dense_a, "diff", "--output", dense_seed)
        join(dense_k, dense_seed, 49)
        state = {(1, 1): original}
        read(dense_k, state)
        sync(dense_k, dense_a, "dense-down", axis("insert-rows"), {(2, 1): original})
        sync(dense_a, dense_k, "dense-right", axis("insert-columns"), {(2, 2): original})
        sync(dense_k, dense_a, "dense-swap", swap_rows(1, 2, [None, original]), {(1, 2): original})
        sync(dense_k, dense_a, "dense-left", axis("delete-columns"), {(1, 1): original})
        sync(dense_k, dense_a, "dense-k", batch((3, 4, None, number), (0, 3, None, note)),
             {**state, (3, 4): number, (0, 3): note})
        sync(dense_a, dense_k, "dense-a", set_cell(5, 1, None, original), {**state, (5, 1): original})

        # Projection exposes cells only. The next writer verifies the live
        # table by supplying the exact expected record, including its ID.
        table_k = (k, root / "表格.json", "tablesK")
        table_a = (aster, root / "表格", "tablesA")
        for peer, client in ((table_k, 50), (table_a, 51)):
            join(peer, initial, client)
        state = {(1, 2): original}
        table = dict(id="table-sales", name="Sales", range=dict(row=[1, 4], column=[2, 3]),
                     columns=[dict(name="金额"), dict(name="Qty")], filters=[], headerRow=True,
                     totalsRow=False, style=dict(family="none"), showFirstColumn=False,
                     showLastColumn=False, showRowStripes=False, showColumnStripes=False)
        revised = dict(table, name="销售", range=dict(row=[2, 6], column=[3, 4]))
        create = dict(type="spreadsheet-create-table", sheetId=SHEET, table=table)
        update = dict(type="spreadsheet-update-table", sheetId=SHEET, tableId=table["id"],
                      expectedTable=table, nextTable=revised)
        remove = dict(type="spreadsheet-delete-table", sheetId=SHEET, tableId=table["id"],
                      expectedTable=revised)
        sync(table_k, table_a, "add-table", create, dict(state))
        check(mutate(table_a, "duplicate-table", create)["stateChanged"], False)
        sync(table_a, table_k, "rename-table", update, dict(state))
        for peer in (table_k, table_a):
            before = snapshot(peer[1])
            check(mutate(peer, "stale-table", update, reject=True), "office.collaboration.mutation_match_conflict")
            check(snapshot(peer[1]), before)
        sync(table_k, table_a, "delete-table", remove, dict(state))
        for peer in (table_k, table_a):
            before = snapshot(peer[1])
            check(mutate(peer, "reserved-table", dict(create, table=revised), reject=True),
                  "office.collaboration.mutation_invalid")
            check(snapshot(peer[1]), before)
        sync(table_a, table_k, "recreate", create, dict(state))
        styled = dict(table, style=dict(family="medium", number=2), showRowStripes=True)
        before = snapshot(table_k[1])
        check(mutate(table_k, "styled", dict(update, nextTable=styled), reject=True),
              "office.collaboration.mutation_invalid")
        check(snapshot(table_k[1]), before)
        sync(table_k, table_a, "resize-table", update, dict(state))
        sync(table_a, table_k, "remove-table", remove, dict(state))
        sync(table_k, table_a, "add-again", create, dict(state))
        linked = dict(v=100, m="100", f="=SUM(Sales[金额])")
        sync(table_a, table_k, "linked", set_cell(5, 6, None, linked), {**state, (5, 6): linked})
        for label, change in (("unsafe-update", update), ("unsafe-delete", dict(remove, expectedTable=table))):
            before = snapshot(table_k[1])
            check(mutate(table_k, label, change, reject=True), "office.collaboration.mutation_invalid")
            check(snapshot(table_k[1]), before)
            read(table_k, state)

        # Aster preserves a styled table's paint on deletion. KOffice
        # must refuse instead of dropping that appearance on conversion.
        styled_a = (aster, root / "带样式的表", "styleA")
        styled_k = (k, root / "带样式的表.json", "styleK")
        join(styled_a, initial, 54)
        mutate(styled_a, "styled-create", dict(create, table=styled))
        styled_update = root / "styled.bin"
        call(styled_a, "diff", "--output", styled_update)
        join(styled_k, styled_update, 55)
        before = snapshot(styled_k[1])
        check(mutate(styled_k, "styled-remove", dict(remove, expectedTable=styled), reject=True),
              "office.collaboration.mutation_invalid")
        check(snapshot(styled_k[1]), before)
        read(styled_k, {(1, 2): original})

        verify_mcp(root, k, aster, initial, original, counts, check, table, revised)
    return dict(hashes=hashes, **counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
