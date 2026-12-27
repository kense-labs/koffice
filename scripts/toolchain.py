"""Centralized locked toolchain resolver and build driver for KOffice."""
import hashlib
import json
import os
import platform
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SPEC = json.loads((ROOT / ".kact" / "products.json").read_text("utf-8"))
ASTER_ROOT = Path(os.environ.get("KOFFICE_ASTER_BASELINE", ROOT / SPEC["baseline"]["aster_root"])).resolve()
TOOLS = ROOT / "target/tools"
K_CACHE = ROOT / ".k-cache"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def tool_env() -> dict:
    env = os.environ.copy()
    K_CACHE.mkdir(parents=True, exist_ok=True)
    env["K_HOME"] = str(K_CACHE)
    extra = [
        "/opt/homebrew/bin",
        "/opt/homebrew/opt/llvm/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin",
    ]
    env["PATH"] = os.pathsep.join([env.get("PATH", "")] + (extra if os.name == "posix" else []))
    return env


def k_compiler() -> Path:
    candidates = [
        os.environ.get("KOFFICE_K_COMPILER"),
        str(TOOLS / "klang" / ("k.exe" if os.name == "nt" else "k")),
        shutil.which("k"),
    ]
    for c in candidates:
        if c and Path(c).is_file():
            exe = Path(c).resolve()
            version = subprocess.check_output([str(exe), "--version"], text=True).split()
            if len(version) < 2 or version[1] != "v" + SPEC["klang"]:
                raise SystemExit(f"Unexpected compiler {exe}: {version}")
            return exe
    raise SystemExit("Locked klang v0.9.2 compiler not found. Set KOFFICE_K_COMPILER.")


def z3_binary() -> Path:
    for c in [os.environ.get("KOFFICE_Z3"), shutil.which("z3", path=tool_env()["PATH"])]:
        if c and Path(c).is_file():
            return Path(c).resolve()
    raise SystemExit("z3 solver not found on PATH.")


def java_binary() -> Path:
    temurin = TOOLS / "temurin/Contents/Home/bin/java"
    for c in [os.environ.get("KOFFICE_JAVA"), str(temurin), shutil.which("java")]:
        if c and Path(c).is_file():
            return Path(c).resolve()
    raise SystemExit("Java runtime not found for TLC.")


def tla_jar() -> Path:
    jar = Path(os.environ.get("KOFFICE_TLA_JAR", TOOLS / f"tla2tools-{SPEC['tla2tools']['version']}.jar")).resolve()
    if not jar.is_file():
        raise SystemExit(f"tla2tools jar not found: {jar}")
    if sha256_file(jar) != SPEC["tla2tools"]["sha256"]:
        raise SystemExit(f"tla2tools SHA-256 mismatch: {jar}")
    return jar


def aster_office_baseline() -> Path:
    for c in [
        os.environ.get("KOFFICE_ASTER_OFFICE_BIN"),
        str(ASTER_ROOT / "target/debug/aster-office"),
        str(ASTER_ROOT / "target/release/aster-office"),
    ]:
        if c and Path(c).is_file():
            return Path(c).resolve()
    raise SystemExit("Read-only baseline aster-office binary not found.")


