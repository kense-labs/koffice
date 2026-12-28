"""Aster replacement checks. Local probes can block a release, never grant a receipt."""
import argparse
from contextlib import contextmanager
from collections import Counter
import importlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

import aster_catalog
import aster_cli_contract
import aster_files
import aster_journeys
import aster_supplement
import test_aster_cli_native
import baseline
import enterprise_cli
import enterprise_markdown as md
import enterprise_mcp
import gate_ga as ga
import gate_sdk
import package_release
import test_aster_migration
from gate_ga import require
from toolchain import ROOT, binary_hashes, require_current_build, sha256_file

OUT = ROOT / "target/verification/aster"
GROUPS = ("editors", "files", "cli", "mcp", "collab", "sdk", "enterprise")
DESKTOP_RESULTS = {"edited", "table_serialized", "rule_serialized", "dismissed"}


def group_of(key):
    family, name = key.split(".", 1)
    if family == "scenario":
        return "editors"
    if family != "wps":
        require(family in GROUPS, f"unassigned requirement {key}")
        return family
    if name in ("interchange", "preservation"):
        return "files"
    return {"collaboration": "collab", "automation": "cli"}.get(name, "editors")


def group_rows(result):
    # Only use a freshly verified GA inventory. Do not read dashboard summaries.
    indexed = ga.unique((row["id"], row) for row in result["matrix"])
    expected = ga.inventory(ROOT)
    require(indexed.keys() == expected.keys(), "incomplete GA inventory")
    groups = {name: [] for name in GROUPS}
    for key, row in indexed.items():
        scopes = expected[key]["required"]
        verified = [v["scope"] for v in row["verified"]]
        require(row["required"] == scopes and set(verified) <= set(scopes)
                and len(verified) == len(set(verified)), f"wrong receipt scope for {key}")
        require(row["missing"] == [s for s in scopes if s not in verified] and
                all((row["stage"][s] == "verified") == (s in verified) for s in scopes),
                f"inconsistent verification status for {key}")
        groups[group_of(key)].append({f: row[f] for f in ("id", "title", "owner", "stage", "partial_tests", "missing")})
    return groups


def report(name):
    path = ga.file_at(ROOT, Path("target/verification") / name / "report.json")
    data = ga.parse(path.read_bytes())
    require(data["gate"] == name, f"wrong {name} report")
    return data


def markdown_summary(data):
    with tempfile.TemporaryDirectory() as tmp:
        cases, lock = md.reference(Path(tmp))
    inputs = {str(p.relative_to(ROOT)): sha256_file(p)
              for p in (md.APP, md.SDK / "sdk.json", md.LOCK, Path(md.__file__).resolve())}
    require(data["revision"] == lock["revision"] and data["matrix_sha256"] == lock["markdown_matrix_sha256"]
            and data["diagnostic_only"] is True and data["ok"] is False and data["inputs"] == inputs,
            "stale Markdown results, rerun just enterprise-markdown")
    rows = data["rows"]
    require(len(rows) == len(cases), "Markdown row count changed")
    failures = []
    for row, case in zip(rows, cases):
        require(all(row[k] == v for k, v in case.items()), f'changed ACL case {case["id"]}')
        desktop, engine = row["desktop"], row["engine"]
        require(desktop["actions"] == md.inputs(case), f'changed event sequence {case["id"]}')
        observed = "rejected" if desktop["exit"] else md.inspect_desktop(case, desktop["state"], desktop["file"])
        comparison = md.compare(case, engine["history"], engine.copy())
        gaps = md.remaining_gaps(case, observed, comparison)
        require(desktop["trigger"] == observed and engine["comparison"] == comparison
                and row["gaps"] == gaps and row["scenario_passed"] is (not gaps),
                f'inconsistent observation {case["id"]}')
        if case["command"] != "save":
            require(type(engine["callbackCount"]) is int and engine["callbackCount"] == 0 and engine["saved"] == [],
                    f'unexpected callback {case["id"]}')
        if observed not in DESKTOP_RESULTS or comparison in ("mismatch", "unsupported"):
            failures.append(case["id"])
    return dict(scenarios=len(rows), failures=failures, diagnostic_only=True,
                desktop=Counter(r["desktop"]["trigger"] for r in rows),
                engine=Counter(r["engine"]["comparison"] for r in rows))


def check_files(rows, lock):
    expected = {name: (kind, surface) for kind in ("extension", "template")
                for name, surface in lock[kind+"s"].items()}
    require(len(expected) == 31 and expected == {k: (v["kind"], v["surface"]) for k, v in rows.items()},
            "incomplete extension or template inventory")
    return [k for k, v in rows.items() if v["passed"] is not True]


