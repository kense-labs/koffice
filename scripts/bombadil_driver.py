"""Bombadil external driver v0. Only newline-delimited RPC goes to stdout."""
from contextlib import ExitStack, redirect_stdout
import argparse
import json
from pathlib import Path
import sys
import tempfile

from bombadil_editors import Editors, SURFACES
from bombadil_files import Files
from bombadil_native import Native
from bombadil_protocol import Protocol
from bombadil_rooms import Rooms
from bombadil_sdk import Sdk
from bombadil_review import AssignedReview
from gate_e2e import exercise_same_format, FIXTURES
from toolchain import ROOT


class Tabs:
    def __init__(self, work):
        self.work = work
        self.fixtures = json.loads(FIXTURES.read_text(encoding="utf-8"))

    def actions(self):
        return ["tabs." + key for key in SURFACES]

    def step(self, name, value):
        ext = name.split(".")[1]
        files = [item for item in self.fixtures[ext] if item["valid"]]
        pair = [files[value], files[(value + 1) % len(files)]]
        with tempfile.TemporaryDirectory(dir=self.work) as directory:
            return exercise_same_format(ROOT / "target/bin/koffice", pair, ext, Path(directory))


def send(kind, **body):
    print(json.dumps(dict(type=kind, **body), allow_nan=False), file=sys.__stdout__, flush=True)


def serve(args, work, stack):
    send("initialized", name="koffice", protocol=0, stall_timeout_ms=120000)
    suites = [Editors(work)]
    if not args.negative:
        suites += [Tabs(work), Files(work), Sdk(work)]
        if args.native:
            suites.append(Native(work, args.native))
        for cls in (Protocol, Rooms, AssignedReview):
            suite = cls(work)
            stack.callback(suite.close)
            suites.append(suite)
    handlers = {name: suite for suite in suites for name in suite.actions()}
    catalog = json.loads((ROOT / "verification/bombadil/actions.json").read_text())
    if args.headless:
        del catalog["native"]
    names = ["docx.append"] if args.negative else sorted(n for group in catalog.values() for n in group)
    if not args.negative and (names != sorted(handlers) or len(names) != sum(len(s.actions()) for s in suites)):
        raise ValueError("Registered actions differ from the required coverage catalog")

    # Bombadil picks the action and its data. The executable driver never
    # manufactures a walk, guesses missing steps or silently skips a command.
    state = dict(counts=dict.fromkeys(names, 0), rounds=args.rounds, steps=0,
                 last=None, observed={}, failure=None)
    send("state", state=state)
    for line in sys.stdin:
        message = json.loads(line)
        if message["type"] == "terminate":
            return
        if message["type"] != "apply_action":
            raise ValueError("Expected apply_action")
        action = message["action"]["Office"]
        name, value = action["name"], action["value"]
        if name not in state["counts"] or type(value) is not int or not 0 <= value <= 9:
            raise ValueError("Invalid action or input")
        state.update(last=action, steps=state["steps"] + 1, observed={})
        try:
            result = handlers[name].step(name, value)
            if args.negative:
                # Mutation control: the real save succeeded. A fresh process
                # claiming to be dirty must be caught by the TS specification.
                result["reopen_dirty"] = True
            state["observed"] = result
            state["counts"][name] += 1
        except Exception as error:
            # A product/oracle failure belongs to the trace as a counterexample.
            state["failure"] = f"{type(error).__name__}: {error}"[:800]
        send("state", state=state)
    raise EOFError("Bombadil disconnected before terminate")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--native", type=Path)
    mode.add_argument("--headless", type=Path, help="working directory for non-window diagnostics")
    parser.add_argument("--rounds", type=int, required=True)
    parser.add_argument("--negative", action="store_true")
    options = parser.parse_args()
    try:
        with redirect_stdout(sys.stderr), ExitStack() as resources:
            root = resources.enter_context(tempfile.TemporaryDirectory(prefix="koffice-", dir=options.headless or options.native.parent.parent))
            serve(options, Path(root), resources)
    except Exception as error:
        send("error", message=f"{type(error).__name__}: {error}"[:800])
        raise
