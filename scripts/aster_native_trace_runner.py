"""Plan native Aster traces without fabricating release evidence.

The Aster GA checker accepts a trace only when a reviewed test/oracle binding,
exact ACL step sequence, native window evidence, and an independently checked
observation are all present.  Existing journey probes intentionally cover only
parts of the ACL.  This command inventories those gaps and produces a
machine-readable plan.  It never writes ``target/verification/aster/evidence``
and never emits a trace that could be mistaken for a passed case.
"""
from collections import Counter
import argparse
import json
from pathlib import Path
import platform
import sys

import aster_catalog
import aster_journeys

ROOT = Path(__file__).resolve().parents[1]
COVERAGE = ROOT / "verification/ga/coverage.json"
AUTHORITIES = ROOT / "verification/ga/authorities.json"
NATIVE_REPORT = ROOT / "target/verification/native-e2e/report.json"


def _load_json(path):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def _driver_for(name):
    probe = aster_journeys.PROBES.get(name)
    if probe is None:
        # The 234 markdown-matrix scenarios and one controls scenario have no
        # native Aster probe in this checkout.  Existing matrix evidence, when
        # present, is useful functional evidence, but it is not an AppKit
        # window trace.
        return "uncovered" if name not in {"markdown-matrix"} else "unknown"
    if name in aster_journeys.FOCUS:
        return "appkit-focus-only"
    # Every existing probe runs the K desktop script or a K host helper.
    # Neither path proves that the complete ACL sequence reached a native
    # AppKit responder, so keep one explicit diagnostic category.
    return "desktop-script-probe"


def _scenario_plan(catalog, coverage):
    bindings = coverage.get("bindings", {}) if isinstance(coverage, dict) else {}
    partial = coverage.get("partial_tests", {}) if isinstance(coverage, dict) else {}
    partial_by_case = {}
    for test, ids in partial.items():
        for key in ids:
            partial_by_case.setdefault(key, []).append(test)

    entries = []
    for key, row in catalog["scenarios"].items():
        # Scenario IDs are reviewed as scenario.<suite>.<name>.
        _, suite, name = key.split(".", 2)
        driver = _driver_for(name)
        blockers = []
        binding = bindings.get(key)
        if binding is None:
            blockers.append("missing-reviewed-binding")
            blockers.append("missing-independent-oracle")
        # No current probe executes every ACL action through an AppKit window.
        if driver != "appkit-native-complete":
            blockers.append("full-native-step-sequence-unverified")
        if driver == "appkit-focus-only":
            blockers.append("native-evidence-covers-focus-marker-only")
        if driver == "desktop-script-probe":
            blockers.append("probe-is-desktop-script-or-K-host")
        if driver == "uncovered":
            blockers.append("no-functional-probe")
        entries.append({
            "id": key,
            "suite": suite,
            "name": name,
            "steps": len(row["steps"]),
            "assertions": len(row["assertions"]),
            "driver": driver,
            "partial_tests": partial_by_case.get(key, []),
            "reviewed_binding": binding is not None,
            "blockers": blockers,
        })
    return entries


def plan(root=ROOT):
    """Return a diagnostic inventory. No trace or observation is created."""
    catalog = aster_catalog.load(root)
    coverage = _load_json(root / COVERAGE.relative_to(ROOT)) or {}
    authorities = _load_json(root / AUTHORITIES.relative_to(ROOT)) or {}
    entries = _scenario_plan(catalog, coverage)
    native = _load_json(root / NATIVE_REPORT.relative_to(ROOT))
    native_ready = bool(isinstance(native, dict) and native.get("ok") is True
                        and native.get("gate") == "native-e2e")
    counts = Counter(item["driver"] for item in entries)
    blockers = Counter(reason for item in entries for reason in item["blockers"])
    scenario_bindings = sum(item["reviewed_binding"] for item in entries)
    release_blockers = [f"missing-reviewed-signing-authority:{scope}"
                        for scope in ("macos", "windows", "linux", "enterprise")
                        if authorities.get(scope) is None]
    return {
        "gate": "aster-native-trace-plan",
        "ok": False,
        "diagnostic_only": True,
        "scope": f"{platform.system().lower()}-{platform.machine().lower()}",
        "catalog": {
            "scenarios": len(entries),
            "steps": sum(item["steps"] for item in entries),
            "assertions": sum(item["assertions"] for item in entries),
        },
        "drivers": dict(sorted(counts.items())),
        "reviewed_bindings": scenario_bindings,
        "native_e2e_report": {"present": native is not None, "ready": native_ready},
        "authorities": {scope: authorities.get(scope) for scope in ("macos", "windows", "linux", "enterprise")},
        "release_blockers": release_blockers,
        "ga_contract": {
            "trace_identity": ["id", "scope", "source", "candidate", "artifact", "status"],
            "test_binding": ["test", "test_sha256", "binding_sha256"],
            "scenario_fields": {"steps": "exact reviewed ACL step IDs", "driver": "native",
                                 "real_window": True},
            "observations": "one hashed observation per reviewed assertion with independent expected oracle",
        },
        "blockers": dict(sorted(blockers.items())),
        "scenarios": entries,
        "trace_policy": "never-created",
    }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, help="write the diagnostic JSON outside the evidence tree")
    parser.add_argument("--strict", action="store_true", help="return 1 while any scenario is blocked")
    args = parser.parse_args(argv)
    data = plan()
    encoded = json.dumps(data, ensure_ascii=False, indent=2) + "\n"
    if args.output:
        target = args.output.resolve()
        evidence = (ROOT / "target/verification/aster/evidence").resolve()
        if target == evidence or evidence in target.parents:
            raise SystemExit("refusing to write a trace or observation under the evidence tree")
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(encoded, encoding="utf-8")
    else:
        sys.stdout.write(encoded)
    return 1 if args.strict and not data["ok"] else 0


if __name__ == "__main__":
    sys.exit(main())
