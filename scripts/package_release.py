#!/usr/bin/env python3
"""Reproducible Signed Enterprise GA Release Packager.
Packages compiled native binaries (`koffice`, `koffice-cli`), bundled Noto fonts + OFL licenses,
frozen formal verification lock (`verification/policy.lock`) & dependency lock (`k.lock`),
emits deterministic sorted `SHA256SUMS.txt`, signs it with pure-K RFC 8032 Ed25519
(`koffice-cli sign`), and verifies the signature with `koffice-cli verify-sig`.
"""
import hashlib
import json
import os
import shutil
import subprocess
from pathlib import Path

from toolchain import ROOT

# Deterministic release-signing test key (override with KOFFICE_RELEASE_SEED_HEX in CI/prod)
DEFAULT_RELEASE_SEED_HEX = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"


def sha256_file(p: Path) -> str:
    h = hashlib.sha256()
    with p.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> None:
    cli = ROOT / "target/bin/koffice-cli"
    gui = ROOT / "target/bin/koffice"
    if not cli.is_file() or not gui.is_file():
        raise SystemExit("Build binaries first via `python3 scripts/toolchain.py build`.")

    bundle = ROOT / "target/release/koffice-enterprise-ga"
    if bundle.exists():
        shutil.rmtree(bundle)
    (bundle / "bin").mkdir(parents=True)
    (bundle / "assets/fonts").mkdir(parents=True)
    (bundle / "verification").mkdir(parents=True)

    shutil.copy2(gui, bundle / "bin/koffice")
    shutil.copy2(cli, bundle / "bin/koffice-cli")
    shutil.copy2(ROOT / "verification/policy.lock", bundle / "verification/policy.lock")
    shutil.copy2(ROOT / "k.lock", bundle / "k.lock")
    for f in sorted((ROOT / "assets/fonts").iterdir()):
        if f.is_file():
            shutil.copy2(f, bundle / "assets/fonts" / f.name)

    # Emit deterministic sorted SHA256SUMS.txt
    lines = []
    for p in sorted(bundle.rglob("*")):
        if p.is_file():
            rel = p.relative_to(bundle).as_posix()
            lines.append(f"{sha256_file(p)}  {rel}")
    sums_path = bundle / "SHA256SUMS.txt"
    sums_path.write_text("\n".join(lines) + "\n", encoding="utf-8")

    # Sign SHA256SUMS.txt using pure-K RFC 8032 Ed25519
    seed_hex = os.environ.get("KOFFICE_RELEASE_SEED_HEX", DEFAULT_RELEASE_SEED_HEX)
    sig_path = bundle / "release-manifest.sig.json"
    sign_proc = subprocess.run(
        [str(cli), "sign", str(sums_path), "--key-hex", seed_hex, "--output", str(sig_path), "--json"],
        cwd=ROOT, capture_output=True, text=True, check=True,
    )
    sig_data = json.loads(sign_proc.stdout)["data"]

    # Verify the signed manifest immediately using pure-K Ed25519 verify-sig
    verify_proc = subprocess.run(
        [str(cli), "verify-sig", str(sums_path),
         "--pub-hex", sig_data["publicKeyHex"],
         "--sig-hex", sig_data["signatureHex"], "--json"],
        cwd=ROOT, capture_output=True, text=True, check=True,
    )
    assert json.loads(verify_proc.stdout)["data"]["valid"] is True

    print(
        f"RELEASE BUNDLE PACKAGED & ED25519-SIGNED: {bundle} "
        f"({len(lines)} files, pub={sig_data['publicKeyHex'][:16]}..., sha256={sig_data['sha256'][:16]}...)"
    )


if __name__ == "__main__":
    main()
