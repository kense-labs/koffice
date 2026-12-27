"""Compare selected emoji runs in the real desktop formula bar and grid."""
import argparse
from io import BytesIO
from pathlib import Path
from tempfile import TemporaryDirectory

from PIL import Image

from toolchain import aster_office_baseline
from test_sheet_alignment import SAVE, run, seed, write
from test_sheet_cell_input import get, key, select, type_fragments


def selection(image, box, scale):
    region = image.crop(tuple(v * scale for v in box))
    points = [(x, y) for y in range(region.height) for x in range(region.width)
              if region.getpixel((x, y)) == (23, 100, 188)]
    assert points, "missing selection"
    xs, ys = zip(*points)
    return region.crop((min(xs), min(ys), max(xs) + 1, max(ys) + 1))


def check(app, root):
    sheet = root / "文字.xlsx"
    write(sheet, seed(app, sheet))
    original = sheet.read_bytes()
    for scale in (1, 2):
        def capture(cluster):
            events = [select(), dict(action="input", type="click", x=350, y=125),
                      key("a", 1), *type_fragments("A" + cluster + "B"),
                      key("ArrowLeft"), key("ArrowLeft", 4)]
            state, png = run(app, sheet, events, dpr=scale)
            assert state["undoDepth"] == 0 and sheet.read_bytes() == original
            image = Image.open(BytesIO(png)).convert("RGB")
            return (selection(image, (131, 112, 240, 144), scale),
                    selection(image, (100, 170, 320, 232), scale))

        joined = capture("👩‍💻")
        separate = capture("💻")
        person = capture("👩")
        for ink, other, first, width in zip(joined, separate, person, (15, 18)):
            assert ink.width == other.width == width * scale, (ink.size, other.size, scale)
            assert ink.tobytes() not in (other.tobytes(), first.tobytes()), "ligature lost a component"
            assert len(ink.getcolors(maxcolors=256)) > 8, "blank or missing outlines"

    bar = dict(action="input", type="click", x=350, y=125)
    text = "A👩‍💻B"
    saved, _ = run(app, sheet, [select(), bar, key("a", 1), *type_fragments(text), key("Enter"), SAVE])
    assert saved["undoDepth"] == 1 and not saved["dirty"]
    for reader in (app, aster_office_baseline()):
        assert get(reader, sheet, "B1")["text"] == text
    state, png = run(app, sheet, [select(), bar, key("End"), key("ArrowLeft"), key("ArrowLeft", 4)], dpr=2)
    assert state["undoDepth"] == 0 and not state["dirty"]
    reopened = Image.open(BytesIO(png)).convert("RGB")
    for previous, box in zip(joined, ((131, 112, 240, 144), (100, 170, 320, 232))):
        actual = selection(reopened, box, 2)
        assert actual.size == previous.size and actual.tobytes() == previous.tobytes()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True, type=Path)
    with TemporaryDirectory(prefix="emoji-sheet-") as temp:
        check(parser.parse_args().app, Path(temp))
    print("OK: formula bar and cell glyphs at 1x and 2x")
