"""CycloneDX file inventory for a verified KOffice delivery archive."""
import hashlib
from pathlib import Path
import tarfile


def inventory_bom(archive: Path, expected, digest, product, version):
    """Verify archive and payload independently of the staging directory."""
    def component(kind, name, checksum, license_id=None):
        item = {"type": kind, "name": name, "bom-ref": name,
                "hashes": [{"alg": "SHA-256", "content": checksum}]}
        if license_id:
            item["licenses"] = [{"license": {"id": license_id}}]
        return item

    def license_for(rel: str) -> str:
        if rel.startswith("assets/fonts/") or "/fonts/" in rel:
            return "OFL-1.1"
        if rel.startswith("assets/templates/") or "/templates/" in rel:
            return "MIT"
        return "Apache-2.0"

    entries = {}
    with archive.open("rb") as stream:
        sha = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            sha.update(chunk)
        if sha.hexdigest() != digest:
            raise ValueError("Archive digest differs from verified delivery")
        stream.seek(0)
        with tarfile.open(fileobj=stream, mode="r:gz") as package:
            for item in package:
                rel = item.name.removeprefix("koffice/")
                if (not item.isfile() or item.name != "koffice/" + rel or rel in entries
                        or rel not in expected or any(s in ("", ".", "..") for s in rel.split("/"))):
                    raise ValueError(f"Unexpected delivery file {item.name}")
                with package.extractfile(item) as data:
                    sha = hashlib.sha256()
                    for chunk in iter(lambda: data.read(1024 * 1024), b""):
                        sha.update(chunk)
                if sha.hexdigest() != expected[rel]:
                    raise ValueError(f"Digest mismatch for {item.name}")
                entries[rel] = component("file", item.name, sha.hexdigest(), license_for(rel))
    if not entries or entries.keys() != expected.keys():
        raise ValueError("Incomplete delivery inventory")
    main = component("application" if product == "KOffice Desktop" else "library", product, digest, "Apache-2.0")
    main["version"] = version
    main["properties"] = [
        {"name": "koffice:archive", "value": archive.name},
        {"name": "koffice:toolchain", "value": "klang-v0.9.2"},
    ]
    ordered = [entries[key] for key in sorted(entries)]
    return {"bomFormat": "CycloneDX", "specVersion": "1.5", "version": 1,
            "metadata": {"component": main},
            "components": ordered,
            "dependencies": [{"ref": product, "dependsOn": [c["bom-ref"] for c in ordered]}]}
