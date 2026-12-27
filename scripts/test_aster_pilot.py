"""Migrate files created by Aster, co-edit using the standalone service and reopen in Aster."""
from hashlib import sha256
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

import gate_ga as ga
from gate_collaboration import ACTORS, Room
from gate_sdk import K_BUILD_TIMEOUT, environment
from sdk_build import BASE, SDK, MIGRATE, SERVER, check, current
from sdk_walk import Library
from test_aster_migration import fingerprint
from test_sdk_review import STALE, READ_ONLY, approval, compare_exports, connection, verify_xml
from test_sdk_rooms import peer, submission
from test_sdk_server import invoke, serve
from toolchain import ROOT, aster_office_baseline, dump_json, k_compiler, sha256_file

OUT = ROOT / "target/verification/aster-pilot"
KINDS = ("docx", "xlsx")


def inputs():
    return {str(p.relative_to(ROOT)): sha256_file(p) for p in (
        BASE / "build.json", ROOT / "verification/baseline/office.json",
        *(ROOT / "scripts" / (name + ".py") for name in (
            "test_aster_pilot", "test_aster_migration", "test_sdk_server", "gate_collaboration",
            "test_sdk_rooms", "test_sdk_review", "gate_sdk", "sdk_walk")))}


def create_files(call, folder):
    folder.mkdir()
    doc, sheet = (folder / ("pilot." + k) for k in KINDS)
    call("create", doc)
    for line in ("甲方采购合同", "付款期限为30日。", "附件一"):
        call("add", doc, "/body", "--type", "paragraph", "--text", line)
    call("create", sheet)
    for cell, value in zip(("A1", "B1", "C1", "A2", "B2", "C2"), ("项目", "单价", "两件合计", "服务费", "100", "0")):
        call("set", sheet, "/Sheet1/" + cell, "--number" if value.isdigit() else "--text", value)


def coedit(lib, root, seed_file, call):
    kind = seed_file.suffix[1:]
    work = root / kind
    work.mkdir(mode=0o700)
    room = Room(work, seed_file)
    server, ca = root / SERVER, root / "tls/ca.der"
    args = [server, "--open", room.seed, "--serve-room", room.journal, "--members", room.members,
            "--room-port", "0", "--room-bind", "127.0.0.1", "--room-tls", ca.parent]
    seed = seed_file.read_bytes()
    verify_xml(kind, seed, seed, False, False)
    if kind == "docx":
        manual = dict(action="replace_text", find="甲方", text="委托方")
        ops = [dict(action="replace_text", find="30日", text="待审期限"),
               dict(action="replace_text", find="待审期限", text="45日 <复核 & 确认>")]
    else:
        manual = dict(action="set_number", sheet=0, row=1, col=1, number="125.5")
        ops = [dict(action="set_number", sheet=0, row=1, col=2, number="2"),
               dict(action="set_formula", sheet=0, row=1, col=2, formula="=B2*2")]
    with serve(args, room), peer(root / "room", room, ca, "edit") as writer, \
            connection(lib, room, ca, "owner") as owner:
        initial = room.journal.read_bytes()
        document = initial.splitlines()[0].split()[-1].decode()
        check(len(initial.splitlines()) == 1 and compare_exports(lib, owner, writer, 0) == seed,
              "New room had history or altered the migrated file")
        with approval(lib, owner, 0, document, ops, b"0"*64, seed) as (ids, stale_digest, _):
            check(room.journal.read_bytes() == initial, "Preview published a change")
            check(writer(submission(0, "human", manual))["status"] == 1, "Human edit failed")
            checkpoint = room.journal.read_bytes()
            check(lib.call("room_apply", owner, *ids) == STALE and room.journal.read_bytes() == checkpoint,
                  "Old approval survived a concurrent edit")
        latest = compare_exports(lib, owner, writer, 1)
        verify_xml(kind, seed, latest, True, False)
        with approval(lib, owner, 1, document, ops, stale_digest, latest) as (ids, digest, preview):
            verify_xml(kind, seed, preview, True, True)
            check(room.journal.read_bytes() == checkpoint and lib.call("room_apply", owner, *ids) == 2
                  and lib.call("room_apply", owner, *ids) == READ_ONLY, "Approval did not commit once")
            check(compare_exports(lib, owner, writer, 2) == preview, "Peers differ from approved bytes")
        log = room.journal.read_bytes()
        events = [json.loads(v) for v in log.splitlines()[1:]]
        check([(e["actor"], e["rev"], e["id"]) for e in events] ==
              [(ACTORS["edit"], 1, "human"), (ACTORS["owner"], 2, digest.decode())], "History mismatch")
        checksum, commands = events[1]["text"].split("\n", 1)
        check(events[1]["kind"] == 16 and json.loads(commands) == ops
              and checksum == sha256(preview).hexdigest(), "Batch content mismatch")
    # serve() kills the process. Reopen as a fresh viewer against the same log.
    with serve(args, room), connection(lib, room, ca, "view") as reader:
        check(lib.call("room_pull", reader) == 2 and lib.read("room_export", reader, 2) == preview,
              "Service restart lost an acknowledged review")
    check(room.journal.read_bytes() == log and room.seed.read_bytes() == seed, "Replay changed original bytes")
    exported = work / ("published." + kind)
    exported.write_bytes(preview)
    call("validate", exported)
    if kind == "docx":
        text = call("view", exported, "text")["result"]["text"]
        check("委托方采购合同" in text and "45日 <复核 & 确认>" in text, "Aster read different contract text")
    else:
        for cell, number in (("B2", 125.5), ("C2", 251)):
            node = call("get", exported, "/Sheet1/" + cell)["node"]
            check(float(node.get("value", node.get("text"))) == number, "Aster read a different report")
    check(exported.read_bytes() == preview, "Independent reopen changed published file")
    return dict(seed=room.digest, published=checksum, revision=2, batch_size=len(ops),
                stale_rejected=True, viewer_recovered=True, aster_reopened=True)


