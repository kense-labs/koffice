#!/usr/bin/env python3
"""Exercise the real Linux X11 KGPUI branch inside a disposable Linux VM.

The host machine may be macOS or Windows, so this gate uses Docker's Linux
runtime and Xvfb. It proves the Linux branch can create an X11 window, submit
a frame, receive the initial resize event, and close cleanly. It does not
claim evidence for a native Windows desktop or a physical Linux GPU.
"""
from __future__ import annotations

import argparse
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "packages/kgpui/c_src/kgpui_stub.c"
SMOKE = ROOT / "scripts/native/kgpui_linux_runtime_smoke.c"
IMAGE = "koffice-kgpui-linux-runtime:bookworm"
DOCKERFILE = ROOT / "scripts/native/kgpui_linux_runtime.Dockerfile"


def run(required: bool) -> int:
    docker = shutil.which("docker")
    if not docker:
        message = "Docker is required for Linux KGPUI runtime smoke"
        if required:
            raise SystemExit(message)
        print("KGPUI Linux X11 runtime smoke skipped because Docker is unavailable")
        return 0
    image = subprocess.run(
        [docker, "image", "inspect", IMAGE], capture_output=True, text=True
    )
    if image.returncode != 0:
        subprocess.run([
            docker, "build", "--platform", "linux/amd64", "-t", IMAGE,
            "-f", str(DOCKERFILE), str(DOCKERFILE.parent),
        ], cwd=ROOT, check=True)
    command = [
        docker, "run", "--rm", "--platform", "linux/amd64",
        "-v", f"{ROOT}:/src:ro", IMAGE, "sh", "-ceu", r'''
cc -std=c11 -Wall -Wextra -Werror -D__linux__ \
  /src/packages/kgpui/c_src/kgpui_stub.c \
  /src/scripts/native/kgpui_linux_runtime_smoke.c \
  -lX11 -o /tmp/kgpui-linux-runtime-smoke
Xvfb :99 -screen 0 1024x768x24 >/tmp/kgpui-xvfb.log 2>&1 &
xvfb_pid=$!
trap 'kill "$xvfb_pid" >/dev/null 2>&1 || true' EXIT
sleep 0.2
DISPLAY=:99 /tmp/kgpui-linux-runtime-smoke
'''
    ]
    result = subprocess.run(command, cwd=ROOT, text=True)
    if result.returncode == 0:
        print("KGPUI Linux X11 runtime smoke passed in Docker/Xvfb")
    return result.returncode


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--required", action="store_true")
    args = parser.parse_args()
    return run(args.required)


if __name__ == "__main__":
    raise SystemExit(main())
