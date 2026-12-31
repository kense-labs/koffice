"""Relocate and exercise the macOS desktop developer preview. No release signing."""
import json
import platform
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import aster_files
from package_release import check_release_reports
from sdk_build import VERSION, check, inventory
from sdk_package import archive, unpack_verified
from office_sbom import inventory_bom
from toolchain import ROOT, SKILL_FILES, SKILL_ROOT, binary_hashes, dump_json, sha256_file

OUT = ROOT / "target/desktop"
EXECUTABLES = {"bin/koffice", "bin/koffice-cli", "bin/koffice-migrate", "bin/koffice-server"}


def inputs():
    files = {name: ROOT / "target" / name for name in EXECUTABLES}
    for name in SKILL_FILES:
        files["bin/skills/" + name] = SKILL_ROOT / name
    files["templates.LICENSE.txt"] = ROOT / "assets/templates/LICENSE"
    files["kcli.LICENSE.txt"] = ROOT / "assets/kcli/LICENSE"
    files["regex-syntax.LICENSE.txt"] = ROOT / "assets/regex-syntax/LICENSE"
    files["README.md"] = ROOT / "docs/desktop-preview.md"
    files["migration.md"] = ROOT / "docs/aster-migration.md"
    for name in ("noto-naskh-arabic", "noto-sans", "noto-sans-hans", "noto-sans-hebrew", "noto-emoji"):
        for suffix in (".LICENSE.txt", "-regular.otf" if name == "noto-sans-hans" else "-regular.ttf"):
            path = "assets/fonts/" + name + suffix
            files[path] = ROOT / path
    for example in aster_files.SAMPLES.values():
        files["examples/" + Path(example).name] = ROOT / "verification/fixtures" / example
    return files


def smoke(artifact, files):
    with tempfile.TemporaryDirectory(prefix="KOffice desktop 消费者 ") as folder:
        outside = Path(folder).resolve()
        check(not outside.is_relative_to(ROOT), "Unpack outside the checkout")
        root = outside / "koffice"
        unpack_verified(artifact, root, files, EXECUTABLES)
        guides = subprocess.run([root / "bin/koffice", "skills", "path", "--json"], cwd=outside,
                                capture_output=True, check=True, timeout=15)
        check(Path(json.loads(guides.stdout)["data"]["path"]).resolve() == root / "bin/skills",
              "The relocated CLI must resolve its packaged guides")
        # Run from an unrelated directory to exclude a fallback to checkout fonts.
        code = ("import aster_files, json, sys; from pathlib import Path; "
                "print(json.dumps(aster_files.exercise(Path(sys.argv[1]))))")
        proc = subprocess.run([sys.executable, "-B", "-c", code, root / "bin/koffice"],
                              cwd=outside, env={"PYTHONPATH": str(ROOT / "scripts"), "PATH": "/usr/bin:/bin"},
                              capture_output=True, check=True, timeout=120)
        rows = json.loads(proc.stdout)
        samples = {}
        for ext, path in aster_files.SAMPLES.items():
            row = rows[ext]
            check(row["passed"] is True and row["source_preserved"] is True and
                  row["saved_sha256"] == row["reopen_sha256"] and
                  row["source_sha256"] == files["examples/" + Path(path).name],
                  f"Unpacked {ext} failed: {row.get('reason')}")
            samples[ext] = row["independent_parse"]
        for name in aster_files.TEMPLATES:
            check(rows[name]["passed"] is True, f"Unpacked template {name} failed: {rows[name].get('reason')}")
            samples[name] = rows[name]["initial"]
        check(inventory(root) == files, "Desktop tests changed the unpacked preview")
        return samples


def main():
    check(sys.platform == "darwin" and platform.machine() == "arm64" and "-preview." in VERSION,
          "Only the macOS arm64 desktop developer preview is supported")
    check_release_reports()
    bins = binary_hashes()
    paths = inputs()
    check(all(p.is_file() and not p.is_symlink() for p in paths.values()), "Invalid input")
    before = {name: sha256_file(p) for name, p in paths.items()}
    check({f"bin/{k}": v for k, v in bins.items()} == {k: before[k] for k in EXECUTABLES},
          "Desktop binaries differ from the verified build")
    name = f"koffice-desktop-{VERSION}-macos-arm64.tar.gz"
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=OUT) as folder:
        work = Path(folder)
        stage = work / "source"
        for rel, path in paths.items():
            dest = stage / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(path, dest)
        check(inventory(stage) == before, "Desktop contents changed")
        dump_json(stage / "manifest.json", dict(version=VERSION, channel="desktop-preview", arch="macos-arm64",
                                               enterprise_ready=False, files=before))
        files = inventory(stage)
        artifact = work / name
        archive(stage, artifact, files, EXECUTABLES)
        digest = sha256_file(artifact)
        samples = smoke(artifact, files)
        check_release_reports()
        check(digest == sha256_file(artifact) and before == {k: sha256_file(v) for k, v in paths.items()},
              "Desktop preview changed during verification")
        dump_json(work / (name + ".json"), dict(archive=name, sha256=digest, files=files, samples=samples))
        (work / (name + ".sha256")).write_text(f"{digest}  {name}\n", encoding="ascii")
        dump_json(work / (name + ".cdx.json"), inventory_bom(artifact, files, digest, "KOffice Desktop", VERSION))
        for suffix in (".sha256", ".json", ".cdx.json", ""):
            (work / (name + suffix)).replace(OUT / (name + suffix))
    print(f"Verified unpacked desktop preview: {OUT / name}")


if __name__ == "__main__":
    main()
