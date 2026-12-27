"""Exercise the generated Bash completions with real, separately passed command words."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory


# Bash 3.2 joins words when the array slice is assigned with a newline-only IFS.
# Call the function registered by the generated script just as Readline would.
RUN = r"""
set -e
source "$1"
shift
COMP_WORDS=("$@")
COMP_CWORD=$((${#COMP_WORDS[@]} - 1))
set -- $(complete -p "${COMP_WORDS[0]}")
while [[ $# -gt 0 && $1 != -F ]]; do shift; done
[[ $# -ge 2 ]]
"$2"
printf '%s\n' "${COMPREPLY[@]}"
"""


def exercise(app, cli):
    bash = shutil.which("bash")
    if not bash:
        raise RuntimeError("Bash is required to test the generated completions")
    common = [
        (["get", "草稿 A.docx", "--de"], ["--depth"]),
        (["schema", "collab", "mu"], ["mutate"]),
        (["help", "desk"], ["desktop"]),
        (["completion", "f"], ["fish"]),
    ]
    direct = [
        (["--op"], ["--open"]),
        (["--open", "notes 甲.md", "--sc"], ["--script"]),
        (["--surface", "p"], ["presentation", "pdf"]),
        (["--json", "--op"], ["--open"]),
    ]
    counts = {}
    with TemporaryDirectory(prefix="KOffice Bash ") as folder:
        root = Path(folder)
        env = dict(os.environ, HOME=str(root))
        env.pop("BASH_ENV", None)
        for name, program, cases in [("koffice", app, common + direct), ("koffice-cli", cli, common)]:
            exe = program.resolve(strict=True)
            env["PATH"] = os.pathsep.join((str(exe.parent), os.defpath))
            script = root / (name + ".bash")
            script.write_bytes(subprocess.check_output([exe, "completion", "bash"], cwd=root, env=env, timeout=30))
            for words, expected in cases:
                got = subprocess.check_output([bash, "--noprofile", "--norc", "-c", RUN, "probe",
                                               script, name, *words], cwd=root, env=env,
                                              timeout=30, encoding="utf-8").splitlines()
                if got != expected:
                    raise AssertionError((name, words, got, expected))
            counts[name] = len(cases)
    return counts


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--cli", type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(exercise(args.app, args.cli), sort_keys=True))
