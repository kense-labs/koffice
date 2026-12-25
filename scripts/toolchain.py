"""Centralized locked toolchain resolver and build driver for KOffice."""
import hashlib
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SPEC = json.loads((ROOT / ".kact" / "products.json").read_text("utf-8"))
ASTER_ROOT = Path(os.environ.get("KOFFICE_ASTER_BASELINE", SPEC["baseline"]["aster_root"]))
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
    env["PATH"] = ":".join(extra + [env.get("PATH", "")])
    return env


def k_compiler() -> Path:
    candidates = [
        os.environ.get("KOFFICE_K_COMPILER"),
        str(ASTER_ROOT / f"target/k-toolchain/klang-v{SPEC['klang']}-macos-arm64-verified/k"),
        shutil.which("k"),
    ]
    for c in candidates:
        if c and Path(c).is_file():
            return Path(c).resolve()
    raise SystemExit("Locked klang v0.9.2 compiler not found. Set KOFFICE_K_COMPILER.")


def z3_binary() -> Path:
    for c in [os.environ.get("KOFFICE_Z3"), shutil.which("z3", path=tool_env()["PATH"])]:
        if c and Path(c).is_file():
            return Path(c).resolve()
    raise SystemExit("z3 solver not found on PATH.")


def java_binary() -> Path:
    temurin = ASTER_ROOT / "target/aster-formal-tools/temurin/Contents/Home/bin/java"
    for c in [os.environ.get("KOFFICE_JAVA"), str(temurin), shutil.which("java")]:
        if c and Path(c).is_file():
            return Path(c).resolve()
    raise SystemExit("Java runtime not found for TLC.")


def tla_jar() -> Path:
    jar = Path(os.environ.get("KOFFICE_TLA_JAR", ASTER_ROOT / "target/aster-formal-tools/tla2tools-1.7.4.jar")).resolve()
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


def cmd_build() -> None:
    k = k_compiler()
    env = tool_env()
    out_dir = ROOT / "target" / "bin"
    out_dir.mkdir(parents=True, exist_ok=True)
    subprocess.run([str(k), "lock", "--offline", "--locked"], cwd=ROOT, env=env, check=True)
    for app_name, entry in [
        ("koffice-cli", ROOT / "apps/koffice-cli/main.k"),
        ("koffice", ROOT / "apps/koffice/main.k"),
    ]:
        out_bin = out_dir / app_name
        subprocess.run([str(k), "build", str(entry), "-o", str(out_bin), "--offline"], cwd=ROOT, env=env, check=True)
        print(f"Built {out_bin.relative_to(ROOT)} ({out_bin.stat().st_size} bytes)")


if __name__ == "__main__":
    action = sys.argv[1] if len(sys.argv) > 1 else "build"
    if action == "lock":
        cmd_lock()
    elif action == "build":
        cmd_build()
    else:
        raise SystemExit(f"Unknown action: {action}")