def exercise():
    current()
    reference = aster_office_baseline()
    before = sha256_file(reference)
    files = inputs()
    with tempfile.TemporaryDirectory(prefix="koffice pilot ") as tmp:
        home = Path(tmp).resolve()
        src, dst, root = home / "export", home / "batch", home / "sdk"
        env = dict(PATH="/usr/bin:/bin", HOME=str(home), TMPDIR=str(home), ASTER_NO_AUTO_INSTALL="1")

        def run(exe, *args):
            result = subprocess.run([exe, *args], cwd=home, env=env, capture_output=True, timeout=60)
            check(result.returncode == 0, f"{exe.name} {args[0]} failed: {result.stdout[:360]!r}")
            data = ga.parse(result.stdout)
            check(data["ok"] is True, f"Failed {args[0]}")
            return data

        def aster(*args):
            return run(reference, *args, "--json")["data"]

        check(aster("--version")["version"] == ga.parse((ROOT/"verification/baseline/office.json").read_bytes())["cli"],
              "Reference CLI version mismatch")
        create_files(aster, src)
        original = fingerprint(src)
        shutil.copytree(SDK, root)
        migrator = root / MIGRATE
        pin = run(migrator, "dry-run", src, dst)["batchSha256"]
        run(migrator, "import", src, dst, "--expect", pin)
        invoke([root / SERVER, "--init-room-tls", root / "tls", "--room-host", "127.0.0.1"])
        subprocess.run([k_compiler(), "build", "--offline", "--locked", "examples/room.k", "-o", root/"room"],
                       check=True, cwd=root, env=environment(root), timeout=K_BUILD_TIMEOUT)
        lib = Library(root)
        try:
            kinds = {k: coedit(lib, root, dst / "ready/files" / ("pilot." + k), aster) for k in KINDS}
        finally:
            status = lib.call("runtime_destroy", lib.runtime)
            lib.lib.k_exit()
            check(status == 0, "SDK handle leaked")
        check(fingerprint(src) == original and run(migrator, "verify", src, dst)["batchSha256"] == pin,
              "Migration changed original files or archival copies")
    current()
    check(files == inputs() and sha256_file(reference) == before, "Pilot inputs changed")
    return dict(gate="aster-pilot", ok=True, synthetic=True, reference=before, inputs=files, formats=kinds)


def check_report(report):
    current()
    check(report["gate"] == "aster-pilot" and report["synthetic"] is True and report["ok"] is True
          and report["reference"] == sha256_file(aster_office_baseline()) and report["inputs"] == inputs()
          and set(report["formats"]) == set(KINDS), "Stale or incomplete pilot")
    for row in report["formats"].values():
        check(row["revision"] == row["batch_size"] == 2 and row["published"] != row["seed"]
              and all(re.fullmatch("[a-f0-9]{64}", row[k]) for k in ("published", "seed"))
              and all(row[k] is True for k in ("stale_rejected", "viewer_recovered", "aster_reopened")),
              "Missing pilot checks")


if __name__ == "__main__":
    path = OUT / "report.json"
    path.unlink(missing_ok=True)
    result = exercise()
    check_report(result)
    dump_json(path, result)
    print("Synthetic Aster DOCX/XLSX pilot passed migration, K/C co-edit, reapproval, restart and Aster reopen")
