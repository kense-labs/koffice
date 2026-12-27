"""Freeze four authenticated enterprise builds without publishing or running them."""
import argparse
import json
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unicodedata

import gate_ga as ga

CANDIDATE = ga.OUT / "candidate"
TARGETS = {"macos": "macos-arm64", "windows": "windows-x64", "linux": "linux-x64",
           "enterprise": "private-linux-x64"}
LIBRARIES = {"macos": "libkoffice.dylib", "windows": "koffice.dll", "linux": "libkoffice.so"}
CHANNEL = "enterprise-candidate"
PARTS = ("build.json", "build.sig", "release.bundle")


def native_header(scope, header):
    # Catch foreign architecture mixups before running anything. Desktop
    # macOS candidates use a thin arm64 image, services use x86-64 Linux.
    if scope == "macos":
        return header.startswith(bytes.fromhex("cffaedfe0c000001"))
    if scope == "windows":
        offset = int.from_bytes(header[60:64], "little")
        return header.startswith(b"MZ") and offset >= 64 and header[offset:offset+6] == bytes.fromhex("504500006486")
    return header.startswith(b"\x7fELF\x02\x01") and header[18:20] == b"\x3e\0"


def check_contract(root, contract):
    # sdk_contract.py generates both public declarations. Comparing the
    # package with the checkout alone also accepts stale generated files.
    header = ga.file_at(root, "sdk/include/koffice.h").read_text(encoding="utf-8")
    runtime = ga.file_at(root, "packages/koffice_sdk/contract.k").read_text(encoding="utf-8")
    versions = re.findall(r'^#define\s+KO_SDK_VERSION\s+"([^"]+)"', header, re.M)
    ga.require(versions == [contract["version"]], "SDK header version differs from contract")
    versions = re.findall(r'^fn sdk_version\(\).*?return "([^"]+)"', runtime, re.M)
    capabilities = re.findall(r'^fn capabilities\(\).*?return """(.*?)"""', runtime, re.M)
    ga.require(versions == [contract["version"]] and len(capabilities) == 1 and
               ga.canonical(ga.parse(capabilities[0])) == ga.canonical(contract),
               "SDK runtime capabilities differ from contract")


def verify_bundle(path, identity, files, contract):
    # Inspect without extracting or executing binary content. Require a distinct
    # package contract even if the outer provenance happens to be signed.
    scope = identity["scope"]
    exe = ".exe" if scope == "windows" else ""
    metadata = {"enterprise.json", "sbom.json"}
    if scope == "enterprise":
        bound = {name: value for name, value in files.items()
                 if name.startswith("deploy/postgres/") and name.endswith(".sql")}
        ga.require(ga.LEDGER_SQL in bound, "missing document ledger migration")
        must_have = {"bin/koffice-server", "deployment/private-cloud.json", "deployment/offline.json", *bound}
    else:
        bound = {"sdk/" + name: value for name, value in files.items()
                 if name.startswith(("packages/", "assets/fonts/")) or name in ("k.lock", "k.kcl")}
        bound.update({name: digest for name, digest in files.items() if name.startswith("sdk/")})
        metadata.add("sdk/sdk.json")
        must_have = {"bin/koffice" + exe, "bin/koffice-cli" + exe, "sdk/bin/koffice-sdk-mcp" + exe,
                     "sdk/lib/" + LIBRARIES[scope], *bound}
    seen, names, manifests, sdk_files = set(), set(), {}, {}
    try:
        with tarfile.open(path, mode="r:gz") as archive:
            for item in archive:
                name = item.name
                p = PurePosixPath(name)
                normalized = unicodedata.normalize("NFC", name).casefold()
                ga.require(item.isfile() and not item.issparse() and normalized not in names and
                           not p.is_absolute() and str(p) == name and ".." not in p.parts and
                           "\\" not in name and ":" not in name, f"unsafe or duplicate member {name}")
                seen.add(name)
                names.add(normalized)
                if name in metadata:
                    ga.require(0 < item.size <= 16 * 1024 * 1024, f"invalid manifest size {name}")
                    with archive.extractfile(item) as stream:
                        manifests[name] = ga.parse(stream.read())
                if scope == "enterprise" and normalized.startswith("deploy/postgres/") and normalized.endswith(".sql"):
                    ga.require(name in bound and item.size > 0, f"unknown or empty PostgreSQL migration {name}")
                if scope != "enterprise" and name.startswith("sdk/") and name != "sdk/sdk.json":
                    with archive.extractfile(item) as stream:
                        sdk_files[name[4:]] = ga.hash_stream(stream)
                if name in bound:
                    if scope == "enterprise":
                        with archive.extractfile(item) as stream:
                            actual = ga.hash_stream(stream)
                    else:
                        actual = sdk_files[name[4:]]
                    ga.require(actual == bound[name], f"wrong package source {name}")
                elif name in must_have or name == "sdk/bin/koffice-server" + exe:
                    ga.require(item.size > 0, f"empty member {name}")
                    if name.startswith(("bin/", "sdk/bin/", "sdk/lib/")):
                        with archive.extractfile(item) as stream:
                            ga.require(native_header(scope, stream.read(4096)), f"wrong native target for {name}")
                        if scope != "windows":
                            ga.require(item.mode & 0o111, f"not executable {name}")
    except (tarfile.TarError, EOFError) as exc:
        raise ValueError(f"invalid enterprise bundle for {scope}") from exc
    ga.require((must_have | metadata) <= seen, f"incomplete enterprise bundle for {scope}")
    ga.require(manifests["enterprise.json"] == identity, f"wrong enterprise identity for {scope}")
    ga.require(bool(manifests["sbom.json"]), "missing supply chain inventory")
    if scope != "enterprise":
        sdk = manifests["sdk/sdk.json"]
        ga.require(sdk["channel"] == "enterprise" and sdk["version"] == identity["version"]
                   and sdk["target"] == TARGETS[scope], "preview or mismatched SDK manifest")
        if "capabilities" in sdk:
            ga.require(ga.canonical(sdk["capabilities"]) == ga.canonical(contract), "stale SDK capabilities")
        if "files" in sdk:
            ga.require(sdk["files"] == sdk_files, "stale SDK file inventory")


