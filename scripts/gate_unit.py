"""Gate 3: Compile and run complete native K unit suite from a frozen copy."""
import json
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

from toolchain import ROOT, dump_json, k_compiler, sha256_file, tool_env


def main() -> None:
    compiler = k_compiler()
    env = tool_env()
    out = ROOT / "target/verification/unit"
    out.mkdir(parents=True, exist_ok=True)

    subprocess.run([str(compiler), "lock", "--offline", "--locked"], cwd=ROOT, env=env, check=True)

    test_files = sorted((ROOT / "tests").rglob("*.k"))
    if not test_files:
        raise SystemExit("No K unit tests found under tests/")

    declared = []
    for tf in test_files:
        rel = tf.relative_to(ROOT).as_posix()
        for fn in re.findall(r"^fn\s+(test_[a-zA-Z0-9_]+)\s*\(", tf.read_text("utf-8"), re.M):
            declared.append(f"{rel}::{fn}")

    with tempfile.TemporaryDirectory(dir=out, prefix="frozen-") as tmp:
        stage = Path(tmp) / "koffice"
        stage.mkdir()
        shutil.copyfile(ROOT / "k.kcl", stage / "k.kcl")
        shutil.copyfile(ROOT / "k.lock", stage / "k.lock")
        for sub in ("packages", "tests", "assets"):
            if (ROOT / sub).is_dir():
                shutil.copytree(ROOT / sub, stage / sub)
        subprocess.run([str(compiler), "lock", "--offline", "--locked"], cwd=stage, env=env, check=True)
        proc = subprocess.run(
            [str(compiler), "test", "tests", "--build", "--timeout", "600", "--require-tests", "--json"],
            cwd=stage, env=env, text=True, capture_output=True, check=False,
        )
        (out / "tests.json").write_text(proc.stdout, encoding="utf-8")
        if proc.returncode != 0:
            raise RuntimeError(f"k test failed (rc={proc.returncode}):\n{proc.stderr}\n{proc.stdout}")
        res = json.loads(proc.stdout)
        names = [row["name"].replace("\\", "/") for row in res["tests"]]
        if (res.get("ok") is not True or res["passed"] != len(declared)
                or res["failed"] != 0 or res["skipped"] != 0 or res["filtered_out"] != 0
                or sorted(names) != sorted(declared)):
            raise RuntimeError(f"Unit test mismatch: declared={declared}, got={names}, summary={res}")

    report = {
        "gate": "unit",
        "ok": True,
        "passed": res["passed"],
        "failed": res["failed"],
        "duration_ms": res.get("duration_ms", 0),
        "declared": declared,
        "k_lock_sha256": sha256_file(ROOT / "k.lock"),
    }
    dump_json(out / "report.json", report)
    print(f"UNIT GATE PASSED ({res['passed']} compiled K tests, {res.get('duration_ms', 0)} ms)")


if __name__ == "__main__":
    main()
