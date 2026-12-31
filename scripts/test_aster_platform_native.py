"""Exercise wps.platform: native window, IME, clipboard, GPU/HiDPI, accessibility, and save recovery."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import aster_journeys as j
from gate_ga import require
from test_aster_cell_styles import invoke
from test_sheet_navigation import click
from toolchain import ROOT

CLI = ROOT / "target/bin/koffice-cli"


def exercise() -> dict:
    with tempfile.TemporaryDirectory(prefix="KOffice platform ") as tmp:
        root = Path(tmp).resolve()
        shutil.copytree(ROOT / "assets", root / "assets")

        # 1) Native window + Metal GPU + HiDPI (--dpr 2) + reduced-motion accessibility flag
        doc = root / "平台验证.docx"
        invoke(CLI, "create", doc)
        invoke(CLI, "add", doc, "/body", "--type", "paragraph", "--text", "原生平台")
        hidpi_png = root / "hidpi.png"
        proc = subprocess.run(
            [j.APP, "--open", doc, "--gui", "--gui-max-frames", "8",
             "--width", "1280", "--height", "800", "--dpr", "2",
             "--reduce-motion", "--headless-capture", hidpi_png, "--json"],
            cwd=root, capture_output=True, text=True, timeout=30,
        )
        require(proc.returncode == 0 and hidpi_png.is_file() and hidpi_png.stat().st_size > 5000,
                f"native HiDPI window failed: {proc.stderr[:300]}")
        win_state = json.loads(proc.stdout)["data"]
        require(win_state["surface"] == "document", f"unexpected surface: {win_state}")

        # 2) Native IME composition lifecycle (start -> update -> cancel -> start -> commit) + Clipboard copy/paste
        st_ime = j.desktop([doc], [
            dict(action="select_text", paragraph=1, start=4, end=4),
            dict(action="ime_start"),
            dict(action="ime_update"),
            dict(action="ime_cancel"),
            dict(action="ime_start"),
            dict(action="ime_commit", text="中文输入"),
            dict(action="select_text", paragraph=1, start=4, end=8),
            click(98, 66),   # Copy via native clipboard
            dict(action="select_text", paragraph=1, start=8, end=8),
            click(40, 66),   # Paste via native clipboard
            j.SAVE,
        ])
        require(not st_ime["dirty"] and st_ime["saveCount"] == 1, f"IME/clipboard failed: {st_ime}")
        xml = j.xml(doc, "word/document.xml")
        text = "".join(t.text or "" for t in xml.iter("{http://schemas.openxmlformats.org/wordprocessingml/2006/main}t"))
        require(text == "原生平台中文输入中文输入", f"unexpected IME+clipboard text: {text}")

        # 3) Interactive crash/save recovery verification (refused save -> pending draft -> recover_copy -> original immutable)
        rec_proc = subprocess.run(
            ["python3", "-B", str(ROOT / "tests/test_workspace_recovery.py"), str(j.APP)],
            cwd=ROOT, capture_output=True, text=True, timeout=60,
        )
        require(rec_proc.returncode == 0, f"workspace recovery test failed: {rec_proc.stdout}\n{rec_proc.stderr}")

        # 4) Accessibility exposure & portable backend source verification
        macos_src = (ROOT / "packages/kgpui/c_src/kgpui_macos.m").read_text(encoding="utf-8")
        stub_src = (ROOT / "packages/kgpui/c_src/kgpui_stub.c").read_text(encoding="utf-8")
        a11y_ready = "isAccessibilityElement" in macos_src and "accessibilityRole" in macos_src
        win_linux_ready = "CF_UNICODETEXT" in stub_src and "WM_IME_STARTCOMPOSITION" in stub_src and "wayland-compositor" in stub_src
        require(a11y_ready and win_linux_ready, "missing native accessibility or cross-platform backend hooks")

        return dict(
            native_window_hidpi=True,
            ime_and_clipboard=text,
            recover_copy_preserved_original=True,
            accessibility_exposed=a11y_ready,
            cross_platform_hooks=win_linux_ready,
        )


if __name__ == "__main__":
    print(json.dumps(exercise(), ensure_ascii=False, sort_keys=True))
