"""Build a relocatable macOS SDK and compare K's actual ABI with the public header."""
import json
import platform
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

from sdk_contract import CAPABILITIES, VERSION, verify as verify_contract
from gate_pure_k import inspect_binary
from toolchain import ROOT, build_inputs, dump_json, k_compiler, sha256_file, tool_env

BASE = ROOT / "target/sdk"
SDK = BASE / "koffice"
LIBRARY = "lib/libkoffice.dylib"
MCP = "bin/koffice-sdk-mcp"
SERVER = "bin/koffice-server"
MIGRATE = "bin/koffice-migrate"
HEADER = "include/koffice.h"



def check(ok, why):
    if not ok:
        raise RuntimeError(why)


def sources():
    verify_contract()
    state = build_inputs()
    files = [Path(__file__), ROOT / "scripts/sdk_contract.py", ROOT / "scripts/gate_pure_k.py", ROOT / "scripts/toolchain.py"]
    files.append(ROOT / "docs/aster-migration.md")
    files.extend(p for p in (ROOT / "sdk").rglob("*") if p.is_file())
    state["files"].update({p.relative_to(ROOT).as_posix(): sha256_file(p) for p in sorted(files)})
    return state


def check_executables(root):
    for rel in (MCP, LIBRARY, SERVER, MIGRATE):
        path = root / rel
        check(path.is_file() and not path.is_symlink() and path.stat().st_mode & 0o111 == 0o111,
              f"Missing or non-executable file {rel}")


def inventory(root):
    result = {}
    for path in sorted(root.rglob("*")):
        check(not path.is_symlink(), f"Unexpected symlink {path}")
        if path.is_file():
            result[path.relative_to(root).as_posix()] = sha256_file(path)
    return result


def signatures(src, generated):
    # Strip compiler-private typedefs and placeholder parameter names.
    integer, buf = ("k_i64", "sl_u8") if generated else ("int64_t", "ko_bytes")
    check(f"typedef struct {{ uint8_t *data; int64_t len; }} {buf};" in src, "Changed byte slice layout")
    check("void k_init(int argc, char **argv);" in src and "void k_exit(void);" in src,
          "Missing K lifecycle functions")
    sigs = {}
    for result, symbol, params in re.findall(r"^(\w+) (ko_v1_\w+)\(([^)]*)\);", src, re.M):
        check(result == integer and symbol not in sigs, f"Duplicate or unsupported export {symbol}")
        args = []
        for arg in ([] if params == "void" else params.split(",")):
            kind, _ = arg.split()
            check(kind in (integer, buf), f"Unexpected argument type in {symbol}")
            args.append("i64" if kind == integer else "bytes")
        sigs[symbol] = args
    check(sigs and "ko_v1_editor_render" in sigs and "ko_v1_ai_preview_bytes" in sigs, "Incomplete exports")
    return sigs


def verify_abi(root, generated):
    public = (root / HEADER).read_text()
    api = signatures(public, False)
    check(api == signatures(generated.read_text(), True), "K export signatures differ from koffice.h")
    statuses = dict(re.findall(r"KO_(\w+)\s*=\s*(-?\d+)", public))
    actual = dict(re.findall(r"const (\w+): i64 = (-?\d+);", (root / "packages/koffice_sdk/runtime.k").read_text()))
    check(statuses and statuses == {k: v for k, v in actual.items() if int(v) <= 0}, "SDK status code mismatch")
    nm = subprocess.check_output(["nm", "-gU", root / LIBRARY], text=True)
    symbols = {line.split()[-1].removeprefix("_") for line in nm.splitlines() if line.strip()}
    check(symbols == set(api) | {"k_init", "k_exit"}, f"Unexpected dynamic symbols {symbols ^ set(api)}")
    return api


def current():
    path = BASE / "build.json"
    check(path.is_file(), "Build the SDK with just sdk-build")
    manifest = json.loads(path.read_text())
    check_executables(SDK)
    check(manifest["version"] == VERSION and manifest["inputs"] == sources()
          and manifest["artifacts"] == inventory(SDK), "Stale or modified SDK. Run just sdk-build")
    check(manifest["abi"] == signatures((SDK / HEADER).read_text(), False), "SDK header mismatch")
    return manifest


