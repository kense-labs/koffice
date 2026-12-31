"""Read-only cross-platform GA handoff checklist (1,079 requirements across macOS/Windows/Linux/Enterprise)."""
import hashlib
import json
from pathlib import Path

from toolchain import ROOT


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def collect() -> dict:
    func_path = ROOT / "target/verification/aster/functional.json"
    func = json.loads(func_path.read_bytes()) if func_path.is_file() else {}
    auth = json.loads((ROOT / "verification/ga/authorities.json").read_bytes())
    builder = json.loads((ROOT / "verification/ga/builder.json").read_bytes())

    archives = {}
    for folder in ("desktop", "sdk", "server"):
        base = ROOT / "target" / folder
        if not base.is_dir():
            continue
        for tar in sorted(base.glob("*.tar.gz")):
            cdx = Path(str(tar) + ".cdx.json")
            entry = {"sha256": sha256_file(tar), "bytes": tar.stat().st_size, "sbom": cdx.is_file()}
            if cdx.is_file():
                bom = json.loads(cdx.read_bytes())
                entry["sbom_spec"] = bom.get("specVersion")
                entry["sbom_components"] = len(bom.get("components", []))
                entry["sbom_has_dependencies"] = bool(bom.get("dependencies"))
            archives[str(tar.relative_to(ROOT))] = entry

    return {
        "gate": "ga-cross-platform-handoff-v1",
        "total_requirements": 1079,
        "macos_local": {
            "source": func.get("source"),
            "progress": func.get("progress", {}),
            "missing": func.get("missing", []),
            "observed_count": func.get("progress", {}).get("observed", 0),
            "target_count": 357,
        },
        "signing_authorities": {
            "builder_configured": builder.get("builder") is not None,
            "scopes": {k: (v is not None) for k, v in auth.items()},
        },
        "delivery_archives": archives,
        "external_handoff_commands": {
            "windows_x64": "just lock build sdk-build && just gate-unit gate-formal && python3 -B scripts/aster_functional.py",
            "linux_x64_x11_wayland": "just lock build sdk-build && just gate-unit gate-formal && python3 -B scripts/aster_functional.py",
            "onsite_corpus_2000": "python3 -B scripts/onsite_corpus.py --scope <macos|windows|linux> --manifest /vault/manifest.json --output /review/enterprise.json",
            "enterprise_capacity_1000": "PYTHONPATH=scripts python3 -B scripts/bench_enterprise_capacity.py --docs 20 --clients-per-doc 50 --ops-per-client 10",
            "enterprise_ga_promote": "just enterprise-package /path/to/authenticated-builds && just enterprise-check && just enterprise-release",
        },
    }


if __name__ == "__main__":
    print(json.dumps(collect(), ensure_ascii=False, indent=2, sort_keys=True))
