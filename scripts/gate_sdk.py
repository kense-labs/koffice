"""Compile consumers from a relocated SDK with no repository-relative dependencies."""
from collections import Counter
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from sdk_build import BASE, SDK, MCP, SERVER, HEADER, check, current, inventory, signatures
from test_sdk_embedded import EXPECTED_EMBEDDED, check_embedded
from test_sdk_selection import EXPECTED as EXPECTED_SELECTION
from test_sdk_runtime import EXPECTED as EXPECTED_RUNTIME
from sdk_cases import MANIFEST, KINDS, cases, exercise
from toolchain import ROOT, dump_json, k_compiler, require_current_build, sha256_file, tool_env

OUT = ROOT / "target/verification/sdk"
PREVIOUS = ROOT / "verification/abi"
CONSUMER = ROOT / "scripts/native/sdk_consumer.c"
PDF_EXPECTED = dict(ok=True, widths=[640, 1280], navigationWidths=[640, 899, 900, 1280],
                    pageReview=dict(target=1, viewed=2, rotations=[0, 180, 180]),
                    pageChanges=([1, 2, 1, 0] * 4 + [1, 0]) * 2 + [1], viewer=True,
                    readonly=True, writableRestored=True, sourceRetry=True, saveRetries=3,
                    saveLabels=[["Save failed", "保存失败", "Saved", "已保存"]] * 3)
SERVER_EXPECTED = dict(tls=True, batch_recovered=True, rejected_weak_deployment=True, readonly_status=True,
                       live_acl=True, revision=1)
SMOKE = {"ok": True, "rejected": True, "approved": True, "frameChanged": True, "revision": 1}


def inputs():
    files = [Path(__file__), ROOT / "verification/aster/pdf_status.k", CONSUMER, MANIFEST, BASE / "build.json", ROOT / "target/bin/build.json",
             ROOT / "tests/test_collab_persistence.py", ROOT / "tests/test_workspace_recovery.py",
             PREVIOUS / "koffice.h", PREVIOUS / "preview1-host.c"]
    for version in ("preview2", "preview4", "preview5"):
        files.extend(sorted((PREVIOUS / version).glob("*")))
    files.extend(ROOT / f"scripts/{s}.py" for s in (
        "sdk_cases", "test_sdk_mcp", "generate_fixtures", "test_sdk_rooms", "test_sdk_review",
        "test_sdk_pdf_viewer", "pdf_save_labels", "test_pdf_desktop", "aster_journeys",
        "sdk_walk", "gate_collaboration", "test_sdk_embedded", "test_sdk_runtime", "test_sdk_server", "test_sdk_selection", "sdk_contract"))
    files.extend(row[1] for row in cases())
    return {str(f.relative_to(ROOT)): sha256_file(f) for f in files}


# Cold K consumer compilations may run alongside the full frozen suite.
# Keep all runtime checks on their own shorter deadlines.
K_BUILD_TIMEOUT = 1200


def environment(root):
    env = tool_env()
    for k in list(env):
        if k.startswith(("KOFFICE_", "DYLD_", "LD_LIBRARY_")):
            del env[k]
    env["K_HOME"] = str(root / "consumer-cache")
    return env


def compile_host(root, source, name):
    dest = root / name
    flags = ["-fobjc-arc", "-framework", "Cocoa"] if source.suffix == ".m" else ["-std=c11"]
    subprocess.run(["clang", "-Wall", "-Wextra", "-Werror", "-Wno-unused-parameter", *flags, source,
                    "-Iinclude", "-Llib", "-lkoffice", "-Wl,-rpath,@loader_path/lib", "-o", dest],
                   cwd=root, env=environment(root), check=True, timeout=60)
    return dest


def build_consumer(root):
    source = root / CONSUMER.name
    shutil.copyfile(CONSUMER, source)
    return compile_host(root, source, "sdk-consumer")


def counts():
    return dict(Counter(kind if valid else "invalid" for kind, _, valid in cases()))


def check_legacy_host(root):
    # Compile against only the frozen header. Link the object to the relocated
    # library and run both branches without recompiling the host.
    old = (PREVIOUS / "koffice.h").read_text()
    new = (root / HEADER).read_text()
    status = r"KO_(\w+)\s*=\s*(-?\d+)"
    old_api = signatures(old, False)
    new_api = signatures(new, False)
    check(len(old_api) == 34 and all(new_api.get(k) == v for k, v in old_api.items()) and
          set(re.findall(status, old)) <= set(re.findall(status, new)), "Preview 1 ABI regressed")
    env = environment(root)
    subprocess.run(["clang", "-std=c11", "-Werror", "-c", PREVIOUS / "preview1-host.c",
                    "-o", "legacy.o"], cwd=root, env=env, check=True, timeout=60)
    subprocess.run(["clang", "legacy.o", "-Llib", "-lkoffice", "-Wl,-rpath,@loader_path/lib",
                    "-o", "legacy"], cwd=root, env=env, check=True, timeout=60)
    for response in (b"n\n", b"y\n"):
        output = subprocess.check_output([root / "legacy"], cwd=root, env=env, input=response, timeout=30)
        check(output.endswith(b"# Notes\nReviewed\n") == (response == b"y\n"), "Legacy decision changed")
    return len(old_api)


