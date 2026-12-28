"""Compare the live SDK save button with independently typeset reference labels."""
import ctypes
from functools import lru_cache
from pathlib import Path
import subprocess
import tempfile

from sdk_build import check
from sdk_walk import Slice
from toolchain import ROOT, tool_env

PROBE = ROOT / "verification/aster/pdf_status.k"
LABELS = ("Save failed", "Saved", "保存失败", "已保存", "Save")
SIZE = 63 * 20 * 4


@lru_cache(maxsize=1)
def references():
    from aster_journeys import build_probe
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "labels.rgba"
        exe = build_probe(PROBE, path.parent)
        subprocess.run([exe, path], cwd=ROOT, env=tool_env(), timeout=30, check=True)
        raw = path.read_bytes()
    check(len(raw) == SIZE * len(LABELS), "Incomplete reference labels")
    labels = {raw[i*SIZE:(i+1)*SIZE]: label for i, label in enumerate(LABELS)}
    check(len(labels) == len(LABELS), "Indistinguishable reference labels")
    return labels


def read_label(frame, width):
    check(len(frame) == width * 400 * 4, "Incomplete editor frame")
    left = 69 if width > 960 or width <= 480 else 10
    crop = b"".join(frame[4*(width*y+left):4*(width*y+left+63)] for y in range(10, 30))
    return references().get(crop)


def save_label(sdk, doc, english=True, width=1280):
    call = sdk.call
    editor = call("editor_create", doc, 0)
    check(editor > 0 and call("editor_attach", editor, width, 400) == 0, "Attach status editor")
    try:
        check(call("editor_configure", editor, 0, int(english), 0) == 0, "Configure status editor")
        length = width * 400 * 4
        buf = ctypes.create_string_buffer(length)
        check(call("editor_render", editor, Slice(ctypes.addressof(buf), length)) == length, "Render save status")
        return read_label(buf.raw, width)
    finally:
        check(call("editor_detach", editor) == 0 and call("editor_destroy", editor) == 0, "Release status editor")
