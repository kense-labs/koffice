"""Audit application sources, bridge declarations and native binary imports."""
import re
import subprocess
import sys
from pathlib import Path

from toolchain import require_current_build, ROOT, dump_json, sha256_file

BRIDGE = "packages/kgpui/native_host.k"
NATIVE = {"packages/kgpui/c_src/kgpui_macos.m", "packages/kgpui/c_src/kgpui_stub.c"}
SYMBOLS = {"kgpui_host_" + name for name in (
    "probe_gpu", "read_clipboard", "write_clipboard", "open_window", "window_create",
    "window_is_open", "window_present", "window_poll_event", "window_close",
    "open_file_dialog", "save_file_dialog")}
BANNED = re.compile(r'coretext|directwrite|dwrite|harfbuzz|freetype|pdfium|poppler|mupdf|pdfkit|'
                    r'webkit|webview|chromium|electron|libnode|libskia|skcanvas|libreoffice|'
                    r'cairo|pango|CGPDF|CGFont|CTFont|CTLine|CTRun|CTFramesetter|NSFont|'
                    r'NSLayoutManager|CGContext(?:Draw|Show|Fill|Stroke)|NSImage|'
                    r'dlopen|dlsym|LoadLibrary|GetProcAddress', re.I)
FRAMEWORKS = {"AppKit", "CoreGraphics", "CoreFoundation", "Metal", "Foundation", "QuartzCore", "Cocoa"}
SYSTEM_LIBS = {"libSystem.B.dylib", "libobjc.A.dylib"}


def source_errors(path, text):
    errors = []
    if path.endswith(".k"):
        declarations = re.findall(r'\bextern\s+[^;]*;', text)
        if path == BRIDGE:
            actual = {m.group(1) for d in declarations if (m := re.search(r'=\s*"(\w+)";', d))}
            if actual != SYMBOLS or len(declarations) != len(SYMBOLS):
                errors.append("unexpected platform FFI")
        elif declarations:
            errors.append("FFI outside KGPUI platform bridge")
        if re.search(r'^\s*import\s+(gfx|ui|ffi|webview)(?:[.;])', text, re.M):
            errors.append("foreign UI/runtime module")
    elif path.endswith(".build"):
        if path != "packages/kgpui/kgpui.build":
            errors.append("unexpected native build descriptor")
        for line in text.splitlines():
            line = line.split("//")[0].strip()
            if line and line not in {
                'c_sources_macos = ["c_src/kgpui_macos.m"];',
                'c_flags_cc_macos = ["-fobjc-arc", "-fmodules"];',
                'c_sources_linux = ["c_src/kgpui_stub.c"];',
                'c_libs_linux = ["X11"];',
                'c_sources_windows = ["c_src/kgpui_stub.c"];',
                'main_thread_only = true;',
            }:
                errors.append(f"unreviewed build directive {line}")
    elif path not in NATIVE:
        errors.append("unexpected foreign source or library")
    else:
        for module in re.findall(r'@import\s+([\w.]+)', text):
            if module not in FRAMEWORKS:
                errors.append(f"unreviewed framework {module}")
        for header in re.findall(r'#\s*(?:include|import)\s*[<"]([^>"]+)', text):
            if header not in {"stdint.h", "stdlib.h", "string.h", "windows.h",
                              "X11/Xlib.h", "X11/Xutil.h", "X11/keysym.h"}:
                errors.append(f"unreviewed header {header}")
        if match := BANNED.search(text):
            errors.append(f"prohibited native API {match.group()}")
    return [f"{path}: {e}" for e in errors]


def inspect_binary(exe, install_id=None):
    if sys.platform != "darwin":
        raise RuntimeError("Native import audit currently requires macOS")
    libs = [line.split(" (compatibility")[0].strip() for line in
            subprocess.check_output(["otool", "-L", str(exe)], text=True).splitlines()[1:]]
    errors = []
    if install_id is not None:
        if not libs or libs[0] != install_id:
            errors.append(f"Unexpected library ID for {exe.name}")
        else:
            libs = libs[1:]
    for lib in libs:
        if lib.startswith("/System/Library/Frameworks/") and Path(lib).name in FRAMEWORKS:
            continue
        if lib in {"/usr/lib/" + name for name in SYSTEM_LIBS}:
            continue
        errors.append(f"{exe.name}: unreviewed native dependency {lib}")
    imports = subprocess.check_output(["nm", "-u", str(exe)], text=True)
    for line in imports.splitlines():
        # These two generic loader imports are present even in an empty K 0.9.2
        # executable. Explicit use in platform bridge source remains forbidden.
        if line.strip() not in {"_dlopen", "_dlsym"} and BANNED.search(line):
            errors.append(f"{exe.name}: prohibited native import {line}")
    return {"sha256": sha256_file(exe), "libraries": libs}, errors


def main():
    require_current_build()
    errors = []
    paths = {}
    for directory in ("packages", "apps"):
        for f in sorted((ROOT / directory).rglob("*")):
            if not f.is_file():
                continue
            name = f.relative_to(ROOT).as_posix()
            if f.is_symlink():
                errors.append(f"Source symlink: {name}")
                continue
            if f.suffix not in {".k", ".build"} and name not in NATIVE:
                errors.append(f"Unexpected file: {name}")
                continue
            errors.extend(source_errors(name, f.read_text("utf-8")))
            paths[name] = sha256_file(f)
    if BRIDGE not in paths or "packages/kgpui/kgpui.build" not in paths:
        errors.append("missing KGPUI bridge or build descriptor")
    binaries = {}
    for name in ("koffice", "koffice-cli", "koffice-server", "koffice-migrate"):
        binaries[name], failures = inspect_binary(ROOT / "target/bin" / name)
        errors.extend(failures)
    dump_json(ROOT / "target/verification/pure-k/report.json",
              {"gate": "pure-k", "ok": not errors, "sources": paths, "binaries": binaries, "errors": errors})
    if errors:
        raise SystemExit("\n".join(errors))
    print(f"Pure K boundary verified for {len(paths)} source files and {len(binaries)} binaries")


if __name__ == "__main__":
    main()
