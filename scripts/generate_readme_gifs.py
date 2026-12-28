"""Generate README operation GIFs from real KOffice scripted desktop captures."""
from pathlib import Path
from tempfile import TemporaryDirectory
import json
import shutil
import subprocess

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "target/bin/koffice"
OUTPUT = ROOT / "docs/screenshots"
CASES = {
    "koffice-word-edit.gif": (
        "verification/fixtures/docx/doc_01.docx",
        [
            [],
            [{"action": "input", "type": "ime_commit", "text": "真实操作 GIF"}],
            [{"action": "add_comment", "paragraph": 1, "text": "README 场景验证"}],
        ],
    ),
    "koffice-spreadsheet-edit.gif": (
        "verification/fixtures/xlsx/sheet_01.xlsx",
        [
            [],
            [{"action": "set_cell", "row": 1, "col": 1, "number": "42"}],
            [{"action": "set_cell", "row": 2, "col": 1, "formula": "SUM(B2:B3)"}],
        ],
    ),
    "koffice-markdown-edit.gif": (
        "verification/fixtures/md/note_01.md",
        [
            [],
            [{"action": "ime_commit", "text": "\n\n真实操作 GIF"}],
            [{"action": "ime_commit", "text": "\n\nMarkdown 回放通过"}],
        ],
    ),
    "koffice-presentation-edit.gif": (
        "verification/fixtures/pptx/deck_01.pptx",
        [
            [],
            [{"action": "add_slide", "text": "新建验证页"}],
            [{"action": "add_slide", "text": "第二个验证页"}],
        ],
    ),
}


def generate_case(name: str, fixture: str, states: list[list[dict]]) -> None:
    with TemporaryDirectory(prefix="koffice-readme-gif-") as temporary_dir:
        work = Path(temporary_dir)
        document = work / Path(fixture).name
        shutil.copy2(ROOT / fixture, document)
        frames = []
        for index, actions in enumerate(states):
            command = [str(APP), "--open", str(document)]
            if actions:
                script = work / f"step-{index}.json"
                script.write_text(json.dumps(actions, ensure_ascii=False))
                command += ["--script", str(script)]
            capture = work / f"frame-{index}.png"
            command += [
                "--headless-capture", str(capture),
                "--width", "900", "--height", "800", "--dpr", "1",
            ]
            subprocess.run(command, cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
            with Image.open(capture) as image:
                frames.append(image.convert("RGB").copy())
        frames[0].save(
            OUTPUT / name,
            save_all=True,
            append_images=frames[1:],
            duration=[900, 1100, 1800],
            loop=0,
            optimize=True,
        )


def main() -> None:
    if not APP.is_file():
        raise SystemExit(f"missing KOffice binary: {APP}")
    OUTPUT.mkdir(parents=True, exist_ok=True)
    for name, (fixture, states) in CASES.items():
        generate_case(name, fixture, states)
        print(f"generated {OUTPUT / name}")


if __name__ == "__main__":
    main()
