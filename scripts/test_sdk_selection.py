"""Exercise real XLSX pointer input through the installed C ABI."""
import argparse
import ctypes as c
import json
from pathlib import Path

from sdk_build import SDK, check
from sdk_walk import Library, Slice

EXPECTED = dict(xlsx=True, range=True, geometry=True, isolated=True, stale=True,
                events=True, readonly=True, clipped=True)


def run(root):
    lib = Library(root)
    call, read = lib.call, lib.read

    def selection(view):
        return json.loads(read("editor_selection", view))

    def events():
        result = []
        while call("event_poll", lib.runtime, Slice(None, 0)):
            result.append(json.loads(read("event_poll", lib.runtime)))
        return result

    try:
        check(call("runtime_fonts", lib.runtime, bytes(root / "assets/fonts")) == 0, "load SDK fonts")
        doc = call("session_create", lib.runtime, b"xlsx")
        other = call("session_create", lib.runtime, b"xlsx")
        edit, view = [call("editor_create", doc, mode) for mode in (0, 1)]
        check(min(doc, other, edit, view) > 0 and call("editor_attach", edit, 640, 400) == 0
              and call("editor_attach", view, 640, 400) == 0, "attach two editors")
        snapshot = read("session_snapshot", doc)
        baseline = read("editor_render", edit)
        check(baseline == read("editor_render", view), "initial frames differ")
        events()
        check(call("editor_pointer", edit, doc, 0, 348, 217, 0) == 0, "select D3")
        selected = selection(edit)
        check(selected["editor"] == edit and selected["session"] == doc and selected["address"] == "D3"
              and selected["sheet"] == 0 and (selected["x"], selected["y"]) == (333, 215), "D3 geometry")
        single = read("editor_render", edit)
        check(single != baseline and call("editor_pointer", edit, doc, 0, 155, 202, 1) == 0, "extend to B2")
        multi = read("editor_render", edit)
        check(multi != single and (selection(edit)["rangeRow"], selection(edit)["rangeCol"]) == (1, 1)
              and selection(edit)["address"] == "D3", "range anchor or rendering")
        check(view != edit and selection(view)["address"] == "A1" and read("editor_render", view) == baseline,
              "view selection leaked")
        check(call("editor_pointer", edit, doc, 0, 155, 202, 1) == 0, "repeat hit")
        observed = events()
        check(len(observed) == 2 and all(
              e["type"] == "SelectionChanged" and (e["session"], e["editor"], e["revision"]) == (doc, edit, 0)
              and (e["sheet"], e["row"], e["col"]) == (0, 2, 3) for e in observed)
              and [(e["rangeRow"], e["rangeCol"]) for e in observed] == [(2, 3), (1, 1)],
              "wrong selection event payload")
        check(call("editor_configure", view, 0, 1, 1) == 0 and
              call("editor_pointer", view, doc, 0, 348, 142, 0) == 0 and selection(view)["address"] == "D3",
              "collapsed ribbon or viewer hit")
        for x, y in ((348, 142), (41, 165), (42, 164), (640, 215), (63, 370)):
            check(call("editor_pointer", edit, doc, 0, x, y, 0) == -2, "outside grid accepted")
        check(read("editor_render", edit) == multi and read("session_snapshot", doc) == snapshot,
              "rejected input changed view or document")
        # The sheet-tab strip occupies the final 24px below the grid. Derive
        # the usable bottom from the current geometry rather than clicking
        # inside that strip on compact SDK hosts.
        grid_bottom = selection(edit)["gridBottom"] - 24
        check(call("editor_pointer", edit, doc, 0, 639, grid_bottom - 1, 0) == 0, "partial cell")
        clipped = selection(edit)
        check((clipped["address"], clipped["width"], clipped["height"]) == ("G8", 16, 25), "viewport clipping")
        guard = c.create_string_buffer(b"protected")
        n = call("editor_selection", edit, Slice(c.addressof(guard), 8))
        check(n == len(read("editor_selection", edit)) and guard.value == b"protected", "short buffer modified")
        check(call("editor_resize", edit, 1700, 600) == 0 and
              call("editor_pointer", edit, doc, 0, 1230, selection(edit)["gridY"] - 1, 0) == -2,
              "outside grid accepted")
        payload = b'{"action":"set_number","row":0,"col":12,"number":"47"}'
        check(call("editor_dispatch", view, doc, 0, payload) == -4 and
              call("editor_dispatch", edit, doc, 0, payload) == 1, "viewer write or editor failure")
        events()
        check(call("editor_pointer", edit, doc, 0, 1230, 180, 0) == -5 and not events(), "accepted stale revision")
        check(call("editor_pointer", edit, doc, 1, 1230, 180, 0) == 0
              and selection(edit)["address"] == "M1", "used range failed to grow")
        check(call("editor_set_session", edit, other) == 0 and
              call("editor_pointer", edit, doc, 1, 350, 215, 0) == -5 and selection(edit)["address"] == "A1",
              "queued pointer crossed session switch")
        for editor in (edit, view):
            check(call("editor_detach", editor) == 0 and
                  call("editor_selection", editor, Slice(None, 0)) == -1 and
                  call("editor_destroy", editor) == 0, "detached editor lifecycle")
        check(all(call("session_close", session, 1) == 0 for session in (doc, other)), "close workbook")
    finally:
        status = call("runtime_destroy", lib.runtime)
        lib.lib.k_exit()
    check(status == 0, "leaked runtime")
    return EXPECTED.copy()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--sdk", type=Path, default=SDK)
    print(json.dumps(run(parser.parse_args().sdk.resolve())))
