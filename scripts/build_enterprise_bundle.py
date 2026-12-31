"""Assemble an unsigned enterprise candidate bundle (release.bundle + build.json) for a target scope.

Signing (build.sig) must be performed separately in the isolated build authority environment
using the private key paired with verification/ga/builder.pem.
"""
import argparse
import hashlib
import io
import json
from pathlib import Path
import tarfile

import enterprise_candidate as ec
import gate_ga as ga
from toolchain import ROOT


def _add_bytes(tar: tarfile.TarFile, arcname: str, data: bytes, mode: int = 0o644):
    info = tarfile.TarInfo(name=arcname)
    info.size = len(data)
    info.mode = mode
    info.mtime = 0
    info.uid = 0
    info.gid = 0
    info.uname = ""
    info.gname = ""
    tar.addfile(info, io.BytesIO(data))


def _add_file(tar: tarfile.TarFile, arcname: str, src: Path, executable: bool = False):
    data = src.read_bytes()
    mode = 0o755 if executable else 0o644
    _add_bytes(tar, arcname, data, mode=mode)
    return hashlib.sha256(data).hexdigest()


def build_bundle(scope: str, out_dir: Path, version: str = None, channel_override: str = None) -> dict:
    ga.require(scope in ec.TARGETS, f"unsupported scope: {scope}")
    files = ga.sources(ROOT)
    source = ga.canonical(files)
    contract = ga.parse((ROOT / "sdk/contract.json").read_bytes())["capabilities"]
    ver = version or contract["version"]
    sdk_channel = channel_override or contract["channel"]
    target = ec.TARGETS[scope]
    identity = {
        "product": "koffice",
        "channel": ec.CHANNEL,
        "source": source,
        "scope": scope,
        "target": target,
        "version": ver,
    }

    dest_dir = (out_dir / scope).resolve()
    dest_dir.mkdir(parents=True, exist_ok=True)
    bundle_path = dest_dir / "release.bundle"
    exe = ".exe" if scope == "windows" else ""
    components = []

    def record(arcname: str, digest: str, lic: str = "Apache-2.0"):
        components.append({
            "type": "file",
            "name": arcname,
            "bom-ref": arcname,
            "hashes": [{"alg": "SHA-256", "content": digest}],
            "licenses": [{"license": {"id": lic}}],
        })

    with tarfile.open(bundle_path, mode="w:gz", compresslevel=6) as tar:
        if scope == "enterprise":
            srv = ROOT / "target/bin/koffice-server"
            ga.require(srv.is_file(), f"missing built server binary: {srv}")
            record("bin/koffice-server", _add_file(tar, "bin/koffice-server", srv, executable=True))
            for rel, arc in (
                ("deploy/private-cloud.json", "deployment/private-cloud.json"),
                ("deploy/offline.json", "deployment/offline.json"),
            ):
                p = ROOT / rel
                ga.require(p.is_file(), f"missing deploy manifest: {rel}")
                record(arc, _add_file(tar, arc, p))
            for name in sorted(k for k in files if k.startswith("deploy/postgres/") and k.endswith(".sql")):
                record(name, _add_file(tar, name, ROOT / name))
        else:
            sdk_files = {}
            for src_rel, arc, is_exe in (
                ("target/bin/koffice" + exe, "bin/koffice" + exe, scope != "windows"),
                ("target/bin/koffice-cli" + exe, "bin/koffice-cli" + exe, scope != "windows"),
                ("target/sdk/koffice/bin/koffice-sdk-mcp" + exe, "sdk/bin/koffice-sdk-mcp" + exe, scope != "windows"),
                ("target/sdk/koffice/lib/" + ec.LIBRARIES[scope], "sdk/lib/" + ec.LIBRARIES[scope], scope != "windows"),
            ):
                p = ROOT / src_rel
                ga.require(p.is_file(), f"missing built artifact: {src_rel}")
                dig = _add_file(tar, arc, p, executable=is_exe)
                record(arc, dig)
                if arc.startswith("sdk/"):
                    sdk_files[arc[4:]] = dig
            for name in sorted(files):
                if name.startswith(("packages/", "assets/fonts/")) or name in ("k.lock", "k.kcl"):
                    arc = "sdk/" + name
                    lic = "OFL-1.1" if name.startswith("assets/fonts/") else "Apache-2.0"
                    dig = _add_file(tar, arc, ROOT / name)
                    record(arc, dig, lic=lic)
                    sdk_files[arc[4:]] = dig
                elif name.startswith("sdk/"):
                    dig = _add_file(tar, name, ROOT / name)
                    record(name, dig)
                    sdk_files[name[4:]] = dig
            sdk_manifest = {
                "channel": sdk_channel,
                "version": ver,
                "target": target,
                "capabilities": dict(contract, version=ver, channel=sdk_channel),
                "files": sdk_files,
            }
            sdk_bytes = json.dumps(sdk_manifest, ensure_ascii=False, sort_keys=True, indent=2).encode("utf-8") + b"\n"
            _add_bytes(tar, "sdk/sdk.json", sdk_bytes)
            record("sdk/sdk.json", hashlib.sha256(sdk_bytes).hexdigest())

        ent_bytes = json.dumps(identity, ensure_ascii=False, sort_keys=True, indent=2).encode("utf-8") + b"\n"
        _add_bytes(tar, "enterprise.json", ent_bytes)
        sbom = {
            "bomFormat": "CycloneDX",
            "specVersion": "1.5",
            "version": 1,
            "metadata": {
                "component": {
                    "type": "application",
                    "name": f"koffice-{scope}",
                    "version": ver,
                    "licenses": [{"license": {"id": "Apache-2.0"}}],
                }
            },
            "components": sorted(components, key=lambda c: c["name"]),
        }
        sbom_bytes = json.dumps(sbom, ensure_ascii=False, sort_keys=True, indent=2).encode("utf-8") + b"\n"
        _add_bytes(tar, "sbom.json", sbom_bytes)

    artifact_sha = ga.hash_file(bundle_path)
    toolchain_sha = ga.hash_file(ROOT / "k.lock")
    build_statement = {
        "gate": "ga-build-v1",
        **identity,
        "artifact": artifact_sha,
        "toolchain_sha256": toolchain_sha,
    }
    build_path = dest_dir / "build.json"
    build_path.write_text(json.dumps(build_statement, ensure_ascii=False, sort_keys=True, indent=2) + "\n", encoding="utf-8")
    return {
        "scope": scope,
        "bundle": str(bundle_path),
        "build_json": str(build_path),
        "artifact": artifact_sha,
        "components": len(components),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scope", required=True, choices=sorted(ec.TARGETS))
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--version", default=None)
    parser.add_argument("--sdk-channel", default=None)
    args = parser.parse_args()
    print(json.dumps(build_bundle(args.scope, args.output, args.version, args.sdk_channel), ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
