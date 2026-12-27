"""Run the pure K assigned-review consumer against the relocated SDK."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

from gate_sdk import environment
from sdk_build import SDK, check, current, inventory
from toolchain import ROOT, k_compiler


def exercise():
    manifest = current()
    with tempfile.TemporaryDirectory(prefix="koffice review ") as tmp:
        root = Path(tmp).resolve() / "consumer"
        check(not root.is_relative_to(ROOT), "Consumer must be outside the checkout")
        shutil.copytree(SDK, root)
        check(inventory(root) == manifest["artifacts"], "Incomplete SDK copy")
        entry = "examples/assigned_review.k"
        shutil.copyfile(ROOT / "verification/abi/assigned_review.k", root / entry)
        env = environment(root)
        compiler = k_compiler()
        subprocess.run([compiler, "lock", "--offline", "--locked"], cwd=root, env=env, check=True)
        proc = subprocess.run([compiler, "test", entry, "--build", "--timeout", "600",
                               "--require-tests", "--json"], cwd=root, env=env, stdout=subprocess.PIPE)
        result = json.loads(proc.stdout)
        check(proc.returncode == 0 and result["ok"] is True and result["passed"] == 1 and
              result["failed"] == result["skipped"] == result["filtered_out"] == 0 and
              [(row["name"].replace("\\", "/"), row["status"]) for row in result["tests"]] ==
              [(entry + "::test_assigned_review_across_tenants", "ok")], str(result))
        return result


if __name__ == "__main__":
    print(json.dumps(exercise()))
