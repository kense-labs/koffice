"""Portable, test-only storage for reviewed Aster frames. No baseline updates."""
import argparse
import hashlib
import io
import json
import tarfile
import tempfile
from pathlib import Path

from gate_visual_parity import OUT, REFERENCE_LOCK, contract, lock_key


def image_files(manifest, expected, digest):
    if not digest or hashlib.sha256(manifest).hexdigest() != digest:
        raise ValueError("Aster manifest is not the reviewed platform reference")
    data = json.loads(manifest)
    if data["contract"] != expected:
        raise ValueError("Collector, fixtures or platform differ from the Aster archive")
    files = {}
    for scene in expected["scenes"]:
        name = scene["name"]
        files[name + ".png"] = data["images"][name]
        files[name + ".regions.json"] = data["regions"][name]
    return files


def pack(source, archive, expected, digest):
    raw = (source / "manifest.json").read_bytes()
    files = image_files(raw, expected, digest)
    with tempfile.TemporaryDirectory(dir=archive.parent) as temp:
        tmp = Path(temp) / archive.name
        with tarfile.open(tmp, "w:xz", preset=6) as tar:
            for name, sha in [("manifest.json", digest), *sorted(files.items())]:
                value = (source / name).read_bytes()
                if hashlib.sha256(value).hexdigest() != sha:
                    raise ValueError(f"Unreviewed file {name}")
                member = tarfile.TarInfo(name)
                member.size = len(value)
                tar.addfile(member, io.BytesIO(value))
        if archive.exists():
            raise FileExistsError(archive)
        tmp.rename(archive)


def restore(archive, dest, expected, digest):
    if dest.exists():
        raise FileExistsError(dest)
    dest.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as temp:
        stage = Path(temp) / "full"
        stage.mkdir()
        # Extract only the files declared in the reviewed manifest. Never
        # pass archive paths, modes, permissions or symlinks to the OS.
        with tarfile.open(archive, "r|xz") as tar:
            remaining = {"manifest.json": digest}
            for member in tar:
                if member.name not in remaining or not member.isfile() or not 0 < member.size <= 32 * 1024 * 1024:
                    raise ValueError(f"Unexpected archive member {member.name}")
                data = tar.extractfile(member).read()
                if hashlib.sha256(data).hexdigest() != remaining.pop(member.name):
                    raise ValueError(f"Changed reference {member.name}")
                if member.name == "manifest.json":
                    remaining = image_files(data, expected, digest)
                (stage / member.name).write_bytes(data)
            if remaining:
                raise ValueError("Aster archive is incomplete")
        stage.rename(dest)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pack", action="store_true")
    args = parser.parse_args()
    expected = contract(False)
    key = lock_key(expected)
    digest = json.loads(REFERENCE_LOCK.read_text("utf-8")).get(key)
    if not digest:
        raise SystemExit(f"No reviewed Aster baseline for {key}")
    archive = REFERENCE_LOCK.parent / (key + ".tar.xz")
    directory = OUT / "visual-baseline/full"
    if args.pack:
        pack(directory, archive, expected, digest)
        print(f"Archived {len(expected['scenes'])} references to {archive}")
    else:
        restore(archive, directory, expected, digest)
        print(f"Restored {len(expected['scenes'])} references to {directory}")


if __name__ == "__main__":
    main()
