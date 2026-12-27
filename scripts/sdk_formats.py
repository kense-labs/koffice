"""Bombadil driver for five concurrently open C ABI sessions with assigned review."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import re
import sys
import tempfile

from sdk_build import check
from sdk_cases import KINDS, cases, command, persisted
from sdk_walk import Library, send


OPS = ("prepare", "commit", "undo", "redo", "reopen")


class Document:
    def __init__(self, lib, kind, seeds, work):
        self.lib = lib
        self.kind = kind
        self.seeds = seeds
        self.path = work / f"edited.{kind}"
        self.cycle = 0
        self.reset()

    def reset(self):
        self.source = self.seeds[self.cycle % len(self.seeds)].read_bytes()
        self.id = self.lib.call("session_open", self.lib.runtime, self.kind.encode(), self.source, 0)
        check(self.id > 0, f"Failed to open {self.kind} seed {self.cycle}")
        self.stage = 0
        self.proposal = 0
        self.preview = b""

    def snapshot(self, revision, dirty, readonly=False):
        state = json.loads(self.lib.read("session_snapshot", self.id))
        check(state == dict(session=self.id, kind=self.kind, revision=revision, dirty=dirty,
                            readOnly=readonly, proposal=self.proposal), f"Unexpected snapshot {state}")
        return state

    def observe(self):
        revision = (0, 0, 1, 2, 3)[self.stage]
        edited = self.stage in (2, 4)
        state = self.snapshot(revision, edited)
        data = self.lib.read("session_export", self.id, revision)
        check(data == (self.preview if edited else self.source), f"{self.kind} content diverged")
        if self.stage == 1:
            check(json.loads(self.lib.read("ai_preview", self.id, self.proposal)) == self.review
                  and self.lib.read("ai_preview_bytes", self.id, self.proposal) == self.preview,
                  f"{self.kind} pending decision changed")
        return dict(kind=self.kind, stage=self.stage, cycle=self.cycle, revision=state["revision"],
                    dirty=state["dirty"], pending=bool(state["proposal"]), digest=sha256(data).hexdigest())

    def prepare(self, value):
        call, read = self.lib.call, self.lib.read
        tenant, document = f"org-{value % 2}", f"{self.kind}-{self.cycle}"
        actor, reviewer = f"agent-{value}", f"reviewer-{self.kind}"
        self.text = f"SDK-{self.kind}-{self.cycle}-{value} 审核 <&>"
        self.cmd = command(self.kind, self.text, value)
        batch = json.dumps([self.cmd], ensure_ascii=False).encode()
        check(call("session_bind_review", self.id, tenant.encode(), document.encode(), reviewer.encode()) == 0,
              "Review binding failed")
        p = self.proposal = call("ai_propose", self.id, 0, actor.encode(), batch, 3600000)
        check(p > 0, f"{self.kind} proposal rejected ({p})")
        self.review = json.loads(read("ai_preview", self.id, p))
        self.preview = read("ai_preview_bytes", self.id, p)
        expected = dict(id=p, session=self.id, baseRevision=0, approved=False, tenant=tenant, document=document,
                        reviewer=reviewer, actor=actor, operations=[self.cmd], requiredPermissions=["edit"],
                        before=json.loads(read("session_inspect", self.id)))
        digest = self.review["reviewDigest"].encode()
        check(all(self.review.get(k) == v for k, v in expected.items()) and re.fullmatch(b"[a-f0-9]{64}", digest)
              and self.preview != self.source, "Incorrect proposal preview or review binding")
        check(call("ai_decide", self.id, p, 1) == -8
              and call("ai_review_decide", self.id, p, actor.encode(), digest, 1) == -8
              and call("ai_apply", self.id, p) == -12, "Unassigned approval or apply accepted")

    def verify(self, revision):
        data = self.lib.read("session_export", self.id, revision)
        check(data == self.preview, "Export does not match reviewed bytes")
        info = json.loads(self.lib.read("session_inspect", self.id))
        check(info == self.review["after"] and info["ok"] and info["kind"] == self.kind
              and info["bytes"] == len(data), "Inspection does not match preview")
        if self.kind != "pdf":
            query = json.loads(self.lib.read("session_query", self.id, self.text.encode()))
            check(query["matches"] == 1, "Expected exactly one edited marker")
        if revision:
            self.path.write_bytes(data)
        check(self.path.read_bytes() == data, "Saved bytes differ from export")
        persisted(self.kind, self.path, self.text, self.cmd, self.source, info)

    def commit(self):
        call, p = self.lib.call, self.proposal
        reviewer, digest = self.review["reviewer"].encode(), self.review["reviewDigest"].encode()
        check(call("ai_review_decide", self.id, p, reviewer, digest, 1) == 0, "Review decision failed")
        check(json.loads(self.lib.read("ai_preview", self.id, p)) == dict(self.review, approved=True),
              "Approval changed proposal")
        check(call("ai_apply", self.id, p) == 1 and call("ai_apply", self.id, p) == -5,
              "Expected a single commit")
        self.proposal = 0
        self.verify(1)

    def close(self):
        check(self.lib.call("session_close", self.id, 0) == 0 and self.lib.call("session_revision", self.id) == -1,
              "Retired session handle remained valid")

    def reopen(self):
        self.verify(3)
        check(self.lib.call("session_acknowledge_save", self.id, 3) == 0, "Save receipt failed")
        self.snapshot(3, False)
        self.close()
        self.id = self.lib.call("session_open", self.lib.runtime, self.kind.encode(), self.path.read_bytes(), 1)
        check(self.id > 0, "Saved output could not be reopened")
        self.snapshot(0, False, readonly=True)
        self.verify(0)
        self.close()
        self.cycle += 1
        self.reset()

    def step(self, action):
        op = action["op"]
        check(op == OPS[self.stage], f"Unexpected {op} for {self.kind} at {self.stage}")
        if op == "prepare":
            self.prepare(action["value"])
        elif op == "commit":
            self.commit()
        elif op == "reopen":
            self.reopen()
            return
        else:
            rev = self.stage - 1
            check(self.lib.call("session_" + op, self.id, rev) == rev + 1, f"{op} failed")
        self.stage += 1


def run(lib, cycles, negative, work):
    corpus = cases()
    docs = [Document(lib, kind, [p for k, p, valid in corpus if valid and k == kind], work) for kind in KINDS]
    state = dict(step=0, cycles=cycles, docs=[d.observe() for d in docs], last=None, failure=None)
    send("state", state=state)
    for line in sys.stdin:
        message = json.loads(line)
        if message["type"] == "terminate":
            for doc in docs:
                check(lib.call("session_close", doc.id, 1) == 0, "Failed to release session")
            check(lib.call("runtime_destroy", lib.runtime) == 0, "Runtime still busy")
            return
        check(message["type"] == "apply_action", "Unexpected RPC")
        action = message["action"]["Format"]
        state.update(step=state["step"] + 1, last=action)
        try:
            index, value = action["doc"], action["value"]
            check(type(index) is int and 0 <= index < len(docs) and type(value) is int and 0 <= value <= 9
                  and docs[index].cycle < cycles, "Invalid format action")
            docs[index].step(action)
            observed = [d.observe() for d in docs]
            check(all(i == index or old == observed[i] for i, old in enumerate(state["docs"])),
                  "A different live document changed")
            state["docs"] = observed
            if negative and state["step"] == 1:
                observed[(index + 1) % len(docs)]["revision"] += 1
        except Exception as exc:
            state["failure"] = f"{type(exc).__name__}: {exc}"[:320]
        send("state", state=state)
    raise EOFError("Disconnected")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("cycles", type=int)
    parser.add_argument("--negative", action="store_true")
    args = parser.parse_args()
    check(args.cycles > 0, "Expected a positive cycle count")
    send("initialized", name="koffice-sdk-formats", protocol=0, stall_timeout_ms=60000)
    library = Library()
    try:
        with tempfile.TemporaryDirectory() as directory:
            run(library, args.cycles, args.negative, Path(directory))
    finally:
        library.lib.k_exit()
