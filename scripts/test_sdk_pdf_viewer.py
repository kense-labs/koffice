"""Verify PDF controls and read-only transitions against the actual SDK shared library."""
import argparse
import ctypes
import json
from pathlib import Path

from sdk_build import SDK, check
from sdk_walk import Library, Slice
from test_pdf_desktop import fixture, inspect

READ_ONLY = -4


def run(root):
    sdk = Library(root)
    call, read = sdk.call, sdk.read
    data = fixture()
    rotate = b'{"action":"rotate_pdf","page":0,"delta":90}'

    def render(editor, width):
        length = width * 400 * 4
        buf = ctypes.create_string_buffer(length)
        n = call("editor_render", editor, Slice(ctypes.addressof(buf), length))
        check(n == length, f"Unexpected frame size {n}")
        return buf.raw

    try:
        check(call("runtime_fonts", sdk.runtime, bytes(root / "assets/fonts")) == 0, "load fonts")
        doc, locked = [call("session_open", sdk.runtime, b"pdf", data, flag) for flag in (0, 1)]
        check(min(doc, locked) > 0, "open PDF sessions")
        editor, viewer, restricted = [call("editor_create", s, flag) for s, flag in
                                      ((doc, 0), (doc, 1), (locked, 0))]
        views = editor, viewer, restricted
        for handle in views:
            check(handle > 0 and call("editor_attach", handle, 640, 400) == 0, "attach PDF view")

        for width, english, tools_end in ((640, 0, 400), (1280, 1, 558)):
            for handle in views:
                check(call("editor_resize", handle, width, 400) == 0 and
                      call("editor_configure", handle, 0, english, 0) == 0, "change PDF view")
            writable = render(editor, width)
            protected = render(viewer, width)
            check(protected == render(restricted, width), "viewer and read-only frames differ")
            check(protected[40*width*4:] == writable[40*width*4:], "page or thumbnails changed")
            for y in range(39):
                start = y*width*4
                edge = start+tools_end*4
                end = start+width*4
                check(protected[start:edge] == writable[:4]*tools_end, "editing control in PDF viewer")
                check(protected[edge:end] == writable[edge:end], "search or navigation changed")
            check(protected != writable, "writable PDF controls missing")
            check(call("session_readonly", doc, 1) == 0 and render(editor, width) == protected,
                  "permission change did not update existing view")
            check(call("editor_dispatch", editor, doc, 0, rotate) == READ_ONLY, "locked editor wrote")
            check(call("session_readonly", doc, 0) == 0 and render(editor, width) == writable
                  and render(viewer, width) == protected, "restored access changed viewer rights")

        check(call("editor_dispatch", viewer, doc, 0, rotate) == READ_ONLY and
              call("editor_dispatch", restricted, locked, 0, rotate) == READ_ONLY, "viewer accepted edit")
        check(read("session_export", locked, 0) == data and
              call("session_acknowledge_save", locked, 0) == READ_ONLY, "read-only export contract")
        check(call("editor_dispatch", editor, doc, 0, rotate) == 1, "restored editor rejected rotation")
        pages = inspect(read("session_export", doc, 1))
        check(pages == [(420, 90, ["Page 1"]), (421, 90, ["Page 2"]), (422, 180, ["Page 3"])],
              "rotation changed content or annotation ownership")
        for handle in views:
            check(call("editor_detach", handle) == 0 and call("editor_destroy", handle) == 0, "detach PDF view")
        for handle in (doc, locked):
            check(call("session_close", handle, 1) == 0, "close PDF session")
    finally:
        status = call("runtime_destroy", sdk.runtime)
        sdk.lib.k_exit()
    check(status == 0, "destroy SDK runtime")
    return dict(ok=True, widths=[640, 1280], viewer=True, readonly=True, writableRestored=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sdk", type=Path, default=SDK)
    print(json.dumps(run(parser.parse_args().sdk.resolve())))
