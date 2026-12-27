"""Compare session lifecycle, persistence, and overwrite safety on real MCP servers."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory

from aster_mcp import server
from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file

TOOLS = ("open", "create", "validate", "list", "save", "close")


def revision(file):
    return dict(archiveBytes=file.stat().st_size, sha256=sha256_file(file))


def exercise(cli, reference):
    k, aster = cli.resolve(strict=True), reference.resolve(strict=True)
    hashes = [sha256_file(k), sha256_file(aster)]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()
    discovered = {}

    def check(label, actual, expected):
        if actual != expected:
            raise AssertionError((label, str(actual)[:320], str(expected)[:320]))
        totals["checks"] += 1

    for binary, role, other in ((aster, "aster", k), (k, "koffice", aster)):
        with TemporaryDirectory(prefix="MCP 会话 ") as directory:
            root = Path(directory).resolve()
            source = root / "原文.docx"
            copied = root / "副本.docx"
            with server(binary, root) as tool:
                def call(name, sid="z", **args):
                    if name not in ("list", "validate", "tools/list"):
                        args["session"] = sid
                    totals[role] += 1
                    return tool(name, **args)

                def reject(result, code, legacy=None):
                    expected = legacy if legacy and binary == k else code
                    check("error", result.get("code"), expected)
                    check("message", bool(result.get("message")), True)
                    check("details", isinstance(result.get("details"), dict), True)
                    if expected != code:
                        check("native cause", result["causeCode"], code)
                    return result["details"]

                def edit(sid, text):
                    mutation = dict(operation="add-paragraph", parent="/body", text=text)
                    reply = call("apply_batch", sid, mutations=[mutation])
                    check("not persisted", reply["persisted"], False)
                    check("dirty", reply["document"]["dirty"], True)
                    return reply["document"]

                def verify(file, doc):
                    data = call("validate", file=file.name)
                    check("revision", doc["revision"], revision(file))
                    check("validated", data["revision"], doc["revision"])
                    check("path", doc["path"], str(file))
                    check("validation path", data["path"], str(file))
                    digest = "packageSha256" if binary == k else "contentSha256"
                    check("content", data[digest], doc["contentSha256"])
                    if binary == k:
                        check("compatibility archive digest", data["contentSha256"], sha256_file(file))

                inventory = {item["name"]: item for item in call("tools/list")}
                discovered[role] = {}
                for item in TOOLS:
                    entry = inventory["office_" + item]
                    spec = entry["inputSchema"]
                    discovered[role][item] = (entry["annotations"], sorted(spec.get("required", [])),
                                               sorted(spec["properties"]))
                check("empty", call("list"), dict(count=0, sessions=[]))
                for sid in ("", "bad id", "a/b", "会话"):
                    reject(call("create", sid, file="bad.docx"), "use.session.invalid_id")
                    check("no creation", (root / "bad.docx").exists(), False)
                reject(call("create", file="invalid.txt"), "use.office.package_extension_unsupported")
                reject(call("open", file="missing.docx"), "use.office.package_open_failed")
                reject(call("validate", file="missing.docx"), "use.office.package_open_failed")
                first = call("create", file=source.name)
                verify(source, first)
                initial = source.read_bytes()
                reject(call("create", file="else.docx"), "use.office.session_exists")
                check("duplicate", (root / "else.docx").exists(), False)
                reject(call("create", "other", file=source.name), "use.office.package_exists")
                check("absolute", call("open", file=str(source)), first)
                check("relative", call("open", file="./" + source.name), first)
                details = reject(call("open", file=source.name, readOnly=True), "use.office.session_exists")
                check("conflict path", details["path"], str(source))
                readonly = call("open", "ro", file=source.name, readOnly=True)
                check("read only", readonly["readOnly"], True)
                reject(call("save", "ro"), "use.office.read_only", "use.office.session_immutable")
                reject(call("apply_batch", "ro", mutations=[dict(operation="add-paragraph", parent="/body", text="x")]),
                       "use.office.read_only", "use.office.session_immutable")
                older = call("open", "a", file=source.name)
                staged = edit("z", "Head")
                check("source revision", staged["revision"], first["revision"])
                check("modified digest", staged["contentSha256"] != first["contentSha256"], True)
                check("reopen dirty", call("open", file=str(source)), staged)
                sessions = call("list")
                check("count", sessions["count"], 3)
                check("states", {s["session"]: s for s in sessions["sessions"]}, dict(a=older, z=staged, ro=readonly))
                reject(call("close"), "use.office.unsaved_changes")
                reject(call("save", output=source.name), "use.office.package_exists")
                reject(call("save", output="wrong.xlsx"), "use.office.package_kind_mismatch")
                check("wrong file absent", (root / "wrong.xlsx").exists(), False)
                check("not persisted", source.read_bytes(), initial)
                saved = call("save")["document"]
                check("clean", saved["dirty"], False)
                verify(source, saved)
                check("other program", invoke(other, "get", source, "/body/p[1]")["node"]["text"], "Head")
                current = source.read_bytes()
                prior = edit("a", "Branch")
                for args in ({}, dict(overwrite=True), dict(output="./" + source.name, overwrite=True)):
                    details = reject(call("save", "a", **args), "use.office.save_conflict", "use.office.revision_mismatch")
                    check("expected bytes", details["expectedBytes"], older["revision"]["archiveBytes"])
                    check("expected hash", details["expectedSha256"], older["revision"]["sha256"])
                    check("actual hash", sha256_file(source) in details["current"], True)
                    check("no rollback", source.read_bytes(), current)
                    check("still dirty", call("open", "a", file=source.name), prior)
                copied.write_bytes(b"keep existing")
                reject(call("save", "a", output=copied.name), "use.office.package_exists")
                check("existing untouched", copied.read_bytes(), b"keep existing")
                fork = call("save", "a", output=copied.name, overwrite=True)["document"]
                verify(copied, fork)
                check("session rebound", call("open", "a", file=copied.name), fork)
                check("copy cross-open", invoke(other, "get", copied, "/body/p[1]")["node"]["text"], "Branch")
                check("source retained", source.read_bytes(), current)
                check("close", call("close", "a")["path"], str(copied))
                reject(call("close", "a"), "use.office.session_missing", "use.office.session_not_found")
                check("ro close", call("close", "ro")["closed"], True)
                edit("z", "Unsaved")
                check("discard", call("close", discard=True)["discarded"], True)
                check("discarded bytes", source.read_bytes(), current)
                check("closed", call("list"), dict(count=0, sessions=[]))
                removed = root / "removed.docx"
                call("create", "removed", file=removed.name)
                edit("removed", "Pending")
                removed.unlink()
                reject(call("save", "removed", output="./" + removed.name, overwrite=True),
                       "use.office.save_conflict", "use.office.revision_mismatch")
                check("no recreation", removed.exists(), False)
                recovered = root / "recovered.docx"
                recovery = call("save", "removed", output=recovered.name)["document"]
                verify(recovered, recovery)
                check("recovered text", invoke(other, "get", recovered, "/body/p[1]")["node"]["text"], "Pending")
                call("close", "removed")
                for i in range(64):
                    slot = call("open", f"s{i}", file=source.name, readOnly=True)
                    check("open slot", slot["session"], f"s{i}")
                reject(call("open", "overflow", file=source.name), "use.office.session_limit")
                check("capacity", call("list")["count"], 64)
                call("close", "s0")
                check("reuse", call("open", "other", file=copied.name)["path"], str(copied))
                check("intact", call("get", "s63", path="/body/p[1]")["node"]["text"], "Head")
    check("discovery", discovered["koffice"], discovered["aster"])
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
