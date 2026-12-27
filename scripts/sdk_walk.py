"""Bombadil test adapter for two live documents and an independent Markdown history model."""
import argparse
import ctypes as c
from hashlib import sha256
import json
import sys
import time

from sdk_build import SDK, LIBRARY, check


class Slice(c.Structure):
    _pack_ = 1
    _fields_ = [("data", c.c_void_p), ("len", c.c_int64)]


def send(kind, **data):
    print(json.dumps(dict(type=kind, **data)), flush=True)


class Library:
    def __init__(self, root=SDK):
        self.lib = c.CDLL(str(root / LIBRARY))
        self.lib.k_init.argtypes = [c.c_int, c.c_void_p]
        self.lib.k_init.restype = self.lib.k_exit.restype = None
        self.lib.k_init(0, None)
        for name, args in json.loads((root / "sdk.json").read_bytes())["abi"].items():
            fn = getattr(self.lib, name)
            fn.argtypes = [c.c_int64 if a == "i64" else Slice for a in args]
            fn.restype = c.c_int64
        self.runtime = self.call("runtime_create")
        check(self.runtime > 0, "runtime creation")

    def call(self, name, *args):
        refs = []
        for arg in args:
            if isinstance(arg, bytes):
                refs.append(Slice(c.cast(c.c_char_p(arg), c.c_void_p), len(arg)))
            else:
                refs.append(arg)
        return getattr(self.lib, "ko_v1_" + name)(*refs)

    def read(self, name, *args):
        length = self.call(name, *args, Slice(None, 0))
        check(0 < length <= 1048576, f"{name} length {length}")
        out = c.create_string_buffer(length)
        check(self.call(name, *args, Slice(c.addressof(out), length)) == length, "changed length")
        return out.raw


def finish_job(lib, request):
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        status = lib.call("task_poll", request)
        if status != -11:
            return status
        time.sleep(.001)
    raise TimeoutError(f"SDK task {request} failed to complete")


