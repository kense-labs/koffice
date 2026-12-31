"""Measure a fresh host process through the first visible selection change."""
import ctypes
import json
from time import perf_counter_ns
from sdk_build import SDK, check
from sdk_walk import Library, Slice


def sample():
    start = perf_counter_ns()
    lib = Library()
    call = lib.call
    try:
        check(call("runtime_fonts", lib.runtime, bytes(SDK / "assets/fonts")) == 0, "SDK fonts")
        ready = perf_counter_ns()
        doc = call("session_create", lib.runtime, b"xlsx")
        view = call("editor_create", doc, 0)
        check(min(doc, view) > 0 and call("editor_attach", view, 640, 400) == 0, "open XLSX")
        frames = [ctypes.create_string_buffer(640 * 400 * 4) for _ in range(2)]

        def render(buffer):
            check(call("editor_render", view, Slice(ctypes.addressof(buffer), len(buffer))) == len(buffer),
                  "incomplete frame")

        render(frames[0])
        interactive = perf_counter_ns()
        check(call("editor_pointer", view, doc, 0, 348, 217, 0) == 0, "select D3")
        render(frames[1])
        end = perf_counter_ns()
        check(frames[0].raw != frames[1].raw and
              json.loads(lib.read("editor_selection", view))["address"] == "D3", "stale frame")
        check(call("editor_detach", view) == call("editor_destroy", view) == 0 and
              call("session_close", doc, 1) == 0 and call("runtime_destroy", lib.runtime) == 0, "resource leak")
        return dict(init=(ready-start)/1e6, interactive=(interactive-start)/1e6, input=(end-interactive)/1e6)
    finally:
        lib.lib.k_exit()


if __name__ == "__main__":
    print(json.dumps(sample()))
