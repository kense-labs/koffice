"""Replay bounded Aster contracts. Local evidence only, never release receipts."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from zipfile import ZipFile

import aster_functional as functional
import gate_ga as ga
from gate_ab_cli_mcp import run_mcp_session_suite
from toolchain import ROOT, aster_office_baseline

TEST = "scripts/aster_local_contracts.py"
CLI = ROOT / "target/bin/koffice-cli"


def fields(row, names):
    return {key: row[key] for key in names.split()}


def sdk_results(report):
    review = report["review"]
    return {
        "sdk.compatibility": fields(report, "previous_abi preview2_abi preview4_abi preview5_abi k_host c_host"),
        "sdk.storage": dict(fields(report, "persistence save_recovery"),
                            runtime=fields(report["runtime"], "atomic save_conflict late_receipt independent_reopen")),
        "sdk.embedded": fields(report, "embedded selection direct_edit"),
        "sdk.ai": dict(appkit=report["macos"], review={
            kind: fields(v, "revision identity_rejected viewer_rejected stale_rejected retry_rejected converged")
            for kind, v in review.items()}),
        "sdk.mcp": fields(report, "mcp files macos"),
    }


def sdk():
    import gate_sdk
    gate_sdk.gate()
    report = ga.parse((gate_sdk.OUT / "report.json").read_bytes())
    gate_sdk.check_report(report)
    return sdk_results(report)


def boundary():
    subprocess.run([sys.executable, "-B", "scripts/gate_pure_k.py"], cwd=ROOT, check=True)
    report = ga.parse((ROOT / "target/verification/pure-k/report.json").read_bytes())
    ga.require(report["ok"] and report["sources"], "empty boundary inspection")
    return {"sdk.pure-k": dict(binaries=sorted(report["binaries"]), errors=report["errors"],
                               bridge="packages/kgpui/c_src/kgpui_macos.m" in report["sources"])}


def raw_errors(exe):
    from aster_mcp import server
    from enterprise_cli import make_contract
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder).resolve()
        path = root / "raw.docx"
        make_contract(path)
        with ZipFile(path) as source:
            parts = {k: source.read(k) for k in source.namelist()}
        parts["[Content_Types].xml"] = parts["[Content_Types].xml"].replace(
            b"</Types>", b'<Default Extension="xml" ContentType="application/xml"/></Types>')
        with ZipFile(path, "w") as package:
            for name, value in parts.items():
                package.writestr(name, value)
            package.writestr("word/large.xml", b"<x>" + b"a" * 1048576 + b"</x>")
        before = ga.hash_file(path)
        with server(exe, root) as tool:
            tool("open", session="test", file=path.name)
            errors = [tool("raw_xml", session="test", part=name)["code"]
                      for name in ("word/missing.xml", "word/large.xml")]
            ga.require(tool("raw_xml", session="test", part="word/document.xml")["result"]["root"]
                       ["localName"] == "document", "session unavailable after rejected read")
        ga.require(ga.hash_file(path) == before, "raw XML changed input")
        return errors


def protected_parts():
    """Inert binary markers only. No VBA or active content is executed."""
    from enterprise_cli import make_contract, paragraphs, LINES
    from test_aster_cell_styles import invoke
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        path, edited = root / "source.docx", root / "edited.docx"
        make_contract(path)
        with ZipFile(path) as source:
            parts = {k: source.read(k) for k in source.namelist()}
        parts["word/vbaProject.bin"] = b"opaque VBA preservation marker\x00\xff"
        parts["customXml/item1.xml"] = b'<custom xmlns="urn:opaque">preserve</custom>'
        parts["[Content_Types].xml"] = parts["[Content_Types].xml"].replace(
            b"</Types>", b'<Default Extension="xml" ContentType="application/xml"/>'
            b'<Override PartName="/word/vbaProject.bin" ContentType="application/vnd.ms-office.vbaProject"/></Types>')
        with ZipFile(path, "w") as archive:
            for name, data in parts.items():
                archive.writestr(name, data)
        before = ga.hash_file(path)
        invoke(CLI, "add", path, "/body", "--type", "paragraph", "--text", "saved", "--output", edited)
        ga.require(paragraphs(edited) == [*LINES, "saved"] and ga.hash_file(path) == before, "unsafe edit")
        with ZipFile(edited) as archive:
            for name, data in parts.items():
                if name != "word/document.xml":
                    ga.require(archive.read(name) == data, f"modified {name}")
        oversized = root / "oversized.docx"
        with oversized.open("wb") as output:
            output.truncate(20971521)
        original = ga.hash_file(edited)
        invoke(CLI, "add", oversized, "/body", "--type", "paragraph", "--text", "bad",
               "--output", edited, reject=True)
        ga.require(ga.hash_file(edited) == original, "overwrote destination after rejected input")
        return sorted(set(parts) - {"word/document.xml"})


def extensions():
    import aster_files
    import test_aster_package_inputs
    report = test_aster_package_inputs.exercise(CLI, aster_office_baseline())
    preserved = protected_parts()
    cases = aster_files.exercise(ROOT / "target/bin/koffice")
    result = {}
    for ext, row in cases.items():
        if row["kind"] != "extension":
            continue
        ga.require(row["passed"] and row["source_preserved"] and
                   row["source_sha256"] != row["saved_sha256"] == row["reopen_sha256"], ext)
        def state(name):
            return {k: v for k, v in row[name].items()
                    if k not in ("saveCount", "eventsProcessed", "undoDepth", "redoDepth")}
        result["extension/" + ext] = dict(surface=row["surface"], before=dict(sha256=row["source_sha256"]),
            after=state("saved_state"), independent_reopen=state("reopened_state"),
            parsed=row["independent_parse"])
    result["protected-parts"] = dict(unchanged=preserved, rejected_inputs=fields(report, "checks mcpCalls"))
    return {"wps.preservation": result}


def sessions(exe):
    replies = {}
    with tempfile.TemporaryDirectory() as folder:
        work = Path(folder)
        run_mcp_session_suite(exe, work, responses=replies)
        with ZipFile(work / "mcp_doc.docx") as archive:
            part = archive.read("word/document.xml")
    r = {key[7:]: values[0] for key, values in replies.items()}
    raw = r["raw_xml"]["result"]
    ga.require(raw["xml"].encode() == part and raw["byteLength"] == len(part)
               and raw["sha256"] == ga.digest(part), "XML does not match saved package")
    content = r["collaboration_read"]["content"]
    if isinstance(content, dict):
        content = content["source"]
    identity = "session kind dirty readOnly"
    view = replies["office_view"][1]
    data = {
        "create": fields(r["create"], identity),
        "open": fields(r["open"], identity),
        "list": dict(count=r["list"]["count"], sessions=[fields(s, identity) for s in r["list"]["sessions"]]),
        "get": dict(root=fields(r["get"]["node"], "path tag type childCount"),
                    body=fields(r["get"]["node"]["children"][0], "path tag type")),
        "view": dict(text=view["result"], stats=fields(r["view"]["result"], "kind characterCount wordCount")),
        "raw_xml": fields(raw, "part encoding root"),
        "save": fields(r["save"], "session saved"),
        "close": dict(sessions=[fields(s, "session closed discarded") for s in replies["office_close"]]),
        "validate": fields(r["validate"], "kind valid"),
        "apply_batch": dict(fields(r["apply_batch"], "atomic persisted result"),
                            dirty=r["apply_batch"]["document"]["dirty"]),
        "query": r["query"],
        "find": r["find"],
        "merge_template": dict(result=r["merge_template"]["result"],
                               errors=[e["code"] for e in replies["office_merge_template"][1:]]),
        "collaboration_create": dict(action=r["collaboration_create"]["action"],
                                     manifest=r["collaboration_create"]["replica"]["manifest"]),
        "collaboration_inspect": fields(r["collaboration_inspect"], "manifest bootstrapValid stateVectorBase64"),
        "collaboration_mutate": fields(r["collaboration_mutate"], "mutation stateChanged duplicate updateSha256"),
        "collaboration_read": dict(source=content, vector=r["collaboration_read"]["stateVectorBase64"]),
        "collaboration_find": r["collaboration_find"]["result"],
        "collaboration_diff": fields(r["collaboration_diff"], "stateVectorBase64 updateBytes updateSha256 updateBase64"),
        "collaboration_apply": fields(r["collaboration_apply"], "operationId duplicate stateChanged updateSha256"),
        "collaboration_events": fields(r["collaboration_events"], "eventCount hasMore reset updates stateVectorBase64"),
        "collaboration_checkpoint": fields(r["collaboration_checkpoint"], "operationId duplicate stateVectorBase64"),
    }
    data["raw_xml"]["rejections"] = raw_errors(exe)
    return {"mcp.office_" + k: value for k, value in data.items()}


def native_cases(report):
    result = {}
    for command, count in report["calls"].items():
        if command.startswith("collab "):
            continue
        checks = {k: v for k, v in report["assertions"].items() if k.startswith(command + ".")}
        ga.require(all(f"{command}.{n}.writes" in checks for n in range(1, count + 1)), command)
        result["cli." + command] = dict(invocations=count, checks=len(checks),
                                         effects_sha256=ga.canonical(checks))
    return result


def commands(reference):
    import enterprise_cli
    import test_aster_cli_native as native
    import test_aster_preview_contract as preview
    # Each call checks changed paths. The suite also compares the full package,
    # text, formula and wire assertions against the separately executed reference.
    result = native_cases(native.exercise(CLI, reference))
    report = enterprise_cli.observe(CLI)
    ga.require(not report["differences"], str(report["differences"]))
    for key, count in report["invocations"].items():
        command = key.split(".")[1]
        result.setdefault(key, {})["fixture"] = dict(invocations=count, checks={
            label: n for label, n in report["assertions"].items() if label.startswith(command + ".")})
    result["cli.watch"] = fields(preview.exercise(CLI, reference), "watch_lifecycles paired_rejections native_png")
    import os
    names = ["test_sort_boolean_and_omitted", "test_sort_is_stable_and_blanks_stay_last",
             "test_sort_rejects_invalid_options_and_ranges"]
    subprocess.run([sys.executable, "-B", "-m", "unittest",
                    *["test_sort_header.HeaderTest." + name for name in names]],
                   env=dict(os.environ, KOFFICE_CLI=str(CLI)), cwd=ROOT / "tests", check=True)
    result["cli.sort"] = dict(unittest=names)
    return result


def runtime():
    # 40 cold processes, no warm-up samples discarded, nearest-rank P95.
    subprocess.run([sys.executable, "-B", "scripts/test_sdk_runtime.py"], cwd=ROOT, check=True)
    samples = [ga.parse(subprocess.check_output(
        [sys.executable, "-B", "scripts/aster_sdk_latency.py"], cwd=ROOT, timeout=60)) for _ in range(40)]
    metrics = {key + "_p95_ms": sorted(s[key] for s in samples)[37]
               for key in ("init", "interactive", "input")}
    return {"sdk.runtime": dict(metrics, samples=samples)}


def performance():
    import gate_perf
    subprocess.run([sys.executable, "-B", "scripts/gate_perf.py"], cwd=ROOT, check=True)
    report = ga.parse((ROOT / "target/verification/perf/report.json").read_bytes())
    gate_perf.check_report(report)
    metrics = report["metrics"]
    return {"wps.calc-scale": dict(cells=metrics["spreadsheet_cells"],
                                   formulas=metrics["spreadsheet_formulas_recalced"],
                                   recalculate_ms=metrics["spreadsheet_100k_cells_10k_formulas_ms"])}


def write(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    data = json.dumps(value, sort_keys=True, ensure_ascii=False).encode()
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        f.write(data)
    Path(f.name).replace(path)
    return ga.digest(data)


def grid():
    """Check worksheet structure in the packaged desktop plus the cross-book transfer path."""
    import shutil
    import aster_journeys as journeys
    from test_sheet_alignment import seed, parts, SHEET, OTHER, UNDO, REDO
    from test_sheet_navigation import click
    from toolchain import k_compiler, tool_env

    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        shutil.copytree(ROOT / "assets", root / "assets")
        path = root / "销售.xlsx"
        original = seed(journeys.APP, path)
        actions = [dict(action="switch_sheet", name="Archive"),
                   dict(action="paste_range", row=1, col=1, text="1\t2\n3\t4"),
                   dict(action="fill_range", row=1, col=3, rows=2, cols=2, text="=B2+$B$2"),
                   dict(action="select_cell", row=1, col=1),
                   # Insert row, freeze first row, undo both, then restore.
                   click(150, 15), click(50, 65), click(210, 15), click(50, 65),
                   UNDO, UNDO, REDO, REDO, journeys.SAVE]
        state = journeys.desktop([path], actions)
        ga.require(not state["dirty"] and state["undoDepth"] == 4, "unexpected range history")
        # Recalculation may make the implicit numeric type explicit on C1.
        explicit = original[SHEET].replace(b'<c r="C1">', b'<c r="C1" t="n">')
        ga.require(parts(path)[SHEET] in (original[SHEET], explicit), "unrelated worksheet changed")
        sheet = journeys.xml(path, OTHER)
        pane = sheet.find(".//{*}pane")
        cells = {c.attrib["r"]: [c.findtext("{*}f"), c.findtext("{*}v")] for c in sheet.iterfind(".//{*}c")}
        ga.require(not journeys.reopen(path)["dirty"], "failed to reopen workbook")
    # This integration fixture calls the actual clipboard encoder and decoder
    # without reading or replacing the user's global pasteboard.
    run = subprocess.run([k_compiler(), "test", "scripts/native/cross_book.k", "--build",
                          "--timeout", "600", "--require-tests", "--json"], cwd=ROOT,
                         env=tool_env(), timeout=900, capture_output=True, check=True)
    result = json.loads(run.stdout)
    ga.require(result["passed"] == 1 and result["failed"] == 0, "cross-book transfer failed")
    return {"wps.calc-grid": dict(cells=cells, pane=pane.attrib, cross_book=result["passed"])}


def run(group):
    scope = functional.host_scope()
    files = ga.sources(ROOT)
    source = ga.canonical(files)
    candidate = functional.identity(scope, source)
    rows = ga.inventory(ROOT)
    from aster_catalog import check_reference
    check_reference()
    import aster_office_workflows
    import aster_automation_matrix
    import test_aster_platform_native
    suites = {"workflows": aster_office_workflows.run,
              "automation": lambda: {"wps.automation": aster_automation_matrix.exercise(CLI)},
              "platform": lambda: {"wps.platform": test_aster_platform_native.exercise()},
              "grid": grid, "performance": performance, "sdk": sdk, "boundary": boundary, "extensions": extensions,
              "runtime": runtime}
    if group in suites:
        results = suites[group]()
    else:
        reference = aster_office_baseline()
        ga.require(ga.hash_file(reference) != ga.hash_file(CLI), "reference equals candidate")
        if group == "mcp":
            expected = sessions(reference)
            results = sessions(CLI)
            for key, value in expected.items():
                ga.require(value == results[key], f"{key}: {results[key]} != {value}")
        else:
            results = commands(reference)
    ga.require(ga.sources(ROOT) == files and functional.identity(scope, source) == candidate,
               "source or binaries changed during test")
    base = ROOT / functional.OUT / "evidence" / scope
    for key, actual in results.items():
        row = rows[key]
        binding = row["binding"]
        ga.require(binding["test"] == TEST, key)
        observations = actual if key in ("wps.preservation", "wps.automation") else {binding["assertions"][0]["name"]: actual}
        ga.require(set(observations) == {item["name"] for item in binding["assertions"]}, key)
        assertions = []
        for index, oracle in enumerate(binding["assertions"], 1):
            actual = observations[oracle["name"]]
            if "rule" in oracle:
                ga.check_metrics(key, actual)
            else:
                ga.require(ga.canonical(actual) == ga.canonical(oracle["expected"]), f"{key}: {actual}")
            digest = write(base / "observations" / key / str(index), actual)
            assertions.append(dict(name=oracle["name"], observed_sha256=digest))
        trace = dict(id=key, scope=scope, source=source, candidate=candidate["id"],
                     artifact=candidate["builds"][scope]["artifact"], status="passed",
                     test=TEST, test_sha256=files[TEST], binding_sha256=ga.canonical(binding),
                     steps=[group, key, *observations], assertions=assertions)
        record = write(base / "traces" / (key + ".json"), trace)
        ga.check_case(ROOT, scope, row, record, source, candidate, files, base=base)
    print(group, len(results), "local checks passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("group", choices=["workflows", "automation", "platform", "grid", "cli", "mcp", "performance", "extensions", "sdk", "boundary", "runtime"])
    run(parser.parse_args().group)