def native_report(binaries):
    native = report("native-e2e")
    require(native["ok"] is True, f"native-e2e: {native.get('error', 'incomplete run')}")
    require(native["production_sha256"] == binaries["koffice"]
            and native["build_manifest"] == sha256_file(ROOT / "target/bin/build.json")
            and native["driver_builder"] == sha256_file(ROOT / "scripts/gate_native_e2e.py")
            and native["driver_source_sha256"] == sha256_file(ROOT / "scripts/native/workspace_events.m"),
            "missing or stale native evidence")
    package_release.check_native_word(native)
    package_release.check_sheet_format(native)
    package_release.check_markdown_link(native)
    package_release.check_markdown_focus(native)
    package_release.check_pdf_text(native)
    return native


@contextmanager
def independent_check(gaps, label):
    """Retain successful sibling checks while keeping the group blocked."""
    try:
        yield
    except (SystemExit, RuntimeError, ImportError, AssertionError, *ga.ERRORS) as exc:
        gaps.append(f"{label}: {type(exc).__name__}: {exc}")


def probe(group, lock, binaries):
    exe = ROOT / "target/bin"
    suffix = ".exe" if os.name == "nt" else ""
    cli = exe / ("koffice-cli" + suffix)
    items, gaps = {}, []
    if group == "files":
        items["migration"] = test_aster_migration.exercise(exe / ("koffice-migrate" + suffix))
        items["samples"] = aster_files.exercise(exe / ("koffice" + suffix))
        gaps.extend(check_files(items["samples"], lock))
    if group == "cli":
        cli_data = aster_cli_contract.inventory()
        require({k for k, v in cli_data["commands"].items() if v["family"] == "native"} == set(lock["commands"]),
                "native CLI inventory mismatch")
        subprocess.run([sys.executable, "-B", str(ROOT / "tests/test_sort_header.py")], cwd=ROOT, timeout=120,
                       check=True, env=dict(os.environ, KOFFICE_CLI=str(cli)))
        items["inventory"] = cli_data
        items["native_cases"] = test_aster_cli_native.exercise(cli)
        reference = baseline.aster_office_baseline()
        items["paired_cases"] = {}
        for file in aster_cli_contract.PAIRED_SAMPLES:
            module = importlib.import_module(Path(file).stem)
            items["paired_cases"][file] = module.exercise(cli, reference)
        if items["paired_cases"]["scripts/test_aster_collab_options.py"]["presenceDirections"] != 2:
            gaps.append("Missing bidirectional session presence observations")
        items["values"] = ga.parse(subprocess.check_output(
            [sys.executable, "-B", ROOT / "tests/test_aster_cli_values.py"], cwd=ROOT, timeout=120,
            env=dict(os.environ, KOFFICE_CLI=str(cli))))
        items["samples"] = enterprise_cli.observe(cli)
        if items["samples"]["differences"]:
            gaps.append("CLI sample differences")
        for k in ("optionArityConflicts", "optionsAbsentFromKArgumentTable", "optionsWithoutIndependentOracle", "unknown"):
            if cli_data["summary"][k]:
                gaps.append(f'{k}={cli_data["summary"][k]}')
    if group == "mcp":
        items["office_install_compat"] = enterprise_mcp.observe(cli)
        expected = ga.inventory(ROOT)[enterprise_mcp.KEY]["binding"]["assertions"][0]["expected"]
        require(ga.canonical(items["office_install_compat"]) == ga.canonical(expected), "offline install mismatch")
    if group == "editors":
        with independent_check(gaps, "enterprise-markdown"):
            items["markdown"] = markdown_summary(report("enterprise-markdown"))
            gaps.extend(items["markdown"]["failures"])
        with independent_check(gaps, "aster-journeys"):
            summary = aster_journeys.check_report(report("aster-journeys"))
            items["journeys"] = summary
            if summary["mismatches"]:
                gaps.append(f'{summary["mismatches"]} mismatched journey assertions')
        with independent_check(gaps, "native"):
            native = native_report(binaries)
            items["native"] = {k: native[k] for k in ("native_pdf_text", "native_markdown", "native_markdown_modal", "native_markdown_link", "native_markdown_focus",
                                                       "word_narrow_zoom", "word_narrow_find", "word_narrow_proofing", "word_font_search",
                                                       "sheet_format_dialog")}
        with independent_check(gaps, "bombadil"):
            package_release.check_bombadil_report(report("bombadil"))
            items["bombadil"] = "walk and replay"
        with independent_check(gaps, "bombadil-markdown"):
            package_release.check_markdown_walk(report("bombadil-markdown"))
            items["bombadil_markdown"] = "walk and replay"
    if group == "collab":
        with independent_check(gaps, "collaboration"):
            data = report("collaboration")
            require(data["ok"] is True and data["binary_sha256"] == binaries["koffice"]
                    and data["cli_sha256"] == binaries["koffice-cli"], "stale collaboration evidence")
            package_release.check_collaboration_reports(data, native_report(binaries))
            items["two_writers"] = [row["format"] for row in data["formats"]]
        with independent_check(gaps, "aster-pilot"):
            pilot = report("aster-pilot")
            package_release.check_pilot(pilot)
            items["synthetic_migration_pilot"] = pilot["formats"]
        with independent_check(gaps, "room-drafts"):
            drafts = report("room-drafts")
            package_release.check_drafts(drafts)
            items.update(offline_drafts=drafts["formats"], roster=drafts["roster"], controlled=drafts["controlled"])
        with independent_check(gaps, "bombadil-drafts"):
            walk = report("bombadil-drafts")
            package_release.check_draft_walk(walk)
            items["draft_walk"] = walk["walk"]
    if group == "sdk":
        with independent_check(gaps, "sdk"):
            sdk = report("sdk")
            gate_sdk.check_report(sdk)
            items.update(embedded=sdk["embedded"], abi=len(sdk["abi"]), review=sdk["review"])
        with independent_check(gaps, "bombadil-sdk"):
            package_release.check_sdk_walk(report("bombadil-sdk"))
            items["bombadil_sdk"] = "walk and replay"
        with independent_check(gaps, "bombadil-formats"):
            package_release.check_format_walk(report("bombadil-formats"))
            items["bombadil_formats"] = "walk and replay"
    return items, gaps


