"""Archive only the verified SDK preview, preserving executable permissions."""
import argparse
import gzip
import hashlib
import json
import platform
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile

from gate_bombadil import check_report as check_office
from gate_bombadil_formats import check_report as check_format_walk
from gate_bombadil_sdk import check_report as check_walk
from gate_sdk import SMOKE, check_report as check_sdk, compile_host, environment
from package_release import check_model_reports, check_release_reports
from sdk_build import BASE, LIBRARY, MCP, SERVER, MIGRATE, SDK, VERSION, check, current, inventory
from office_sbom import inventory_bom
from toolchain import ROOT, dump_json, k_compiler, sha256_file


SDK_EXECUTABLES = frozenset((LIBRARY, MCP, SERVER, MIGRATE))


def archive(source, output, files, executables=SDK_EXECUTABLES):
    with output.open("wb") as raw, gzip.GzipFile(filename="", fileobj=raw, mode="wb", mtime=0) as zipped:
        with tarfile.open(mode="w", fileobj=zipped) as tar:
            for rel in sorted(files):
                src = source / rel
                info = tar.gettarinfo(str(src), "koffice/" + rel)
                check(info.isfile() and info.name == "koffice/" + rel, f"Invalid SDK entry {rel}")
                info.uid = info.gid = info.mtime = 0
                info.uname = info.gname = ""
                info.mode = 0o755 if rel in executables else 0o644
                with src.open("rb") as stream:
                    tar.addfile(info, stream)


def unpack_verified(artifact, root, files, executables=SDK_EXECUTABLES):
    root.mkdir()
    with tarfile.open(artifact, "r:gz") as tar:
        for member in tar:
            rel = member.name.removeprefix("koffice/")
            check(member.isfile() and member.name == "koffice/" + rel and rel in files
                  and not Path(rel).is_absolute() and ".." not in Path(rel).parts,
                  f"Unexpected member {rel}")
            check(member.mode == (0o755 if rel in executables else 0o644), f"Mode mismatch {rel}")
            path = root / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            with tar.extractfile(member) as stream, path.open("xb") as dest:
                shutil.copyfileobj(stream, dest)
            path.chmod(member.mode)
    check(inventory(root) == files, "Unpacked SDK differs from the verified build")


def check_delivery(artifact, files, native):
    with tempfile.TemporaryDirectory(prefix="koffice delivery ") as temp:
        root = Path(temp) / "koffice"
        check(not root.resolve().is_relative_to(ROOT), "SDK must be unpacked outside the checkout")
        unpack_verified(artifact, root, files)
        env = environment(root)
        subprocess.run(["codesign", "--verify", "--strict", root / LIBRARY],
                       cwd=root, env=env, check=True, timeout=30)
        subprocess.run([k_compiler(), "build", "--offline", "--locked", "examples/host.k", "-o", "host-k"],
                       cwd=root, env=env, check=True, timeout=300)
        expected = b"# Notes\nReviewed\n"
        check(subprocess.check_output([root / "host-k"], cwd=root, env=env, timeout=30) == expected,
              "Unpacked K host failed")
        host = compile_host(root, root / "examples/host.c", "host-c")
        for answer in (b"n\n", b"y\n"):
            data = subprocess.check_output([host], cwd=root, input=answer, env=env, timeout=30)
            check(data.endswith(expected) == (answer == b"y\n"), "Unpacked C host failed")
        info = json.loads(subprocess.check_output([root / SERVER, "--version"], cwd=root, env=env, timeout=30))
        check(info.get("app") == "koffice-server" and info.get("singleWriter") is True, "Unpacked server mismatch")
        from test_aster_migration import exercise as verify_migration
        result = dict(k=True, c=True, library_verified=True, server=info, migration=verify_migration(root / MIGRATE))
        if native:
            app = compile_host(root, root / "examples/macos.m", "host-mac")
            result["macos"] = json.loads(subprocess.check_output(
                [app, root / "assets/fonts", "--smoke"], cwd=root, env=env, timeout=60))
            check(result["macos"] == SMOKE, "Unpacked AppKit host failed")
            from test_sdk_embedded import check_embedded
            result["direct_edit"] = check_embedded(app, root / "assets/fonts", env)
        return result


def report_hashes(names):
    reports = {}
    for name in names:
        data = (ROOT / "target/verification" / name / "report.json").read_bytes()
        check(json.loads(data)["ok"] is True, f"{name} no longer passes")
        reports[name] = hashlib.sha256(data).hexdigest()
    return reports


def local_evidence(names):
    # Only an integration archive. Release checks always require the full
    # independent desktop evidence, including the native keyboard and mouse.
    data = {name: json.loads((ROOT / f"target/verification/{name}/report.json").read_bytes()) for name in names}
    check(all(row["gate"] == name and row["ok"] is True for name, row in data.items()), "Failed local checks")
    check_sdk(data["sdk"])
    check_walk(data["bombadil-sdk"])
    check_format_walk(data["bombadil-formats"])
    check_office(data["bombadil-headless"], headless=True)
    check_model_reports(data["formal"])
    check(data["unit"]["k_lock_sha256"] == sha256_file(ROOT / "k.lock")
          and data["formal"]["smt"]["lock_sha256"] == sha256_file(ROOT / "verification/policy.lock")
          and data["perf"]["build_manifest"] == sha256_file(ROOT / "target/bin/build.json"),
          "Local verification is stale")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--integration", action="store_true", help="Local SDK integration archive, no desktop release")
    args = parser.parse_args()
    names = ("unit", "formal", "sdk", "e2e", "ab-cli-mcp", "collaboration", "bombadil-sdk",
             "bombadil-formats", "pure-k", "boundaries", "perf", "baseline")
    names += ("bombadil-headless",) if args.integration else ("native-e2e", "bombadil", "bombadil-markdown", "aster-pilot", "room-drafts", "bombadil-drafts")
    reports = report_hashes(names)
    build = sha256_file(BASE / "build.json")
    if args.integration:
        local_evidence(names)
        channel = "integration"
    else:
        check_release_reports()
        channel = "preview"
    manifest = current()
    suffix = "-integration" if args.integration else ""
    artifact = BASE / f"koffice-sdk-{VERSION}-macos-{platform.machine()}{suffix}.tar.gz"
    with tempfile.TemporaryDirectory(dir=BASE) as temp:
        local = Path(temp) / artifact.name
        archive(SDK, local, manifest["artifacts"])
        digest = sha256_file(local)
        delivery = check_delivery(local, manifest["artifacts"], not args.integration)
        check(digest == sha256_file(local), "Archive changed during delivery checks")
        check(manifest == current(), "SDK changed while packaging")
        check(build == sha256_file(BASE / "build.json") and reports == report_hashes(names),
              "SDK build or verification reports changed during packaging")
        bom = inventory_bom(local, manifest["artifacts"], digest, "KOffice SDK", VERSION)
        sidecar = local.with_suffix(".gz.cdx.json")
        dump_json(sidecar, bom)
        sidecar.replace(artifact.with_suffix(".gz.cdx.json"))
        local.replace(artifact)
    artifact.with_suffix(".gz.sha256").write_text(f"{digest}  {artifact.name}\n")
    dump_json(artifact.with_suffix(".gz.json"), dict(archive=artifact.name, sha256=digest, reports=reports,
              build=build, version=VERSION, channel=channel, unpacked_hosts=delivery,
              includes_native_desktop_verification=not args.integration))
    print(f"SDK {channel} archive {artifact} ({len(manifest['artifacts'])} files, SHA-256 {digest})")


if __name__ == "__main__":
    main()
