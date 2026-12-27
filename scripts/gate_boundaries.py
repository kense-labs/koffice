"""Gate 1: Architecture boundaries, dependency DAG, FFI allowlist, zero forbidden runtimes."""
import os
import re
import sys
from pathlib import Path

from toolchain import ROOT, SPEC, dump_json

# Layer ordering: lower layer packages MUST NOT import higher layer packages.
LAYERS = {
    "koffice_cli": 8,
    "kcli": 7,  # CLI adapter only
    "koffice_policy": 0,
    "koffice_grapheme": 0,
    "koffice_raster": 0,
    "koffice_opc": 1,
    "koffice_xml": 1,
    "koffice_formula": 1,
    "koffice_layout": 1,
    "koffice_geometry": 1,
    "koffice_crypto": 1,
    "koffice_docx": 2,
    "koffice_xlsx": 2,
    "koffice_pptx": 2,
    "koffice_markdown": 2,
    "koffice_pdf": 2,
    "koffice_collab": 2,
    "koffice_i18n": 2,
    "kgpui": 3,
    "koffice_ui": 3,
    "koffice_surface": 4,
    "koffice_abi": 6,
    "koffice_sdk": 5,
    "koffice_session": 3,
}

# Packages forbidden from host IO/UI imports
PURE_PACKAGES = {"koffice_policy", "koffice_grapheme", "koffice_raster", "koffice_formula", "koffice_layout", "koffice_geometry", "koffice_crypto"}
FORBIDDEN_IN_PURE = {"fs", "net", "http", "os", "gfx", "ui", "kgpui"}

# Only explicitly listed packages may declare extern FFI symbols
FFI_ALLOWED_PACKAGES = {"kgpui"}

# Forbidden runtime/foreign-stack filenames inside koffice
FORBIDDEN_FILES = {"package.json", "Cargo.toml", "tsconfig.json", "vite.config.ts", "rslib.config.ts"}


def main() -> None:
    errors = []
    checked_files = 0

    # 1. Zero forbidden JS/Node/Rust runtime manifests in koffice
    for root, dirs, files in os.walk(ROOT):
        if Path(root) == ROOT:
            dirs[:] = [name for name in dirs if name not in {".git", "target", ".k-cache", ".k-state", "verification"}]
        for name in files:
            if name in FORBIDDEN_FILES:
                errors.append(f"Forbidden foreign runtime manifest: {(Path(root) / name).relative_to(ROOT)}")

    # 2. Check package layer imports and FFI allowlist
    pkg_dir = ROOT / "packages"
    for pkg in sorted(pkg_dir.iterdir()):
        if not pkg.is_dir():
            continue
        name = pkg.name
        if name not in LAYERS:
            errors.append(f"Unclassified package (missing layer rule): {name}")
            continue
        layer = LAYERS[name]
        for src in sorted(pkg.rglob("*.k")):
            checked_files += 1
            text = src.read_text("utf-8")
            imports = re.findall(r"^\s*import\s+([a-zA-Z0-9_.]+)\s*;", text, re.M)
            for imp in imports:
                if imp.startswith("."):
                    continue
                root_mod = imp.split(".")[0]
                if name in PURE_PACKAGES and root_mod in FORBIDDEN_IN_PURE:
                    errors.append(f"{src.relative_to(ROOT)}: pure package '{name}' cannot import '{imp}'")
                if root_mod in LAYERS and LAYERS[root_mod] > layer:
                    errors.append(f"{src.relative_to(ROOT)}: reverse layer import '{name}' (L{layer}) -> '{root_mod}' (L{LAYERS[root_mod]})")
            if re.search(r"\bextern\s+(fn|\")", text) and name not in FFI_ALLOWED_PACKAGES:
                errors.append(f"{src.relative_to(ROOT)}: undeclared FFI in package '{name}'")

    # 3. Verify hard OPC limit constants are not weakened
    container_k = ROOT / "packages/koffice_opc/container.k"
    if container_k.is_file():
        ctext = container_k.read_text("utf-8")
        for sym, expected in [
            ("MAX_FILE", SPEC["limits"]["opc_max_file_bytes"]),
            ("MAX_INFLATED", SPEC["limits"]["opc_max_inflated_bytes"]),
            ("MAX_PARTS", SPEC["limits"]["opc_max_parts"]),
        ]:
            m = re.search(rf"const\s+{sym}\s*:\s*i64\s*=\s*(\d+)\s*;", ctext)
            if not m or int(m.group(1)) != expected:
                errors.append(f"OPC limit mismatch for {sym} in container.k (expected {expected})")

    # 4. Verify required fonts & licenses are present
    for fn in [
        "noto-emoji-regular.ttf", "noto-emoji.LICENSE.txt",
        "noto-sans-regular.ttf", "noto-sans.LICENSE.txt",
        "noto-sans-hans-regular.otf", "noto-sans-hans.LICENSE.txt",
        "noto-naskh-arabic-regular.ttf", "noto-naskh-arabic.LICENSE.txt",
        "noto-sans-hebrew-regular.ttf", "noto-sans-hebrew.LICENSE.txt",
    ]:
        if not (ROOT / "assets/fonts" / fn).is_file():
            errors.append(f"Missing bundled font/license asset: assets/fonts/{fn}")

    report = {
        "gate": "boundaries",
        "ok": len(errors) == 0,
        "checked_k_files": checked_files,
        "errors": errors,
    }
    dump_json(ROOT / "target/verification/boundaries/report.json", report)
    if errors:
        for e in errors:
            print("BOUNDARY ERROR:", e, file=sys.stderr)
        raise SystemExit(1)
    print(f"BOUNDARIES GATE PASSED ({checked_files} K source files verified)")


if __name__ == "__main__":
    main()