def run(selected, diagnostic):
    require_current_build()
    binaries = binary_hashes()
    # Verify the reference live even if the previous dashboard was successful.
    aster_catalog.check_reference()
    supplement = aster_supplement.summary(aster_supplement.check_reference())
    lock = ga.parse(baseline.LOCK.read_bytes())
    evidence = ga.assess(diagnostics=True)
    groups = group_rows(evidence)
    results = {}
    for name in GROUPS if selected == "all" else [selected]:
        rows = groups[name]
        missing = sum(len(r["missing"]) for r in rows)
        try:
            items, gaps = probe(name, lock, binaries)
        except (SystemExit, RuntimeError, ImportError, AssertionError, *ga.ERRORS) as exc:
            items, gaps = {}, [f"{type(exc).__name__}: {exc}"]
        progress = Counter(stage for row in rows for stage in row["stage"].values())
        results[name] = dict(rows=rows, probes=items, gaps=gaps, missing_receipts=missing,
                             progress=progress, accepted=not missing and not gaps)
    if selected == "all":
        try:
            package_release.check_release_reports()
        except (SystemExit, RuntimeError, *ga.ERRORS) as exc:
            results["sdk"]["gaps"].append(f"preview release checks: {exc}")
            results["sdk"]["accepted"] = False
    for name, result in results.items():
        local = (str(len(result["gaps"])) + " local blockers" if result["probes"] or result["gaps"]
                 else "signed evidence only")
        print(f'{name}: {len(result["rows"])} requirements, {result["missing_receipts"]} missing receipts, {local}',
              *result["gaps"][:3])
    require_current_build()
    require(binaries == binary_hashes() and evidence["source"] == ga.canonical(ga.sources(ROOT)),
            "source or binary changed during verification")
    accepted = all(v["accepted"] for v in results.values()) and (selected != "all" or evidence["ok"])
    return dict(gate="aster-" + selected, diagnostic_only=diagnostic, ok=accepted and not diagnostic,
                revision=lock["revision"], source=evidence["source"], binaries=binaries,
                groups=results, supplement=supplement, candidate_error=evidence["candidate_error"], ga=evidence["ok"],
                scopes=evidence["scopes"],
                missing_receipts=sum(v["missing_receipts"] for v in results.values()))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--group", choices=("all", *GROUPS), default="all")
    parser.add_argument("--report-only", action="store_true")
    args = parser.parse_args()
    try:
        require(OUT.resolve() == OUT, "unsafe report destination")
        OUT.mkdir(parents=True, exist_ok=True)
        dest = OUT / ("report.json" if args.report_only else args.group + ".json")
        dest.unlink(missing_ok=True)
        result = run(args.group, args.report_only)
        with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=OUT, delete=False) as f:
            json.dump(result, f, ensure_ascii=False, indent=2)
            f.write("\n")
        Path(f.name).replace(dest)
        print("Diagnostic only" if args.report_only else ("Passed" if result["ok"] else "Blocked"), dest)
        return 0 if result["ok"] or args.report_only else 1
    except (SystemExit, RuntimeError, *ga.ERRORS) as exc:
        print("Aster comparison unavailable:", exc, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
