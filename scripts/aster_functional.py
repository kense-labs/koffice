"""Check the current platform without build signatures. Never authorize a release."""
from collections import Counter
import json
from pathlib import Path
import platform
import sys
import tempfile

import gate_ga as ga

OUT = Path("target/verification/aster")
CATALOG_KEYS = {"wps.automation", "wps.desktop", "wps.preservation"}


def bind(row, catalog):
    """Constrain the reviewed oracle before either local or signed traces are read."""
    key = row["id"]
    items = row["binding"]["assertions"]
    names = {a["name"]: a.get("expected") for a in items}
    if key.startswith("scenario."):
        scenario = catalog["scenarios"][key]
        ga.require(list(names) == scenario["assertions"], f"incomplete ACL assertions for {key}")
        row["acl_steps"] = scenario["steps"]
    elif key == "wps.automation":
        for command, options in catalog["commands"].items():
            for flag in [None, *options]:
                invocation = command if flag is None else f"{command} {flag}"
                for mode in ("valid", "invalid"):
                    case = f"cli/{invocation}/{mode}"
                    expected = names.get(case)
                    ga.require(type(expected) is dict and type(expected.get("exit")) is int
                               and (expected["exit"] == 0) == (mode == "valid")
                               and isinstance(expected.get("argv"), list)
                               and all(type(s) is str for s in expected["argv"])
                               and expected["argv"][:len(command.split())] == command.split()
                               and (flag is None or flag in expected["argv"])
                               and type(expected.get("effects")) is dict
                               and type(expected.get("result")) is dict and expected["result"],
                               f"missing structured CLI oracle {case}")
    elif key in ("wps.desktop", "wps.preservation"):
        kind = "template" if key == "wps.desktop" else "extension"
        for name, surface in catalog[kind + "s"].items():
            case = f"{kind}/{name}"
            expected = names.get(case)
            ga.require(type(expected) is dict and expected.get("surface") == surface
                       and type(expected.get("before")) is dict and expected["before"]
                       and expected.get("after") != expected["before"]
                       and type(expected.get("after")) is dict and expected["after"]
                       and ga.canonical(expected["after"]) == ga.canonical(expected.get("independent_reopen")),
                       f"missing edit/save/reopen oracle {case}")


def host_scope():
    system = platform.system()
    machine = platform.machine().lower()
    if system == "Darwin" and machine == "arm64":
        return "macos"
    if system in ("Windows", "Linux") and machine in ("x86_64", "amd64"):
        return system.lower()
    raise ValueError(f"no supported native target for {system}/{machine}")


def identity(scope, source):
    from sdk_build import BASE, current
    from toolchain import binary_hashes, require_current_build
    require_current_build()
    current()
    artifact = ga.canonical(dict(binaries=binary_hashes(), sdk=ga.hash_file(BASE / "build.json")))
    return dict(source=source, id=ga.canonical(["local-functional-v1", source, scope, artifact]),
                builds={scope: dict(artifact=artifact)})


def check_local(root, scope, candidate, files, rows):
    """Reread original observations. A dashboard or GA receipt cannot replace a local run."""
    source = ga.canonical(files)
    base = OUT / "evidence" / scope
    outcomes = {}
    for key, row in rows.items():
        if scope not in row["required"]:
            continue
        result = outcomes[key] = dict(stage=row["stage"][scope], owner=row["owner"])
        if not row["binding"]:
            continue
        try:
            if key == "sdk.formal" and len(row["binding"]["assertions"]) == 1:
                reports = {k: ga.parse(ga.file_at(root, OUT.parent / k / "report.json").read_bytes())
                           for k in ("formal", "unit")}
                ga.check_formal(root, files, reports)
                result["observation"] = ga.canonical(reports)
            elif key == "mcp.office_install_compat" and len(row["binding"]["assertions"]) == 1:
                from enterprise_mcp import observe
                actual = observe(root / "target/bin" / ("koffice-cli.exe" if scope == "windows" else "koffice-cli"))
                expected = row["binding"]["assertions"][0]["expected"]
                ga.require(ga.canonical(actual) == ga.canonical(expected), "offline install mismatch")
                result["observation"] = ga.canonical(actual)
            else:
                trace = ga.file_at(root, base / "traces" / (key + ".json"))
                record = ga.hash_file(trace)
                ga.check_case(root, scope, row, record, source, candidate, files, base=base)
                result["observation"] = record
            result["stage"] = "observed"
        except ga.ERRORS as exc:
            result["error"] = str(exc)
    return outcomes


def assess():
    from aster_catalog import check_reference
    root = ga.ROOT
    scope = host_scope()
    files = ga.sources(root)
    source = ga.canonical(files)
    candidate = identity(scope, source)
    catalog = check_reference()
    outcomes = check_local(root, scope, candidate, files, ga.inventory(root))
    ga.require(len(outcomes) == 357 and all(k in outcomes for k in catalog["scenarios"]),
               "incomplete functional inventory")
    ga.require(candidate == identity(scope, source) and files == ga.sources(root), "functional inputs changed")
    counts = Counter(r["stage"] for r in outcomes.values())
    return dict(gate="aster-functional", scope=scope, source=source, candidate=candidate,
                ok=counts["observed"] == len(outcomes), release_authorized=False, progress=counts,
                missing=[k for k, r in outcomes.items() if r["stage"] != "observed"], results=outcomes)


def main():
    try:
        out = ga.ROOT / OUT
        ga.require(out.resolve() == out, "unsafe functional report destination")
        out.mkdir(parents=True, exist_ok=True)
        path = out / "functional.json"
        path.unlink(missing_ok=True)
        data = assess()
        with tempfile.NamedTemporaryFile("w", dir=out, encoding="utf8", delete=False) as tmp:
            json.dump(data, tmp, ensure_ascii=False, indent=2)
            tmp.write("\n")
        Path(tmp.name).replace(path)
        print(data["scope"], dict(data["progress"]), len(data["missing"]), "missing functional checks", path)
        return 0 if data["ok"] else 1
    except (RuntimeError, *ga.ERRORS) as exc:
        print("Functional assessment unavailable:", exc, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