def check_preview(root, env, number, count):
    frozen = PREVIOUS / f"preview{number}"
    source = (frozen / "koffice.h").read_text()
    header = (root / HEADER).read_text()
    old, new = signatures(source, False), signatures(header, False)
    status = r"KO_(\w+)\s*=\s*(-?\d+)"
    check(len(old) == count and all(new.get(name) == sig for name, sig in old.items())
          and set(re.findall(status, source)) <= set(re.findall(status, header)), f"Preview {number} ABI regressed")
    if number in (4, 5):
        app = compile_host(root, frozen / "host.c", f"preview{number}-host")
        subprocess.run([app], cwd=root, env=env, check=True, timeout=30)
        return len(old)
    # Compile against the headers used by the previous consumer, then load
    # the relocated library. Do not rebuild that consumer with the new header.
    app = compile_host(root, frozen / "macos.m", "preview2-host")
    observed = subprocess.check_output([app, root / "assets/fonts", "--smoke"], cwd=root, env=env, timeout=60)
    check(json.loads(observed) == SMOKE, "Previous native review workflow regressed")
    shutil.copyfile(frozen / "host.k", root / "preview2.k")
    subprocess.run([k_compiler(), "build", "--offline", "--locked", "preview2.k", "-o", "preview2-k"],
                   cwd=root, env=env, check=True, timeout=K_BUILD_TIMEOUT)
    check(subprocess.check_output([root / "preview2-k"], cwd=root, env=env, timeout=30)
          == b"# Notes\nReviewed\n", "Previous K consumer regressed")
    return len(old)


def valid_review(rows):
    if not isinstance(rows, dict) or set(rows) != {"docx", "xlsx"}:
        return False
    for row in rows.values():
        if not isinstance(row, dict) or row.get("revision") != 2:
            return False
        if not all(row.get(k) is True for k in ("batch_atomic", "batch_reloaded", "identity_rejected", "legacy_rejected", "viewer_rejected",
                                                "stale_rejected", "retry_rejected", "converged")):
            return False
        if not all(re.fullmatch(r"[0-9a-f]{64}", row.get(k, "")) for k in ("before_sha256", "after_sha256")):
            return False
        if row["before_sha256"] == row["after_sha256"]:
            return False
    return (rows["xlsx"].get("lost_ack_reconciled") is True and
            rows["xlsx"].get("batch_lost_ack_reconciled") is True)


def check_report(report):
    manifest = current()
    require_current_build()
    expected = inputs()
    if report["inputs"] != expected:
        changed = sorted(p for p in expected.keys() | report["inputs"].keys()
                         if expected.get(p) != report["inputs"].get(p))
        raise RuntimeError(f"SDK gate inputs changed: {changed}")
    check(report["ok"] is True and report["gate"] == "sdk"
          and report.get("preview2_abi") == 43 and report.get("preview4_abi") == 53
          and report.get("preview5_abi") == 56 and report.get("selection") == EXPECTED_SELECTION
          and json.dumps(report.get("pdf_viewer"), sort_keys=True) == json.dumps(PDF_EXPECTED, sort_keys=True)
          and report.get("runtime") == EXPECTED_RUNTIME
          and report.get("direct_edit") == EXPECTED_EMBEDDED and report.get("server") == SERVER_EXPECTED
          and report.get("previous_abi") == 34 and report.get("save_recovery") is True
          and valid_review(report.get("review"))
          and report["abi"] == manifest["abi"] and report["files"] == counts()
          and report["macos"] == SMOKE and report["embedded"] == list(KINDS)
          and set(report["rooms"]["formats"]) == set(KINDS)
          and all(f["revision"] == 1 and f["export_bytes"] > 0 for f in report["rooms"]["formats"].values())
          and report["rooms"].get("pilot_retries") is True
          and report["rooms"]["actor_mismatch_rejected"] is True
          and report["rooms"]["operation_conflicts_rejected"] is True
          and report["rooms"]["live_downgrade"] is True and report["rooms"]["revoked_export_rejected"] is True
          and report["mcp"] is True and report["k_host"] is True and report["c_host"] is True
          and report["persistence"] is True, "Stale or incomplete SDK verification")


