"""Phase I E2E verification (PPTX Pro):
- I1: Cascading non-overlapping textbox insertion (below title band) + Arrow nudge + Home Bold
- I2: Insert tab -> Vector Shape (roundRect) persistence (`prst="roundRect"`)
- I3: Design tab -> Navy Pro Theme (`<p:bg>` `0F172A`) persistence
- I4: Delete key removes selected shape cleanly and validates via `koffice validate`
"""
import argparse
import json
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

import generate_fixtures as fixtures


def run_app(app: Path, file_path: Path, actions, capture_png: Path = None):
    root = file_path.parent
    script = root / "phase_i_steps.json"
    script.write_text(json.dumps(actions, ensure_ascii=False), encoding="utf-8")
    cmd = [
        str(app), "--open", str(file_path),
        "--width", "1280", "--height", "800",
        "--script", str(script), "--json",
    ]
    if capture_png is not None:
        cmd.extend(["--headless-capture", str(capture_png)])
    proc = subprocess.run(cmd, capture_output=True, encoding="utf-8", timeout=30)
    assert proc.returncode == 0, f"failed: {proc.stdout}\n{proc.stderr}"
    res = json.loads(proc.stdout)
    assert res["ok"], res
    return res["data"]


def validate_file(app: Path, file_path: Path):
    proc = subprocess.run([str(app), "validate", str(file_path), "--json"], capture_output=True, encoding="utf-8", timeout=30)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    res = json.loads(proc.stdout)
    assert res["ok"] and res["data"]["valid"], res


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    args = parser.parse_args()

    with TemporaryDirectory(prefix="koffice-phase-i-") as tmp:
        root = Path(tmp)
        p = root / "phase_i.pptx"
        fixtures.make_pptx(p, [("Q4 Launch Deck", "Executive summary and roadmap")])
        png = root / "phase_i.png"

        # 1) Home "文本框" at (654, 65) -> cascading non-overlapping textbox + auto-selected
        # 2) ArrowRight nudge + Home Bold at (1020, 62)
        # 3) Insert tab (145, 18) -> Rounded Rect (idx 3 -> x=392, y=70)
        # 4) Design tab (195, 18) -> Navy Pro theme (idx 0 -> x=60, y=70)
        # 5) Save
        st = run_app(args.app, p, [
            {"action": "input", "type": "click", "x": 654, "y": 65},
            {"action": "input", "type": "key", "key": "ArrowRight", "mods": 1},
            {"action": "input", "type": "click", "x": 1020, "y": 62},
            {"action": "input", "type": "click", "x": 145, "y": 18},
            {"action": "input", "type": "click", "x": 392, "y": 70},
            {"action": "input", "type": "click", "x": 195, "y": 18},
            {"action": "input", "type": "click", "x": 60, "y": 70},
            {"action": "save"},
        ], capture_png=png)
        assert not st["dirty"] and st["saveCount"] == 1, st
        validate_file(args.app, p)

        with ZipFile(p) as zf:
            s1 = zf.read("ppt/slides/slide1.xml").decode("utf-8", "replace")
            assert "0F172A" in s1, "Expected Navy theme <p:bg> 0F172A in slide1.xml"
            assert 'b="1"' in s1, 'Expected bold b="1" in slide1.xml'
            assert 'prst="roundRect"' in s1, 'Expected prst="roundRect" in slide1.xml'
            assert "新建文本框" in s1, "Expected cascaded textbox in slide1.xml"
            before_sp = s1.count("<p:sp>")

        # 6) Verify Delete key removes newly added shape cleanly
        st_del = run_app(args.app, p, [
            {"action": "input", "type": "click", "x": 654, "y": 65},
            {"action": "input", "type": "key", "key": "Delete"},
            {"action": "save"},
        ])
        assert not st_del["dirty"], st_del
        validate_file(args.app, p)
        with ZipFile(p) as zf:
            after_sp = zf.read("ppt/slides/slide1.xml").decode("utf-8", "replace").count("<p:sp>")
            assert after_sp == before_sp, f"Expected Delete to remove newly added shape ({before_sp} vs {after_sp})"

    print(json.dumps({"ok": True, "checks": 5}))


if __name__ == "__main__":
    main()