def dump_json(path: Path, obj) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(obj, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def cmd_lock() -> None:
    k = k_compiler()
    subprocess.run([str(k), "lock", "--offline"], cwd=ROOT, env=tool_env(), check=True)
    subprocess.run([str(k), "lock", "--offline", "--locked"], cwd=ROOT, env=tool_env(), check=True)
    print(f"k.lock verified ({sha256_file(ROOT / 'k.lock')[:12]})")


def build_inputs() -> dict:
    files = [ROOT / name for name in ("k.lock", "k.kcl", ".kact/products.json")]
    for directory in ("apps", "packages", "assets/fonts", "assets/templates", "assets/skills", "assets/regex-syntax"):
        files.extend(p for p in sorted((ROOT / directory).rglob("*")) if p.is_file())
    return {"platform": platform.system(), "arch": platform.machine(),
            "compiler": sha256_file(k_compiler()),
            "files": {p.relative_to(ROOT).as_posix(): sha256_file(p) for p in files}}


def binary_hashes() -> dict:
    suffix = ".exe" if os.name == "nt" else ""
    return {name: sha256_file(ROOT / "target/bin" / (name + suffix))
            for name in ("koffice", "koffice-cli", "koffice-server", "koffice-migrate")}


SKILL_ROOT = ROOT / "assets/skills"
SKILL_FILES = ("koffice-native/SKILL.md", "koffice-native/references/worksheets.md",
               "koffice-collab/SKILL.md", "koffice-formulas/SKILL.md", "koffice-pdf/SKILL.md")


def copy_skills(destination: Path) -> None:
    for name in SKILL_FILES:
        target = destination / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(SKILL_ROOT / name, target)
        if sha256_file(target) != sha256_file(SKILL_ROOT / name):
            raise SystemExit(f"Packaged guide differs from its source: {name}")


def require_current_build() -> None:
    path = ROOT / "target/bin/build.json"
    if path.is_file():
        recorded = json.loads(path.read_text(encoding="utf-8"))
        guides = path.parent / "skills"
        if (recorded.get("inputs") == build_inputs() and recorded.get("binaries") == binary_hashes()
                and all((guides / name).is_file() and sha256_file(guides / name) == sha256_file(SKILL_ROOT / name)
                        for name in SKILL_FILES)):
            return
    raise SystemExit("Missing or stale KOffice build. Run just build before verification.")


def cmd_build() -> None:
    from sdk_contract import verify
    verify()
    k = k_compiler()
    env = tool_env()
    out_dir = ROOT / "target" / "bin"
    out_dir.mkdir(parents=True, exist_ok=True)
    subprocess.run([str(k), "lock", "--offline", "--locked"], cwd=ROOT, env=env, check=True)
    manifest = out_dir / "build.json"
    manifest.unlink(missing_ok=True)
    inputs = build_inputs()
    for app_name, entry in [
        ("koffice-cli", ROOT / "apps/koffice-cli/main.k"),
        ("koffice-server", ROOT / "apps/koffice-server/main.k"),
        ("koffice-migrate", ROOT / "apps/koffice-migrate/main.k"),
        ("koffice", ROOT / "apps/koffice/main.k"),
    ]:
        out_bin = out_dir / (app_name + (".exe" if os.name == "nt" else ""))
        subprocess.run([str(k), "build", str(entry), "-o", str(out_bin), "--offline"], cwd=ROOT, env=env, check=True)
        print(f"Built {out_bin.relative_to(ROOT)} ({out_bin.stat().st_size} bytes)")
    copy_skills(out_dir / "skills")
    if inputs != build_inputs():
        raise SystemExit("Build inputs changed during compilation. Retry just build.")
    dump_json(manifest, {"inputs": inputs, "binaries": binary_hashes()})


def reference_fonts():
    # The Aster collector loads four faces. Pin the additional KOffice face separately.
    fonts = {p.name: sha256_file(p) for p in sorted((ROOT / "assets/fonts").glob("*.[ot]tf"))}
    if fonts.pop("noto-emoji-regular.ttf", None) != "de6c18832938afc99caf132b39d6a30a19bac7f2e812e28db2535b4608d27551":
        raise ValueError("Missing or changed KOffice Noto Emoji")
    license_path = ROOT / "assets/fonts/noto-emoji.LICENSE.txt"
    if not license_path.is_file() or sha256_file(license_path) != "500bb1ccf43df7bbb522112f9133a52b16e1c35e809632f5d8609b179152de5b":
        raise ValueError("Missing or changed KOffice Noto Emoji license")
    return fonts


if __name__ == "__main__":
    action = sys.argv[1] if len(sys.argv) > 1 else "build"
    if action == "lock":
        cmd_lock()
    elif action == "build":
        cmd_build()
    else:
        raise SystemExit(f"Unknown action: {action}")