def validate(root, directory, files):
    """Re-read build statements and the actual bytes, including on promotion."""
    config = ga.parse(ga.file_at(root, "verification/ga/builder.json").read_bytes())
    pins = ga.parse(ga.file_at(root, "verification/ga/authorities.json").read_bytes())
    ga.require(set(config) == {"builder"} and config["builder"] is not None,
               "no reviewed enterprise build authority")
    ga.require(set(pins) == set(ga.SCOPES), "unknown authority scope")
    ga.require(config["builder"] not in pins.values(), "build and acceptance authorities must be distinct")
    public_keys = set()
    for name, pin in {**config, **pins}.items():
        if pin is None:
            continue
        key = ga.file_at(root, f"verification/ga/{name}.pem")
        ga.require(ga.hash_file(key) == pin, f"unreviewed public key for {name}")
        der = subprocess.check_output(["openssl", "pkey", "-pubin", "-in", key, "-outform", "DER"],
                                      stderr=subprocess.PIPE, timeout=15)
        ga.require(der and der not in public_keys, "reused authority key")
        public_keys.add(der)
    source = ga.canonical(files)
    contract = ga.parse(ga.file_at(root, "sdk/contract.json").read_bytes())["capabilities"]
    ga.require(contract["channel"] == "enterprise", "preview SDK contract cannot be promoted")
    check_contract(root, contract)
    builds, versions = {}, set()
    for scope, target in TARGETS.items():
        folder = directory / scope
        raw = ga.file_at(folder, "build.json").read_bytes()
        signature = ga.file_at(folder, "build.sig")
        ga.verify_signature(root, "builder", config["builder"], raw, signature)
        row = ga.parse(raw)
        version = row["version"]
        ga.require(isinstance(version, str) and version == contract["version"] and
                   re.fullmatch(r"(0|[1-9][0-9]*)(\.(0|[1-9][0-9]*)){2}", version),
                   "expected a stable enterprise version")
        identity = dict(product="koffice", channel=CHANNEL, source=source, scope=scope, target=target, version=version)
        ga.require(row["gate"] == "ga-build-v1" and all(row[k] == v for k, v in identity.items())
                   and re.fullmatch("[0-9a-f]{64}", row["toolchain_sha256"]), f"wrong build identity for {scope}")
        path = ga.file_at(folder, "release.bundle")
        ga.require(row["artifact"] == ga.hash_file(path), f"wrong enterprise artifact for {scope}")
        verify_bundle(path, identity, files, contract)
        builds[scope] = dict(artifact=row["artifact"], statement=ga.digest(raw), signature=ga.hash_file(signature))
        versions.add(version)
    ga.require(len(versions) == 1, "enterprise bundle version mismatch")
    result = dict(source=source, version=versions.pop(), builds=builds)
    return dict(result, id=ga.canonical(result))


def copy_inputs(source, dest):
    for scope in TARGETS:
        (dest / scope).mkdir()
        for name in PARTS:
            shutil.copyfile(ga.file_at(source / scope, name), dest / scope / name)


def checked_candidate(root, files):
    path = root / CANDIDATE
    candidate = validate(root, path, files)
    ga.require(ga.parse(ga.file_at(path, "candidate.json").read_bytes()) == candidate,
               "modified enterprise candidate")
    return candidate


def stage(root, inputs):
    target = root / CANDIDATE
    ga.require(target.resolve() == target and not target.exists(), "candidate exists or unsafe path")
    files = ga.sources(root)
    approved = validate(root, inputs, files)
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
        stage_dir = Path(tmp) / "candidate"
        stage_dir.mkdir()
        copy_inputs(inputs, stage_dir)
        ga.require(validate(root, stage_dir, files) == approved and ga.sources(root) == files,
                   "inputs changed during candidate creation")
        (stage_dir / "candidate.json").write_text(json.dumps(approved, indent=2) + "\n", encoding="utf-8")
        stage_dir.rename(target)
    return approved


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inputs", required=True, type=Path)
    args = parser.parse_args()
    try:
        candidate = stage(ga.ROOT, args.inputs.absolute())
        print("Local enterprise candidate only", candidate["version"], candidate["id"])
    except ga.ERRORS as exc:
        print("Enterprise candidate blocked:", exc, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
