#!/usr/bin/env python3
"""Run the Win32 KGPUI branch through a Windows ABI emulator.

The executable is cross-compiled with Zig and executed with Wine in a Linux
container. This validates the Win32 ABI and message/present path. It is
reported as emulated evidence and never substitutes for a native Windows host
gate.
"""
from __future__ import annotations

import argparse
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "packages/kgpui/c_src/kgpui_stub.c"
SMOKE = ROOT / "scripts/native/kgpui_windows_runtime_smoke.c"
DOCKERFILE = ROOT / "scripts/native/kgpui_windows_runtime.Dockerfile"
IMAGE = "koffice-kgpui-windows-runtime:bookworm"


def run(required: bool) -> int:
    zig = shutil.which("zig")
    docker = shutil.which("docker")
    if not zig or not docker:
        message = "Zig and Docker are required for Win32 emulated runtime smoke"
        if required:
            raise SystemExit(message)
        print("KGPUI Win32 emulated runtime smoke skipped because Zig or Docker is unavailable")
        return 0
    with tempfile.TemporaryDirectory(prefix="koffice-kgpui-win32-") as td:
        exe = Path(td) / "kgpui-win32-smoke.exe"
        subprocess.run([
            zig, "cc", "-target", "x86_64-windows-gnu", "-std=c11",
            "-Wall", "-Wextra", "-Werror", str(SOURCE), str(SMOKE),
            "-lgdi32", "-luser32", "-o", str(exe),
        ], cwd=ROOT, check=True)
        image = subprocess.run([docker, "image", "inspect", IMAGE], capture_output=True, text=True)
        if image.returncode != 0:
            subprocess.run([
                docker, "build", "--platform", "linux/amd64", "-t", IMAGE,
                "-f", str(DOCKERFILE), str(DOCKERFILE.parent),
            ], cwd=ROOT, check=True)
        command = [
            docker, "run", "--rm", "--platform", "linux/amd64",
            "-v", f"{td}:/work:ro", IMAGE, "sh", "-ceu", r'''
Xvfb :99 -screen 0 1024x768x24 >/tmp/kgpui-wine-xvfb.log 2>&1 &
xvfb_pid=$!
trap 'kill "$xvfb_pid" >/dev/null 2>&1 || true' EXIT
sleep 0.2
DISPLAY=:99 WINEDEBUG=-all /usr/lib/wine/wine64 /work/kgpui-win32-smoke.exe
''',
        ]
        result = subprocess.run(command, cwd=ROOT, text=True)
    if result.returncode == 0:
        print("KGPUI Win32 emulated runtime smoke passed through Zig/Wine")
    return result.returncode


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--required", action="store_true")
    args = parser.parse_args()
    return run(args.required)


if __name__ == "__main__":
    raise SystemExit(main())
