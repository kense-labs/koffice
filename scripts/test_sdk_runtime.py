"""Run the shared ABI through real worker threads and host-side conditional storage."""
import argparse
import ctypes
import json
from pathlib import Path
import sqlite3
import tempfile

from sdk_build import SDK, check
from sdk_contract import CAPABILITIES
from sdk_walk import Library, Slice, finish_job

EXPECTED = dict(contract=True, jobs=True, cancellation=True, stale=True, atomic=True,
                save_conflict=True, late_receipt=True, independent_reopen=True, formats=5)


def run(root):
    lib = Library(root)
    call, read = lib.call, lib.read
    try:
        check(json.loads(read("runtime_capabilities", lib.runtime)) == CAPABILITIES, "K capability table")
        for kind in (b"docx", b"xlsx", b"pptx", b"md", b"pdf"):
            session = call("session_create", lib.runtime, kind)
            check(session > 0, kind)
            work = call("task_start", session, 0, b"inspect", b"")
            check(work > 0 and finish_job(lib, work) == 0, f"inspect {kind}")
            check(read("task_result", work) == read("session_inspect", session), "async inspection diverged")
            check(call("task_release", work) == 0 and call("session_close", session, 1) == 0, "job leak")
        with tempfile.TemporaryDirectory() as temp:
            storage = Path(temp) / "host.sqlite"
            con = sqlite3.connect(storage, isolation_level=None)
            con.execute("create table files (id integer primary key, version integer, content blob)")
            con.execute("insert into files values (1,1,?)", (b"# Original\n",))
            doc = call("session_open", lib.runtime, b"md", b"# Original\n", 0)
            check(call("storage_bind", doc, b"1") == 0, "bind failed")
            cmd = b'{"action":"type_text","text":"accepted"}'
            batch = b"[" + cmd + b"," + cmd + b"]"
            requests = [call("task_start", doc, 0, b"batch", batch) for _ in range(4)]
            check(min(requests) > 0 and len(set(requests)) == 4 and
                  call("task_start", doc, 0, b"inspect", b"") == -7, "task limit")
            a, b, c, d = requests
            check(call("task_cancel", b) == 0 and call("task_release", b) == -11, "cancel")
            check(finish_job(lib, b) == -16 and call("session_revision", doc) == 0, "cancel published")
            check(finish_job(lib, c) == 0 and call("task_poll", c) == 0 and
                  json.loads(read("task_result", c)) == {"revision": 1}, "exactly one batch revision")
            check(finish_job(lib, a) == finish_job(lib, d) == -5, "stale publication")
            for req in requests:
                check(call("task_release", req) == 0 and call("task_poll", req) == -1, "retired request")
            events = {}
            while call("event_poll", lib.runtime, Slice(None, 0)):
                e = json.loads(read("event_poll", lib.runtime))
                if e["type"] in ("TaskCompleted", "TaskCancelled", "TaskFailed") and e["session"] == doc:
                    check(e["request"] not in events, "duplicate completion")
                    events[e["request"]] = e["status"]
            check(events == {a: -5, b: -16, c: 0, d: -5}, "event identities")
            ticket = call("storage_begin", doc, 1, b"1")
            sentinel = ctypes.create_string_buffer(b"!")
            check(ticket > 0 and call("storage_export", doc, ticket, Slice(ctypes.addressof(sentinel), 1)) > 1
                  and sentinel.value == b"!" and call("storage_finish", doc, ticket, 0, b"2") == -10,
                  "short copy falsely acknowledged")
            data = read("storage_export", doc, ticket)
            check(data == b"# Original\naccepted\naccepted\n", "partial batch")
            check(call("session_execute", doc, 1, cmd) == 2, "concurrent local edit")
            def update(base, payload):
                return con.execute("update files set version=version+1,content=? where id=1 and version=?",
                                   (payload, base)).rowcount
            check(update(1, data) == 1 and call("storage_finish", doc, ticket, 0, b"2") == 0 and
                  json.loads(read("session_snapshot", doc))["dirty"] and read("storage_version", doc) == b"2",
                  "late success cleared newer edits")
            check(call("storage_finish", doc, ticket, 0, b"2") == -5, "duplicate receipt")
            ticket = call("storage_begin", doc, 2, b"2")
            draft = read("storage_export", doc, ticket)
            check(update(2, b"# Other writer\n") == 1 and update(2, draft) == 0, "host CAS")
            check(call("storage_finish", doc, ticket, -17, b"") == -17 and
                  call("session_close", doc, 0) == -6 and read("session_export", doc, 2) == draft and
                  call("session_acknowledge_save", doc, 2) == -17, "conflicting draft lost")
            con.close()
            con = sqlite3.connect(storage)
            check(con.execute("select version,content from files").fetchone() == (3, b"# Other writer\n"),
                  "conflict overwritten")
            con.close()
            check(call("session_close", doc, 1) == 0, "session leak")
        check(call("runtime_destroy", lib.runtime) == 0, "runtime leak")
        return EXPECTED
    finally:
        lib.lib.k_exit()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--sdk", type=Path, default=SDK)
    print(json.dumps(run(parser.parse_args().sdk.resolve())))
