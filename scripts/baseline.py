"""Read-only Aster inventory. Only --freeze writes the reviewed reference lock."""
import argparse
import hashlib
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

from toolchain import ASTER_ROOT, ROOT, SPEC, aster_office_baseline, dump_json, sha256_file

LOCK = ROOT / "verification/baseline/office.json"
BASE = SPEC["baseline"]


def git(repo, *args):
    return subprocess.check_output(["git", "--no-optional-locks", "-C", str(repo), *args], text=True).strip()


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def scenarios(path):
    return re.findall(r'^\s*scenario\s+"([^"]+)"', path.read_text("utf-8"), re.M)


def inventory():
    a = ASTER_ROOT
    office = a / "packages/office"
    src = office / "src/internal"
    work = src / "features/work"
    cli = a / "crates/office/crates/cli"
    studio = a / "apps/studio"
    e2e = office / "tests/e2e"
    host = studio / "tests/e2e/office/host-journeys.acl"
    revision = git(a, "rev-parse", "HEAD")
    require(revision == BASE["revision"], f"Aster revision mismatch: {revision}")
    require(not git(a, "status", "--porcelain", "--", "packages/office", "crates/office",
                    "packages/ui", "specs/tla/DesktopOffice*"), "Aster Office reference sources changed")
    trees = {p: git(a, "rev-parse", "HEAD:" + p) for p in
             ("packages/office", "packages/ui", "crates/office", "apps/studio", "apps/desktop", "apps/work")}
    require(git(studio, "rev-parse", "HEAD") == trees["apps/studio"] and not git(
        studio, "status", "--porcelain", "--", "tests/e2e/office"), "Studio host journeys changed")
    version = json.loads((office / "package.json").read_text("utf-8"))["version"]
    require(version == BASE["packages_office_version"], "Office version changed")
    protocol = int(re.search(r'VERSION\s*=\s*(\d+)', (src / "kernel/office-kernel-version.ts").read_text()).group(1))
    require(protocol == SPEC["limits"]["layout_protocol_version"], "Kernel protocol changed")
    cli_version = re.search(r'^version = "(.*?)"', (cli / "Cargo.toml").read_text(), re.M).group(1)
    require(cli_version == BASE["crates_office_version"], "Office CLI version changed")
    extensions = dict(re.findall(r"^  (\w+): '(\w+)',", (work / "work-file-kind.ts").read_text(), re.M))
    templates = dict(re.findall(r"    id: '([^']+)',\s+kind: '(\w+)'",
                                (work / "work-templates.ts").read_text().split("WORK_TEMPLATES:")[1].split("];")[0]))
    commands = re.findall(r'^        Some\("([a-z-]+)"\) =>', (cli / "src/office_native_cli.rs").read_text(), re.M)
    tools = re.findall(r'name = "(office_\w+)"', (cli / "src/office_mcp.rs").read_text())
    suites = {p.stem: scenarios(p) for p in sorted(e2e.glob("*.acl"))}
    require(sum(map(len, suites.values())) == 40, "Unexpected ACL inventory")
    with tempfile.TemporaryDirectory() as temp:
        generated = Path(temp) / "markdown.acl"
        subprocess.run([sys.executable, "-IB", str(e2e / "markdownMatrix.py"), str(generated)],
                       cwd=temp, check=True, capture_output=True, timeout=30)
        suites["markdown-matrix"] = scenarios(generated)
        matrix_hash = sha256_file(generated)
    suites["studio-host"] = scenarios(host)
    for key, items, expected in (("extensions", extensions, 13), ("templates", templates, 18),
                                 ("CLI", commands, 29), ("MCP", tools, 23),
                                 ("markdown-matrix", suites["markdown-matrix"], 234),
                                 ("studio-host", suites["studio-host"], 4)):
        require(len(items) == len(set(items)) == expected, f"Unexpected {key} inventory: {len(items)}")
    require(all(ids and len(ids) == len(set(ids)) for ids in suites.values()), "Missing or duplicate scenario ID")
    models = {}
    for f in sorted((a / "specs/tla").glob("DesktopOffice.*")) + sorted(
            (a / "specs/tla").glob("DesktopOffice[A-Z]*.*")):
        if f.suffix in (".tla", ".cfg"):
            models[f.name] = sha256_file(f)
            require(models[f.name] == sha256_file(ROOT / "verification/tla" / f.name), f"Model drift: {f.name}")
    require(len(models) == 22, "Expected 11 upstream model/config pairs")
    fonts = {p.name: sha256_file(p) for p in sorted((ROOT / "assets/fonts").glob("*.[ot]tf"))}
    require(len(fonts) == 4, "Expected four Noto fonts")
    return {"revision": revision, "trees": trees, "office": version, "cli": cli_version,
            "kernel": protocol, "extensions": extensions, "templates": templates,
            "commands": commands, "mcp": sorted(tools), "suites": suites,
            "markdown_matrix_sha256": matrix_hash, "models": models, "fonts": fonts}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--freeze", action="store_true")
    args = parser.parse_args()
    result = inventory()
    if args.freeze:
        dump_json(LOCK, result)
    require(json.loads(LOCK.read_text("utf-8")) == result, "Reference differs from reviewed inventory")
    cli = aster_office_baseline()
    v = json.loads(subprocess.check_output([str(cli), "--version", "--json"], timeout=15))
    require(v["data"]["version"] == result["cli"], "Reference binary version mismatch")
    dist = ASTER_ROOT / "packages/office/dist"
    for name, digest in result["fonts"].items():
        require(sha256_file(dist / name) == digest, f"Reference font mismatch: {name}")
    for name in ["core.js", "react.js", "styles.css", "office-kernel.wasm"]:
        require((dist / name).is_file(), f"Missing reference build asset: {name}")
    assets = {str(p.relative_to(dist)): sha256_file(p) for p in sorted(dist.rglob("*")) if p.is_file()}
    report = {"gate": "baseline", "ok": True, "inventory_sha256": sha256_file(LOCK),
              "cli_sha256": sha256_file(cli), "assets": assets,
              "dist_sha256": hashlib.sha256(json.dumps(assets, sort_keys=True).encode()).hexdigest()}
    dump_json(ROOT / "target/verification/baseline/report.json", report)
    print(f"Baseline {result['revision'][:9]} verified: 278 scenarios inventoried, 29 commands, 23 tools")


if __name__ == "__main__":
    main()