def gate():
    require_current_build()
    manifest = current()
    report = dict(gate="sdk", inputs=inputs(), abi=manifest["abi"])
    with tempfile.TemporaryDirectory(prefix="koffice sdk ") as tmp:
        root = Path(tmp) / "relocated"
        shutil.copytree(SDK, root)
        check(root.resolve().is_relative_to(ROOT) is False, "SDK consumer must be outside this checkout")
        check(inventory(root) == manifest["artifacts"], "Incomplete SDK copy")
        env = environment(root)
        report["previous_abi"] = check_legacy_host(root)
        report["preview2_abi"] = check_preview(root, env, 2, 43)
        report["preview4_abi"] = check_preview(root, env, 4, 53)
        report["preview5_abi"] = check_preview(root, env, 5, 56)
        for section, script, options in (("selection", "test_sdk_selection", []),
                                         ("pdf_viewer", "test_sdk_pdf_viewer", []),
                                         ("runtime", "test_sdk_runtime", []),
                                         ("server", "test_sdk_server", ["--server", root / SERVER])):
            # Only the pixel oracle compiles a K reference. Keep SDK consumers isolated.
            test_env = dict(env, KOFFICE_K_COMPILER=str(k_compiler())) if section == "pdf_viewer" else env
            output = subprocess.check_output([sys.executable, "-B", ROOT / f"scripts/{script}.py",
                                              "--sdk", root, *options], cwd=root, env=test_env, timeout=180)
            report[section] = json.loads(output)
        for name in ("host", "room"):
            subprocess.run([k_compiler(), "build", "--offline", "--locked", f"examples/{name}.k",
                            "-o", root / name], cwd=root, env=env, check=True, timeout=K_BUILD_TIMEOUT)
        report["k_host"] = subprocess.check_output([root / "host"], cwd=root, env=env, timeout=30) == b"# Notes\nReviewed\n"
        c = compile_host(root, root / "examples/host.c", "host-c")
        for answer, approved in ((b"n\n", False), (b"y\n", True)):
            data = subprocess.check_output([c], cwd=root, input=answer, env=env, timeout=30)
            proposal = json.loads(data.splitlines()[0])
            check(proposal["approved"] is False and proposal["baseRevision"] == 0
                  and proposal["operations"] == [{"action": "type_text", "text": "Reviewed"}]
                  and data.endswith(b"# Notes\nReviewed\n") == approved, "C host approval mismatch")
        report["c_host"] = True
        app = compile_host(root, root / "examples/macos.m", "host-mac")
        fonts = root / "assets/fonts"
        report["macos"] = json.loads(subprocess.check_output([app, fonts, "--smoke"], cwd=root, env=env, timeout=60))
        check(report["macos"] == SMOKE, "Native host approval did not reach the editor")
        report["direct_edit"] = check_embedded(app, fonts, env)
        cli = build_consumer(root)
        seen = Counter()
        report["embedded"] = []
        for i, (kind, path, valid) in enumerate(cases()):
            exercise(cli, fonts, kind, path, i % 10, "ai" if valid else "invalid", root)
            seen[kind if valid else "invalid"] += 1
            if valid and kind not in report["embedded"]:
                exercise(cli, fonts, kind, path, i % 10, "embed", root)
                report["embedded"].append(kind)
        report["files"] = dict(seen)
        subprocess.run([sys.executable, ROOT / "scripts/test_sdk_mcp.py", root / MCP],
                       cwd=root, env=env, check=True, timeout=120)
        report["mcp"] = True
        from test_sdk_rooms import exercise as test_rooms
        room_work = root / "room-cases"
        room_work.mkdir()
        report["rooms"] = test_rooms(root / "room", room_work)
        from test_sdk_review import exercise as review
        report["review"] = review(root)
    subprocess.run([sys.executable, "-B", "tests/test_collab_persistence.py"], cwd=ROOT, env=environment(BASE),
                   check=True, timeout=180)
    subprocess.run([sys.executable, "-B", "tests/test_workspace_recovery.py"], cwd=ROOT,
                   env=environment(BASE), check=True, timeout=180)
    report.update(persistence=True, save_recovery=True, ok=True)
    check_report(report)
    dump_json(OUT / "report.json", report)
    print(f"SDK gate passed ({len(report['abi'])} exports, {sum(seen.values())} files, K/C/macOS hosts, MCP and rooms)")


if __name__ == "__main__":
    (OUT / "report.json").unlink(missing_ok=True)
    gate()
