"""Run five real open formats under one scheduler and audit each history edge."""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile

from gate_bombadil import VERSION, executable, release
from gate_bombadil_sdk import execute
from sdk_build import BASE, check, current
from sdk_cases import KINDS, MANIFEST, cases
from toolchain import ROOT, dump_json, sha256_file

OUT = ROOT / "target/verification/bombadil-formats"
SPEC = ROOT / "verification/bombadil/formats.ts"
DRIVER = ROOT / "scripts/sdk_formats.py"
OPS = ("prepare", "commit", "undo", "redo", "reopen")
MIN_CYCLES = 400


def inputs():
    current()
    files = [Path(__file__), SPEC, DRIVER, BASE / "build.json", MANIFEST]
    files.extend(ROOT / f"scripts/{name}.py" for name in
                 ("sdk_cases", "sdk_walk", "gate_bombadil", "gate_bombadil_sdk"))
    files.extend(path for _, path, valid in cases() if valid)
    return {str(f.relative_to(ROOT)): sha256_file(f) for f in files}


def coverage(cycles):
    return {f"{k}.{op}": cycles for k in KINDS for op in OPS}


def audit(tool, trace, cycles):
    digest = hashlib.sha256()
    counts = Counter()
    previous = None
    seed, edited = {}, {}
    size = 0
    with tempfile.TemporaryFile() as stream:
        subprocess.run([tool, "trace", "--json", trace], stdout=stream, check=True, timeout=240)
        stream.seek(0)
        for n, line in enumerate(stream):
            row = json.loads(line)["metadata"]
            state, action = row["state"], row["action"]
            docs = state["docs"]
            check(state["step"] == n and state["cycles"] == cycles and state["failure"] is None and
                  not row.get("not_applied") and row.get("settled", True) and
                  [d["kind"] for d in docs] == list(KINDS), f"Broken five-session state at step {n}")
            violations = [v["name"] for v in row["violations"]]
            if n == 1 and trace.stem == "negative":
                check(violations == ["isolatedFormats"], "Missed cross-document negative control")
                size += 1
                continue
            check(not violations, f"Five-session invariant failure at step {n}")
            for i, d in enumerate(docs):
                stage = d["stage"]
                check(0 <= stage < 5 and 0 <= d["cycle"] <= cycles and
                      d["revision"] == (0, 0, 1, 2, 3)[stage] and d["dirty"] == (stage in (2, 4)) and
                      d["pending"] == (stage == 1) and re.fullmatch("[0-9a-f]{64}", d["digest"]),
                      f"Invalid format metadata at step {n}")
            if previous is None:
                check(action is None and state["last"] is None and
                      all(d["stage"] == d["cycle"] == 0 for d in docs), "Invalid format seeds")
                seed = {i: d["digest"] for i, d in enumerate(docs)}
            else:
                op = action["Format"]
                idx = op["doc"]
                check(row.get("action_taken") and 0 <= idx < 5 and 0 <= op["value"] <= 9 and
                      state["last"] == op and all(previous[j] == docs[j] for j in range(5) if j != idx),
                      f"Action affected another document at step {n}")
                before, after = previous[idx], docs[idx]
                stage = before["stage"]
                check(op["op"] == OPS[stage] and before["cycle"] < cycles and
                      after["cycle"] == before["cycle"] + (stage == 4) and after["stage"] == (stage+1) % 5,
                      f"Skipped format action at step {n}")
                if stage == 1:
                    edited[idx] = after["digest"]
                    check(edited[idx] != seed[idx], "Edit did not change contents")
                elif stage == 4:
                    seed[idx] = after["digest"]
                else:
                    check(after["digest"] == (edited[idx] if stage == 3 else seed[idx]), "Incorrect history bytes")
                counts[f"{KINDS[idx]}.{OPS[stage]}"] += 1
            previous = docs
            digest.update(json.dumps([action, state], sort_keys=True, separators=(",", ":")).encode())
            size += 1
    if trace.stem == "negative":
        check(size == 2, "Expected one negative action")
        return "isolatedFormats"
    check(size == cycles*25+1 and counts == coverage(cycles), "Incomplete per-format coverage")
    return dict(steps=size-1, coverage=dict(counts), digest=digest.hexdigest())


def check_report(report):
    cycles = report["cycles"]
    check(type(cycles) is int and MIN_CYCLES <= cycles <= 4000 and
          report.get("gate") == "bombadil-formats" and report.get("ok") is True and
          report["inputs"] == inputs() and report["version"] == VERSION and report["tool"] == release()[1] and
          report["negative"] == "isolatedFormats" and report["walk"] == report["replay"] and
          report["walk"]["coverage"] == coverage(cycles) and report["walk"]["steps"] == cycles*25,
          "Stale or incomplete five-format session evidence")
    for name in ("negative", "walk", "replay"):
        file = report["traces"][name]
        path = (OUT / file["file"]).resolve()
        check(path.parent.parent == OUT and path.name == name + ".bin" and sha256_file(path) == file["sha256"],
              f"Missing or stale {name} trace")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--cycles", type=int, default=MIN_CYCLES)
    cycles = parser.parse_args().cycles
    check(MIN_CYCLES <= cycles <= 4000, "Use 400 to 4000 cycles per format")
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "report.json").unlink(missing_ok=True)
    directory = Path(tempfile.mkdtemp(dir=OUT, prefix="run-"))
    tool = executable()
    report = dict(gate="bombadil-formats", inputs=inputs(), version=VERSION, cycles=cycles,
                  tool=sha256_file(tool), traces={})
    for name in ("negative", "walk", "replay"):
        path = execute(tool, directory, name, cycles, driver=DRIVER, spec=SPEC)
        report[name] = audit(tool, path, cycles)
        report["traces"][name] = dict(file=str(path.relative_to(OUT)), sha256=sha256_file(path))
    report["ok"] = True
    check_report(report)
    dump_json(OUT / "report.json", report)
    print(f"Bombadil verified {cycles*25} interleaved actions and their replay on five live formats")