class Document:
    def __init__(self, lib, seed):
        self.lib = lib
        self.id = lib.call("session_open", lib.runtime, b"md", seed, 0)
        check(self.id > 0, "open")
        self.version = b"initial"
        check(lib.call("storage_bind", self.id, self.version) == 0, "storage binding")
        self.rev = self.saved = self.cursor = self.pending = 0
        self.history = [(0, seed)]
        self.approved = self.readonly = False
        self.proposed = b""

    def publish(self, text):
        self.rev += 1
        self.history = self.history[max(0, self.cursor - 31):self.cursor + 1] + [(self.rev, text)]
        self.cursor = len(self.history) - 1
        self.invalidate()

    def invalidate(self):
        self.pending = 0
        self.approved = False
        self.proposed = b""

    def observe(self):
        check(self.lib.read("storage_version", self.id) == self.version, "external version mismatch")
        state = json.loads(self.lib.read("session_snapshot", self.id))
        actual = self.lib.read("session_export", self.id, self.rev)
        identity, expected = self.history[self.cursor]
        check(actual == expected, f"Document bytes diverged at revision {self.rev}")
        check(state == dict(kind="md", session=self.id, revision=self.rev, dirty=identity != self.saved,
                            readOnly=self.readonly, proposal=self.pending), f"State diverged {state}")
        return dict(revision=self.rev, dirty=state["dirty"], pending=bool(self.pending), approved=self.approved,
                    readonly=self.readonly, digest=sha256(actual).hexdigest())

    def step(self, action, other):
        name, value = action["op"], action["value"]
        text = f"值{value}"
        command = json.dumps(dict(action="type_text", text=text), ensure_ascii=False).encode()
        batch = b"[" + command + b"]"
        _, data = self.history[self.cursor]
        candidate = data + text.encode() + b"\n"
        call = self.lib.call
        doc, rev = self.id, self.rev
        denied = -4 if self.readonly else 0
        if name == "append":
            actual = call("session_execute", doc, rev, command)
            expected = denied or rev + 1
            if not denied:
                self.publish(candidate)
        elif name in ("asyncBatch", "asyncCancel"):
            request = call("task_start", doc, rev, b"batch", batch)
            actual = request
            expected = denied or (-16 if name == "asyncCancel" else rev + 1)
            if not denied:
                check(request > 0 and call("task_release", request) == -11, "job lifecycle")
                if name == "asyncCancel":
                    check(call("task_cancel", request) == 0, "cancel request")
                actual = finish_job(self.lib, request)
                check(call("task_poll", request) == actual, "double poll")
                if not actual:
                    actual = json.loads(self.lib.read("task_result", request))["revision"]
                    self.publish(candidate)
                check(call("task_release", request) == 0, "job release")
        elif name == "invalidBatch":
            actual = call("session_apply_batch", doc, rev, batch[:-1] + b',{"action":"save"}]')
            expected = denied or -8
        elif name == "stale":
            actual = call("session_execute", doc, rev - 1, command)
            expected = denied or -5
        elif name in ("save", "saveConflict"):
            ticket = call("storage_begin", doc, rev, self.version)
            actual = ticket
            expected = denied or (-17 if name == "saveConflict" else 0)
            if not denied:
                check(ticket > 0 and self.lib.read("storage_export", doc, ticket) == data, "save content")
                version = f"v{ticket}".encode() if not expected else b""
                actual = call("storage_finish", doc, ticket, expected, version)
                if not expected:
                    self.version = version
                    self.saved = self.history[self.cursor][0]
        elif name in ("undo", "redo"):
            pos = self.cursor + (1 if name == "redo" else -1)
            expected = denied or (rev + 1 if 0 <= pos < len(self.history) else -9)
            actual = call("session_" + name, doc, rev)
            if expected > 0:
                self.cursor, self.rev = pos, rev + 1
                self.invalidate()
        elif name == "permission":
            self.readonly = not self.readonly
            actual, expected = call("session_readonly", doc, int(self.readonly)), 0
            self.invalidate()
        elif name == "propose":
            actual = call("ai_propose", doc, rev, b"agent", batch, 3600000)
            expected = denied or (-11 if self.pending else 1)
            if expected == 1:
                check(actual > 0, "proposal rejected")
                self.pending, self.proposed = actual, candidate
                check(self.lib.read("ai_preview_bytes", doc, actual) == candidate, "preview mismatch")
                actual = 1
        elif name in ("approve", "reject"):
            actual = call("ai_decide", doc, self.pending, int(name == "approve"))
            expected = denied or (-5 if not self.pending else -11 if self.approved and name == "approve" else 0)
            if not expected:
                if name == "approve":
                    self.approved = True
                else:
                    self.invalidate()
        elif name == "apply":
            actual = call("ai_apply", doc, self.pending)
            expected = denied or (-5 if not self.pending else rev + 1 if self.approved else -12)
            if expected > 0:
                self.publish(self.proposed)
        elif name == "foreign":
            actual, expected = call("ai_apply", doc, other.pending), denied or -5
        elif name == "reopen":
            dirty = self.history[self.cursor][0] != self.saved
            actual, expected = call("session_close", doc, 0), -6 if dirty else 0
            if not dirty and not actual:
                self.__init__(self.lib, data)
                check(doc != self.id and call("session_revision", doc) == -1, "retired handle")
        else:
            raise ValueError(name)
        check(actual == expected, f"{name} expected {expected}, observed {actual}")
        return actual


def serve(limit, negative):
    send("initialized", name="koffice-sdk", protocol=0, stall_timeout_ms=60000)
    lib = Library()
    try:
        docs = [Document(lib, b"# A\n"), Document(lib, b"# B\n")]
        state = dict(step=0, limit=limit, docs=[d.observe() for d in docs], last=None, rc=0, failure=None)
        send("state", state=state)
        for line in sys.stdin:
            message = json.loads(line)
            if message["type"] == "terminate":
                return
            check(message["type"] == "apply_action", "unexpected RPC")
            action = message["action"]["Session"]
            index = action["doc"]
            state.update(step=state["step"] + 1, last=action)
            try:
                state["rc"] = docs[index].step(action, docs[1 - index])
                state["docs"] = [d.observe() for d in docs]
                if negative:
                    state["docs"][1 - index]["revision"] += 1
            except Exception as exc:
                state["failure"] = str(exc)[:320]
            send("state", state=state)
        raise EOFError("Disconnected")
    finally:
        lib.lib.k_exit()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("steps", type=int)
    parser.add_argument("--negative", action="store_true")
    args = parser.parse_args()
    serve(args.steps, args.negative)