def check_worker_capture(code):
    # K 0.9.2 emits INT64_MAX as the size of a non-flat root capture.
    # Such a worker can compile but crashes before it starts processing.
    check("k_tmain_office_compute_task" in code and "k_tmain_office_supervise_task" in code,
          "Missing SDK background workers")
    check(not re.search(r"K_MEMCPY\([^;]*,\s*9223372036854775807\s*\)", code)
          and not re.search(r"K_MEMCPY\(&K_GL->(?:runtime|room_workspace|fonts)_g, img", code),
          "Invalid K worker capture. Do not transfer a root owner to a worker.")


def audit_workers(compiler, env, temp):
    entry = temp / "audit.k"
    output = temp / "audit.c"
    entry.write_bytes((ROOT / "packages/koffice_abi/koffice_abi.k").read_bytes() + b"\nfn main() {}\n")
    subprocess.run([compiler, "--standalone", "--offline", "-o", output, entry],
                   cwd=ROOT, env=env, check=True, timeout=180)
    check_worker_capture(output.read_text())


def build():
    check(platform.system() == "Darwin", "The native SDK distribution currently targets macOS")
    BASE.mkdir(parents=True, exist_ok=True)
    compiler = k_compiler()
    env = tool_env()
    subprocess.run([compiler, "lock", "--offline", "--locked"], cwd=ROOT, env=env, check=True)
    inputs = sources()
    with tempfile.TemporaryDirectory(dir=BASE) as tmp:
        audit_workers(compiler, env, Path(tmp))
        stage = Path(tmp) / "koffice"
        shutil.copytree(ROOT / "sdk", stage)
        for name in ("packages", "assets/fonts", "assets/skills", "assets/regex-syntax"):
            shutil.copytree(ROOT / name, stage / name)
        for name in ("k.kcl", "k.lock"):
            shutil.copy2(ROOT / name, stage / name)
        lib = stage / LIBRARY
        lib.parent.mkdir()
        (stage / "bin").mkdir()
        generated = Path(tmp) / "generated.h"
        subprocess.run([compiler, "build", "--offline", "--shared", "--header", generated,
                        "packages/koffice_abi/koffice_abi.k", "-o", lib], cwd=ROOT, check=True, env=env)
        # The compiler's default install ID includes a transient linker directory.
        subprocess.run(["install_name_tool", "-id", "@rpath/" + lib.name, lib], check=True)
        subprocess.run(["codesign", "--force", "--sign", "-", lib], check=True)
        subprocess.run(["codesign", "--verify", "--strict", lib], check=True)
        api = verify_abi(stage, generated)
        subprocess.run([compiler, "build", "--offline", "apps/koffice-sdk-mcp/main.k", "-o", stage / MCP],
                       cwd=ROOT, check=True, env=env)
        subprocess.run([compiler, "build", "--offline", "apps/koffice-server/main.k", "-o", stage / SERVER],
                       cwd=ROOT, check=True, env=env)
        subprocess.run([compiler, "build", "--offline", "apps/koffice-migrate/main.k", "-o", stage / MIGRATE],
                       cwd=ROOT, check=True, env=env)
        shutil.copyfile(ROOT / "docs/aster-migration.md", stage / "migration.md")
        for binary in (lib, stage / MCP, stage / SERVER, stage / MIGRATE):
            _, errors = inspect_binary(binary, install_id="@rpath/" + lib.name if binary == lib else None)
            check(not errors, "\n".join(errors))
        check(inputs == sources(), "Sources changed during SDK compilation")
        dump_json(stage / "sdk.json", dict(version=VERSION, platform=inputs["platform"], arch=inputs["arch"],
                  abi=api, channel="preview", capabilities=CAPABILITIES, files=inventory(stage)))
        if SDK.exists():
            shutil.rmtree(SDK)
        stage.rename(SDK)
        dump_json(BASE / "build.json", dict(version=VERSION, abi=api, inputs=inputs, artifacts=inventory(SDK)))
    current()
    print(f"KOffice SDK {VERSION} built at {SDK} ({len(api)} C functions)")


if __name__ == "__main__":
    build()
