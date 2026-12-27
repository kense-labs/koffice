"""Build and re-exercise the single-machine macOS server evaluation archive."""
import json
import platform
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from sdk_build import SDK, SERVER, VERSION, check, current, inventory
from sdk_package import archive, unpack_verified
from test_postgres_adapter import MIGRATION, SOURCES
from test_s3_adapter import SOURCES as OBJECT_SOURCES, exercise
from toolchain import ROOT, dump_json, k_compiler, sha256_file, tool_env

OUT = ROOT / "target/server"
CLIENT = "bin/ledger-client"
OBJECTS = "bin/objects-client"
TOOLS = frozenset((SERVER, CLIENT, OBJECTS))
POSTGRES = "deploy/postgres"
S3 = "deploy/s3"
# No state directories, room journals, credentials or arbitrary local docs.
FILES = {
    SERVER: SDK / SERVER,
    "README.md": ROOT / "deploy/preview.md",
    "examples/contract.docx": ROOT / "verification/fixtures/docx/doc_01.docx",
    **{POSTGRES + "/" + p.name: p for p in
       (*SOURCES, MIGRATION, MIGRATION.parent / "README.md", MIGRATION.parent / "ADAPTER.md")},
    **{S3 + "/" + p.name: p for p in (*OBJECT_SOURCES, ROOT / S3 / "README.md")},
}


def check_delivery(bundle, files, folder):
    root = folder / "koffice"
    unpack_verified(bundle, root, files, TOOLS)
    # Use a separate process per SDK runtime. Only the archive supplies
    # server executables and migrations, and the SDK supplies a test client.
    observed = subprocess.check_output(
        [sys.executable, "-B", ROOT / "scripts/test_sdk_server.py", "--server", root / SERVER, "--sdk", SDK],
        cwd=folder, timeout=240)
    server = json.loads(observed)
    check(server["tls"] and server["batch_recovered"] and server["readonly_status"], "Server restart failed")
    results = exercise(folder, root / OBJECTS, root / CLIENT, root / POSTGRES / MIGRATION.name)
    for kind in ("docx", "xlsx"):
        record = results["formats"][kind]
        check(all(record[k] is True for k in ("published", "full_version_reviewed", "receipt_replayed",
                                              "conditional_write", "version_pinned", "sdk_reopened",
                                              "independent_xml")), f"Incomplete {kind} adapter check")
    check(inventory(root) == files, "Server checks modified the unpacked bundle")
    return dict(server=server, adapters=results)


def main():
    check(sys.platform == "darwin" and platform.machine() == "arm64" and "-preview." in VERSION,
          "Only a macOS arm64 developer preview can be packaged here")
    sdk = current()
    before = {name: sha256_file(path) for name, path in FILES.items()}
    OUT.mkdir(parents=True, exist_ok=True)
    name = f"koffice-server-{VERSION}-macos-arm64.tar.gz"
    with tempfile.TemporaryDirectory(dir=OUT) as temp:
        work = Path(temp)
        stage = work / "source"
        for rel, source in FILES.items():
            check(source.is_file() and not source.is_symlink(), f"Invalid package input {rel}")
            dest = stage / rel
            dest.parent.mkdir(exist_ok=True, parents=True)
            shutil.copyfile(source, dest)
        contents = dict(before)
        for directory, binary in ((POSTGRES, CLIENT), (S3, OBJECTS)):
            build = work / Path(directory).name
            build.mkdir()
            for source in (stage / directory).glob("*.k"):
                shutil.copyfile(source, build / source.name)
            subprocess.run([k_compiler(), "build", "--offline", "client.k", "-o", stage / binary],
                           cwd=build, env=tool_env(), check=True, timeout=240)
            contents[binary] = sha256_file(stage / binary)
        check(inventory(stage) == contents, "Deployment inputs changed")
        dump_json(stage / "manifest.json", dict(channel="server-preview", version=VERSION, arch="macos-arm64",
                                               backend="single-writer-journal", files=contents,
                                               standalone_adapters=["postgres", "s3"], enterprise_ready=False))
        files = inventory(stage)
        artifact = work / name
        archive(stage, artifact, files, TOOLS)
        digest = sha256_file(artifact)
        with tempfile.TemporaryDirectory(prefix="KOffice server delivery ") as folder:
            check(not Path(folder).resolve().is_relative_to(ROOT), "Unpack outside the checkout")
            checks = check_delivery(artifact, files, Path(folder))
        check(sha256_file(artifact) == digest and sdk == current()
              and before == {key: sha256_file(value) for key, value in FILES.items()}, "Preview inputs changed")
        dump_json(work / (name + ".json"), dict(archive=name, channel="server-preview", version=VERSION,
                                                sha256=digest, checks=checks, files=files))
        (work / (name + ".sha256")).write_text(f"{digest}  {name}\n")
        for suffix in ("", ".json", ".sha256"):
            (work / (name + suffix)).replace(OUT / (name + suffix))
    print(f"Verified unpacked server, PostgreSQL and S3 adapters: {OUT / name}")


if __name__ == "__main__":
    main()
