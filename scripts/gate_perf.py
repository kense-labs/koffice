#!/usr/bin/env python3
"""Gate 7: Enterprise GA Performance & Scalability SLA Benchmark Gate.
Runs real compiled native K benchmarks (`koffice-cli bench` + `koffice --capture-surface`)
and asserts strict Enterprise SLA latency ceilings:
  1. 100,000-cell sparse spreadsheet + 10,000 formula recalculations < 2,000 ms
  2. 500-page Writer layout pagination (20,000 blocks) < 500 ms
  3. 10,000-line Markdown document parse < 500 ms
  4. 10,000 Virtual Viewport Culling queries on 100k-row sheet < 50 ms
  5. Full 1280x800 Anti-Aliased TrueType desktop surface frame capture < 500 ms
"""
import json
import subprocess
import tempfile
import time
from pathlib import Path

import test_sheet_print as sheet
from toolchain import require_current_build, ROOT, dump_json, sha256_file

CLI = ROOT / "target/bin/koffice-cli"
APP = ROOT / "target/bin/koffice"

SLA_MS = {
    "spreadsheet_100k_cells_10k_formulas_ms": 2000,
    "writer_500_page_pagination_ms": 500,
    "markdown_10k_lines_parse_ms": 500,
    "virtual_viewport_10k_queries_ms": 50,
    "desktop_1280x800_aa_frame_capture_ms": 500,
}


def inputs():
    return {f"scripts/{name}.py": sha256_file(ROOT / f"scripts/{name}.py")
            for name in ("gate_perf", "test_sheet_print", "generate_fixtures")}


def check_report(report):
    def exact(actual, expected):
        return json.dumps(actual, sort_keys=True) == json.dumps(expected, sort_keys=True)

    if (report.get("gate") != "perf" or report.get("ok") is not True or report.get("failures") != []
            or report.get("inputs") != inputs() or not exact(report.get("sla_ms"), SLA_MS)):
        raise ValueError("Missing, failed or stale performance evidence")
    metrics = report["metrics"]
    minimum = {"writer_pages": 500, "markdown_blocks": 5000}
    counts = {"spreadsheet_cells": 100000, "spreadsheet_formulas_recalced": 10000}
    if (set(metrics) != set(SLA_MS) | set(counts) | set(minimum)
            or any(type(v) is not int or v < 0 for v in metrics.values())
            or any(metrics[k] > v for k, v in SLA_MS.items())
            or any(metrics[k] < v for k, v in minimum.items())
            or any(metrics[k] != v for k, v in counts.items())):
        raise ValueError("Invalid benchmark workload or latency")
    observed = dict(report.get("sheet_roundtrip", {}))
    for name in ("editSaveMs", "reopenMs"):
        duration = observed.pop(name, None)
        if type(duration) is not int or duration < 0:
            raise ValueError("Missing XLSX timing")
    if not exact(observed, dict(cells=100000, formulas=10000, printArea=sheet.AREA,
                                printTitles=sheet.TITLES, rowBreaks=[41, 9960], columnBreaks=[5])):
        raise ValueError("Incomplete XLSX print round trip")


def main() -> None:
    output = ROOT / "target/verification/perf/report.json"
    output.unlink(missing_ok=True)
    sources = inputs()
    require_current_build()
    build = sha256_file(ROOT / "target/bin/build.json")
    if not CLI.is_file() or not APP.is_file():
        raise SystemExit("Missing compiled binaries; run `python3 scripts/toolchain.py build` first.")

    out_dir = ROOT / "target/verification/perf"
    out_dir.mkdir(parents=True, exist_ok=True)

    # 1. Native K engine benchmark suite via `koffice-cli bench --json`
    proc = subprocess.run([str(CLI), "bench", "--json"], cwd=ROOT, capture_output=True, text=True, check=True)
    bench_data = json.loads(proc.stdout)["data"]

    # 2. Measure wall-clock 1280x800 AA TrueType frame capture via `koffice`
    with tempfile.TemporaryDirectory(dir=out_dir) as td:
        png = Path(td) / "perf_frame.png"
        t0 = time.perf_counter()
        subprocess.run(
            [str(APP), "--headless-capture", str(png), "--surface", "document",
             "--width", "1280", "--height", "800", "--theme", "light"],
            cwd=ROOT, capture_output=True, text=True, check=True,
        )
        frame_ms = int((time.perf_counter() - t0) * 1000)
        raw_png = png.read_bytes()
        if (not raw_png.startswith(b"\x89PNG\r\n\x1a\n") or len(raw_png) <= 4096
                or raw_png[16:24] != b"\x00\x00\x05\x00\x00\x00\x03\x20"):
            raise ValueError("Invalid 1280x800 capture")
        roundtrip = sheet.exercise(APP, Path(td))

    metrics = {
        "spreadsheet_100k_cells_10k_formulas_ms": bench_data["spreadsheetMs"],
        "spreadsheet_cells": bench_data["spreadsheetCells"],
        "spreadsheet_formulas_recalced": bench_data["spreadsheetFormulas"],
        "writer_500_page_pagination_ms": bench_data["paginationMs"],
        "writer_pages": bench_data["writerPages"],
        "markdown_10k_lines_parse_ms": bench_data["markdownMs"],
        "markdown_blocks": bench_data["markdownBlocks"],
        "virtual_viewport_10k_queries_ms": bench_data["viewportMs"],
        "desktop_1280x800_aa_frame_capture_ms": frame_ms,
    }

    failures = []
    for k, budget in SLA_MS.items():
        if metrics[k] > budget:
            failures.append(f"{k}={metrics[k]}ms exceeded SLA budget {budget}ms")

    require_current_build()
    if build != sha256_file(ROOT / "target/bin/build.json"):
        raise RuntimeError("Build changed during benchmark")
    report = {
        "gate": "perf",
        "build_manifest": build,
        "ok": len(failures) == 0,
        "inputs": sources,
        "sheet_roundtrip": roundtrip,
        "metrics": metrics,
        "sla_ms": SLA_MS,
        "failures": failures,
    }
    if not failures:
        check_report(report)
    dump_json(output, report)
    if failures:
        raise RuntimeError("PERF GATE FAILED:\n" + "\n".join(failures))
    print(
        f"PERF GATE PASSED (100k-cell+10k-formula={metrics['spreadsheet_100k_cells_10k_formulas_ms']}ms, "
        f"500p-pagination={metrics['writer_500_page_pagination_ms']}ms, "
        f"10k-md={metrics['markdown_10k_lines_parse_ms']}ms, "
        f"10k-viewport={metrics['virtual_viewport_10k_queries_ms']}ms, "
        f"1280x800-AA-frame={metrics['desktop_1280x800_aa_frame_capture_ms']}ms)"
    )


if __name__ == "__main__":
    main()
