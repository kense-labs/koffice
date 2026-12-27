"""Gate 3: Compile and run complete native K unit suite from frozen copies."""
import concurrent.futures
import json
import os
import re
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

from toolchain import ROOT, dump_json, k_compiler, sha256_file, tool_env


def _run_one_file(snapshot: Path, compiler: Path, env: dict, out_dir: Path, rel_path: str) -> dict:
    with tempfile.TemporaryDirectory(dir=out_dir, prefix="frozen-") as tmp:
        stage = Path(tmp) / "koffice"
        stage.mkdir()
        shutil.copyfile(snapshot / "k.kcl", stage / "k.kcl")
        shutil.copyfile(snapshot / "k.lock", stage / "k.lock")
        for sub in ("packages", "tests", "assets"):
            if (snapshot / sub).is_dir():
                shutil.copytree(snapshot / sub, stage / sub)
        subprocess.run(
            [str(compiler), "lock", "--offline", "--locked"],
            cwd=stage, env=env, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True,
        )
        proc = subprocess.run(
            [str(compiler), "test", rel_path, "--build", "--timeout", "600", "--require-tests", "--json"],
            cwd=stage, env=env, text=True, capture_output=True, check=False,
        )
        if proc.returncode != 0:
            raise RuntimeError(f"k test {rel_path} failed (rc={proc.returncode}):\n{proc.stderr}\n{proc.stdout}")
        return json.loads(proc.stdout)


def main() -> None:
    out = ROOT / "target/verification/unit"
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out, prefix="suite-") as tmp:
        snapshot = Path(tmp)
        for name in ("k.kcl", "k.lock"):
            shutil.copyfile(ROOT / name, snapshot / name)
        for name in ("packages", "tests", "assets"):
            shutil.copytree(ROOT / name, snapshot / name)
        run_suite(snapshot)


def run_suite(snapshot: Path) -> None:
    compiler = k_compiler()
    env = tool_env()
    out = ROOT / "target/verification/unit"
    out.mkdir(parents=True, exist_ok=True)

    subprocess.run([str(compiler), "lock", "--offline", "--locked"], cwd=snapshot, env=env, check=True)

    test_files = sorted((snapshot / "tests").rglob("*.k"))
    if not test_files:
        raise SystemExit("No K unit tests found under tests/")

    declared = []
    rel_files = []
    for tf in test_files:
        rel = tf.relative_to(snapshot).as_posix()
        fns = re.findall(r"^fn\s+(test_[a-zA-Z0-9_]+)\s*\(", tf.read_text("utf-8"), re.M)
        if fns:
            rel_files.append(rel)
            for fn in fns:
                declared.append(f"{rel}::{fn}")

    t0 = time.monotonic()
    max_workers = min(len(rel_files), max(1, min(8, os.cpu_count() or 4)))
    all_tests = []
    total_passed = 0
    total_failed = 0
    total_skipped = 0
    total_filtered = 0

    with concurrent.futures.ThreadPoolExecutor(max_workers=max_workers) as pool:
        futs = {pool.submit(_run_one_file, snapshot, compiler, env, out, rel): rel for rel in rel_files}
        for fut in concurrent.futures.as_completed(futs):
            res = fut.result()
            if res.get("ok") is not True:
                raise RuntimeError(f"Unit test failure in {futs[fut]}: {res}")
            total_passed += res["passed"]
            total_failed += res["failed"]
            total_skipped += res["skipped"]
            total_filtered += res["filtered_out"]
            all_tests.extend(res["tests"])

    wall_ms = int((time.monotonic() - t0) * 1000)
    names = [row["name"].replace("\\", "/") for row in all_tests]
    combined = {
        "ok": True,
        "passed": total_passed,
        "failed": total_failed,
        "skipped": total_skipped,
        "filtered_out": total_filtered,
        "duration_ms": wall_ms,
        "tests": sorted(all_tests, key=lambda r: r["name"]),
    }
    dump_json(out / "tests.json", combined)

    if (total_passed != len(declared) or total_failed != 0 or total_skipped != 0
            or total_filtered != 0 or sorted(names) != sorted(declared)):
        raise RuntimeError(f"Unit test mismatch: declared={declared}, got={names}, summary={combined}")

    report = {
        "gate": "unit",
        "ok": True,
        "passed": total_passed,
        "failed": total_failed,
        "duration_ms": wall_ms,
        "declared": declared,
        "k_lock_sha256": sha256_file(snapshot / "k.lock"),
    }
    dump_json(out / "report.json", report)
    print(f"UNIT GATE PASSED ({total_passed} compiled K tests, {wall_ms} ms)")


if __name__ == "__main__":
    main()
