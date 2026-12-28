"""Observe storage events from two live KOffice SDK spreadsheet sessions."""
import json
from pathlib import Path
import sys

from sdk_walk import Library, Slice
from sdk_build import check


def count_attempts(events, active, ticket):
    saves = [e for e in events if e["type"].startswith("Save")]
    check([e["type"] for e in saves] == ["SaveStarted", "Saved"]
          and all(e["session"] == active and e["request"] == ticket
                  and e["revision"] == 0 and e["status"] == 0 for e in saves),
          "Unexpected storage lifecycle or destination")
    return sum(e["type"] == "SaveStarted" for e in events)


def exercise(lib, text):
    call, read = lib.call, lib.read
    a, b = Path("A.xlsx"), Path("B.xlsx")
    original = a.read_bytes()
    check(original == b.read_bytes(), "Spreadsheet inputs differ")
    first, second = [call("session_open", lib.runtime, b"xlsx", p.read_bytes(), 0) for p in (a, b)]
    check(first > 0 and second > 0 and first != second, "Spreadsheet sessions")
    for doc in (first, second):
        check(call("storage_bind", doc, b"v0") == 0, "Spreadsheet storage binding")
    edit = dict(action="set_cell", row=0, col=0, sheet=0, text=text)
    check(call("session_execute", first, 0, json.dumps(edit).encode()) == 1, "Hidden edit failed")
    ticket = call("storage_begin", second, 0, b"v0")
    check(ticket > 0, "Visible save did not start")
    b.write_bytes(read("storage_export", second, ticket))
    check(call("storage_finish", second, ticket, 0, b"v1") == 0, "Visible save acknowledgement")
    events = []
    while True:
        size = call("event_poll", lib.runtime, Slice(None, 0))
        if size == 0:
            break
        check(size > 0 and len(events) < 32, "Invalid SDK event stream")
        events.append(json.loads(read("event_poll", lib.runtime)))
    attempts = count_attempts(events, second, ticket)
    check(a.read_bytes() == b.read_bytes() == original, "Unexpected SDK file mutation")
    for doc, dirty, version in ((first, True, b"v0"), (second, False, b"v1")):
        check(json.loads(read("session_snapshot", doc))["dirty"] is dirty
              and read("storage_version", doc) == version, "Wrong storage or dirty state")
        check(call("session_close", doc, int(dirty)) == 0, "Spreadsheet close")
    check(call("runtime_destroy", lib.runtime) == 0, "Spreadsheet host session leak")
    return attempts


if __name__ == "__main__":
    sdk = Library()
    try:
        print(exercise(sdk, sys.stdin.read()))
    finally:
        sdk.lib.k_exit()
