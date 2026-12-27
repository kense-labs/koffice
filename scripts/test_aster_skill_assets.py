"""Read the packaged skill files exposed by each installed CLI and verify --full."""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from toolchain import ROOT, aster_office_baseline, sha256_file


def check_skills(exe, work, local):
    def read(*args, error=None):
        result = subprocess.run([exe, "skills", *args, "--json"], cwd=work, capture_output=True,
                                timeout=15, input=b"", env=dict(os.environ, HOME=str(work),
                                                               USERPROFILE=str(work), TMPDIR=str(work)))
        reply = json.loads(result.stdout)
        if (reply["schemaVersion"] != 1 or reply["ok"] != (error is None)
                or result.returncode != int(error is not None)
                or error and reply["error"]["code"] != error):
            raise AssertionError((exe, args, result.returncode, result.stdout[:240]))
        return reply.get("data")

    catalog = read("list")
    items = catalog["skills"] if local else catalog
    root = Path(read("path")["path"]).resolve(strict=True)
    if not items or len(items) != len({item["name"] for item in items}):
        raise AssertionError((exe, "empty or duplicate skills"))
    references = 0
    for item in items:
        name = item["name"]
        folder = Path(read("path", name)["path"]).resolve(strict=True)
        source = folder / "SKILL.md"
        if folder != root / name or source != Path(item["path"]).resolve(strict=True):
            raise AssertionError((name, "inconsistent installed paths"))
        raw = source.read_bytes()
        manifest = read("manifest", name)
        short = read("get", name)
        full = read("get", name, "--full")
        for reply in (manifest, short, full):
            if any(reply[field] != item[field] for field in ("name", "description", "path")):
                raise AssertionError((name, "inconsistent skill identity"))
        if (manifest["contentBytes"], manifest["contentSha256"]) != (len(raw), sha256(raw).hexdigest()):
            raise AssertionError((name, "invalid metadata"))
        if short["full"] is not False or full["full"] is not True or short["content"].encode() != raw:
            raise AssertionError((name, "invalid standalone content"))
        bundled = bytearray(raw)
        files = sorted((folder / "references").glob("*.md"))
        expected = []
        for path in files:
            ref = path.relative_to(folder).as_posix()
            content = path.read_bytes()
            expected.append(dict(name=ref, bytes=len(content), sha256=sha256(content).hexdigest()))
            # The two installed packages use different Markdown separators.
            heading = f"\n## {ref}\n\n" if local else f"\n\n---\n\n## Bundled reference: {ref}\n\n"
            bundled.extend(heading.encode())
            bundled.extend(content)
        if bundled != full["content"].encode() or manifest["references"] != expected:
            raise AssertionError((name, "incorrect reference manifest or full skill bytes"))
        references += len(files)
    if not references:
        raise AssertionError((exe, "no bundled references exercised"))
    for action in ("get", "manifest", "path"):
        read(action, "absent-office-skill", error="use.office.skill_not_found")
    read("get", "--full", error="use.cli.invalid_usage")
    return dict(skills=len(items), references=references, binarySha256=sha256_file(exe))


def exercise(cli, reference):
    with TemporaryDirectory(prefix="Office skills 对读 ") as tmp:
        root = Path(tmp)
        results = {"aster": check_skills(reference, root, False), "koffice": check_skills(cli, root, True)}
        if results["aster"]["binarySha256"] == results["koffice"]["binarySha256"] or list(root.iterdir()):
            raise AssertionError("Expected distinct installed programs and no user state")
        return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice.exe" if os.name == "nt" else "koffice"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli.resolve(strict=True), (args.aster or aster_office_baseline()).resolve(strict=True))))
