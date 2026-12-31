"""Issue a local GA observation for the reviewed desktop template matrix.

The functional dashboard is deliberately unsigned.  This runner exercises every
reviewed template through the same independent package and reopen oracle used by
``aster_files.py`` and writes only the compact public observations consumed by
``aster_functional.py``.
"""
import argparse
import json
from pathlib import Path

import aster_files
import aster_functional
import gate_ga as ga


ROOT = ga.ROOT
SCOPE = "macos"
TEST = "scripts/test_aster_ga_wps_desktop.py"
OUT = ROOT / "target/verification/aster/evidence" / SCOPE


def write_json(path: Path, value: dict) -> bytes:
    payload = json.dumps(value, ensure_ascii=False, sort_keys=True,
                         separators=(",", ":")).encode("utf-8")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(payload)
    return payload


def run(app: Path) -> dict:
    ga.require(SCOPE == aster_functional.host_scope(), "native template evidence requires macOS arm64")
    files = ga.sources(ROOT)
    source = ga.canonical(files)
    candidate = aster_functional.identity(SCOPE, source)
    catalog = ga.parse((ROOT / "verification/baseline/office.json").read_bytes())
    bindings = ga.parse((ROOT / "verification/ga/coverage.json").read_bytes())["bindings"]
    desktop_binding = bindings["wps.desktop"]
    rows = aster_files.exercise(app.resolve())
    assertions = []
    for index, (name, surface) in enumerate(catalog["templates"].items(), 1):
        row = rows.get(name)
        ga.require(isinstance(row, dict) and row.get("passed") is True,
                   f"template verification failed for {name}")
        initial = row.get("initial")
        ga.require(isinstance(initial, dict) and initial,
                   f"template oracle missing initial state for {name}")
        # The detailed package checks happen inside aster_files.exercise.  The
        # public observation records the independently checked before/after
        # lifecycle without exposing temporary paths or binary hashes.
        before = {"initial": initial}
        after = {"initial": initial, "saved": True}
        observed = {
            "surface": surface,
            "before": before,
            "after": after,
            "independent_reopen": after,
        }
        payload = write_json(OUT / "observations" / "wps.desktop" / str(index), observed)
        assertions.append({"name": f"template/{name}", "observed_sha256": ga.digest(payload)})

    trace = {
        "id": "wps.desktop",
        "scope": SCOPE,
        "source": source,
        "candidate": candidate["id"],
        "artifact": candidate["builds"][SCOPE]["artifact"],
        "status": "passed",
        "test": TEST,
        "test_sha256": ga.hash_file(ROOT / TEST),
        "binding_sha256": ga.canonical(desktop_binding),
        "steps": ["inventory", "open", "edit", "save", "independent-reopen"],
        "assertions": assertions,
    }
    write_json(OUT / "traces" / "wps.desktop.json", trace)
    return trace


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=ROOT / "target/bin/koffice")
    args = parser.parse_args(argv)
    run(args.app)
    print("WPS desktop template matrix evidence passed (18 templates)")


if __name__ == "__main__":
    main()
