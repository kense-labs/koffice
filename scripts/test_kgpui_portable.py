#!/usr/bin/env python3
"""Compile and exercise the non-Apple KGPUI host bridge as a C ABI."""
from __future__ import annotations

import os
import subprocess
import tempfile
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "packages/kgpui/c_src/kgpui_stub.c"

SMOKE = r'''
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { uint8_t *data; int64_t len; } kgpui_bytes;
typedef struct { int64_t *data; int64_t len; } kgpui_i64s;
int64_t kgpui_host_probe_gpu(int64_t, int64_t, kgpui_bytes);
int64_t kgpui_host_read_clipboard(kgpui_bytes);
uint8_t kgpui_host_write_clipboard(kgpui_bytes);
int64_t kgpui_host_window_create(kgpui_bytes, int64_t, int64_t);
uint8_t kgpui_host_window_is_open(int64_t);
uint8_t kgpui_host_window_present(int64_t, int64_t, int64_t, kgpui_bytes);
int64_t kgpui_host_window_poll_event(int64_t, kgpui_i64s, kgpui_bytes, kgpui_bytes);
uint8_t kgpui_host_window_close(int64_t);
int64_t kgpui_host_open_file_dialog(kgpui_bytes);
int64_t kgpui_host_save_file_dialog(kgpui_bytes, kgpui_bytes);

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "failed: %s\n", #x); return 1; } } while (0)
int main(void) {
    setenv("KOFFICE_FORCE_PORTABLE", "1", 1);
    uint8_t name[64] = {0};
    int64_t n = kgpui_host_probe_gpu(64, 64, (kgpui_bytes){name, sizeof(name)});
    CHECK(n > 0 && strstr((char *)name, "portable-compositor") != NULL);
    CHECK(kgpui_host_probe_gpu(0, 64, (kgpui_bytes){name, sizeof(name)}) == 0);

    uint8_t copy[32] = {0};
    CHECK(kgpui_host_write_clipboard((kgpui_bytes){(uint8_t *)"hello", 5}) == 1);
    CHECK(kgpui_host_read_clipboard((kgpui_bytes){copy, sizeof(copy)}) == 5);
    CHECK(memcmp(copy, "hello", 5) == 0);

    int64_t handle = kgpui_host_window_create((kgpui_bytes){(uint8_t *)"test", 4}, 640, 480);
    CHECK(handle != 0 && kgpui_host_window_is_open(handle));
    int64_t meta[8] = {0};
    CHECK(kgpui_host_window_poll_event(handle, (kgpui_i64s){meta, 8}, (kgpui_bytes){0}, (kgpui_bytes){0}) == 1);
    CHECK(meta[0] == 10 && meta[1] == 640 && meta[2] == 480);
    uint8_t pixels[4 * 4 * 4] = {0};
    CHECK(kgpui_host_window_present(handle, 4, 4, (kgpui_bytes){pixels, sizeof(pixels)}) == 1);
    memset(meta, 0, sizeof(meta));
    CHECK(kgpui_host_window_poll_event(handle, (kgpui_i64s){meta, 8}, (kgpui_bytes){0}, (kgpui_bytes){0}) == 1);
    CHECK(meta[0] == 10 && meta[1] == 4 && meta[2] == 4);
    CHECK(kgpui_host_window_close(handle) == 1);

    setenv("KOFFICE_OPEN_FILE", "/tmp/input.docx", 1);
    setenv("KOFFICE_SAVE_FILE", "/tmp/output.docx", 1);
    memset(copy, 0, sizeof(copy));
    CHECK(kgpui_host_open_file_dialog((kgpui_bytes){copy, sizeof(copy)}) == 15);
    CHECK(memcmp(copy, "/tmp/input.docx", 15) == 0);
    memset(copy, 0, sizeof(copy));
    CHECK(kgpui_host_save_file_dialog((kgpui_bytes){0}, (kgpui_bytes){copy, sizeof(copy)}) == 16);
    CHECK(memcmp(copy, "/tmp/output.docx", 16) == 0);
    puts("KGPUI portable backend smoke passed");
    return 0;
}
'''


def compile_platform_variants(root: Path) -> None:
    """Compile the real Linux and Windows branches without claiming runtime evidence."""
    clang = shutil.which(os.environ.get("CC", "clang")) or shutil.which("clang")
    if not clang:
        raise RuntimeError("clang is required for KGPUI platform compile checks")
    linux = [clang, "-std=c11", "-Wall", "-Wextra", "-Werror", "-D__linux__", "-fsyntax-only"]
    pkg = shutil.which("pkg-config")
    if pkg:
        probe = subprocess.run([pkg, "--cflags", "x11"], text=True, capture_output=True)
        if probe.returncode == 0:
            linux.extend(probe.stdout.split())
    subprocess.run([*linux, str(SOURCE)], check=True, cwd=ROOT)
    if pkg and probe.returncode == 0:
        libs = subprocess.run([pkg, "--libs", "x11"], text=True, capture_output=True)
        if libs.returncode == 0:
            linked = root / "kgpui-linux-link"
            link_main = root / "kgpui-link-main.c"
            link_main.write_text("int main(void) { return 0; }\n", encoding="utf-8")
            subprocess.run([clang, "-std=c11", "-Wall", "-Wextra", "-Werror", "-D__linux__",
                            *probe.stdout.split(), str(SOURCE), str(link_main), "-o", str(linked),
                            *libs.stdout.split()],
                           check=True, cwd=ROOT)
            print("KGPUI X11 link passed")

    zig = shutil.which("zig")
    if zig:
        subprocess.run([zig, "cc", "-target", "x86_64-windows-gnu", "-std=c11",
                        "-Wall", "-Wextra", "-Werror", "-c", str(SOURCE),
                        "-o", str(root / "kgpui-win32.o")], check=True, cwd=ROOT)
        print("KGPUI Win32 branch compile passed")
    else:
        print("KGPUI Win32 branch compile skipped because zig is unavailable")
    print("KGPUI X11 branch compile passed")


def main() -> None:
    cc = os.environ.get("CC", "clang")
    with tempfile.TemporaryDirectory(prefix="koffice-kgpui-") as td:
        root = Path(td)
        test = root / "smoke.c"
        exe = root / ("smoke.exe" if os.name == "nt" else "smoke")
        test.write_text(SMOKE, encoding="utf-8")
        compile_platform_variants(root)
        subprocess.run([cc, "-std=c11", "-Wall", "-Wextra", "-Werror", str(SOURCE), str(test), "-o", str(exe)],
                       check=True, cwd=ROOT)
        result = subprocess.run([str(exe)], check=True, text=True, capture_output=True)
        print(result.stdout.strip())


if __name__ == "__main__":
    main()
