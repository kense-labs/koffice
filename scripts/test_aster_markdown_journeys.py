"""Independent windowless Markdown diagnostics against the pinned Aster ACL.

Disk, editor history and prompt observations cannot establish browser roles,
native focus, visible row counts or host callbacks. This is not a gate report.
"""
import argparse
import json
from pathlib import Path
import re
from tempfile import TemporaryDirectory
from urllib.parse import parse_qs, urlsplit

from aster_journeys import reference, require, value
from test_aster_markdown_interactions import (
    REDO, SOURCE, SPLIT, TABLE, UNDO, VISUAL, click, desktop, key, text,
)
from toolchain import ROOT, sha256_file

TABLE_HISTORY = "table-history-keeps-cell-selection"
SHORTCUTS = "shortcuts-stay-inside-editor"
TASKS = "split-task-checkbox-history"
CLICKS = {"source": SOURCE, "split": SPLIT, "visual": VISUAL, "undo": UNDO, "redo": REDO,
          "table": TABLE, "complete-task": click(704, 124), "outside": click(738, 124)}


def press(step):
    command = re.search(r'key = "([^"]+)"', step["acl"])[1]
    if command.isalpha() and len(command) == 1:
        return text(command)
    *prefix, letter = command.split("+")
    require(prefix in (["Meta"], ["Meta", "Shift"]), f"Unknown shortcut {command}")
    return key(letter.lower(), 5 if "Shift" in prefix else 1)


def saved_source(app, path, source, actions):
    path.write_bytes(source)
    state = desktop(app, path, actions + [key("s")])
    saved = path.read_bytes()
    require(state["saveCount"] == 1 and not state["dirty"] and state["mdBytes"] == len(saved), "save")
    reopened = desktop(app, path, [])
    require(not reopened["dirty"] and not reopened["undoDepth"] and not reopened["redoDepth"]
            and reopened["mdBytes"] == len(saved) and path.read_bytes() == saved, "reopen")
    return saved.decode("utf-8")


def observe(row, step, state, saved):
    name = step["id"]
    if name == "cell-focus":
        # Byte offsets are useful diagnostics but cannot prove a native focused textbox.
        return dict(method="unverified-focus", selection=[state["mdAnchor"], state["mdHead"]])
    if name in ("table-created", "table-intact") or name.startswith("cell-edit") or name == "first-cell-edited":
        # Only the generated three-column table is in scope. Observe serialized
        # cells independently of K's parser. Do not infer CSS visibility.
        rows = [line.split("|") for line in saved.splitlines()]
        require(len(rows) >= 2 and all(len(r) == 5 and r[0] == r[-1] == "" for r in rows), "table shape")
        require(all(c.strip() == "---" for c in rows[1][1:4]), "header delimiter")
        if name.startswith("table-"):
            expected = int(re.search(r'visible_count = (\d+)', step["acl"])[1])
            return dict(method="serialized-row-count", observed=len(rows)-1, expected=expected)
        return dict(method="serialized-header", observed=rows[0][1].strip(), expected=value(row, name))
    if name == "undo-available":
        require("enabled = role(" in step["acl"], "undo expectation changed")
        return dict(method="history-depth", observed=state["undoDepth"] > 0, expected=True)
    if name == "no-link-dialog":
        require("hidden = role(" in step["acl"], "dialog expectation changed")
        return dict(method="prompt-state", observed=not state["mdPromptOpen"], expected=True)
    if name == "no-save":
        require(value(row, name) == "", "save expectation changed")
        return dict(method="save-count", observed=state["saveCount"], expected=0)
    return dict(method="saved-source", observed=saved, expected=value(row, name))


def replay(app, path, row, visual):
    steps = row["steps"]
    url = re.search(r'url = "([^"]+)"', steps[0]["acl"])[1]
    source = parse_qs(urlsplit(url).query, keep_blank_values=True)["markdown"][0].encode()
    # markdownHarness.tsx uses presentation="note" (visual). KOffice
    # defaults to split. Its preview is a proxy for the absent outside textbox.
    actions = [VISUAL] if visual else []
    assertions = {}
    sampled = -1
    for step in steps[1:]:
        action = step["action"]
        if action == "wait" and step["id"] == "ready":
            continue
        if action == "click":
            actions.append(CLICKS[step["id"]])
        elif action == "press":
            actions.append(press(step))
        else:
            require(action == "expect", f"Unsupported step {step}")
            if sampled != len(actions):
                path.write_bytes(source)
                state = desktop(app, path, actions)
                require(path.read_bytes() == source and state["saveCount"] == 0, "unexpected save")
                # Inspect an independent replay of this prefix. Explicitly return
                # focus to source before the diagnostic save in the outside case.
                probe = actions + [click(45, 110)] if row["name"] == SHORTCUTS else actions
                saved = saved_source(app, path, source, probe)
                require(state["mdBytes"] == len(saved.encode()), "inconsistent source length")
                sampled = len(actions)
            assertions[step["id"]] = observe(row, step, state, saved)
    require(list(assertions) == row["assertions"], "assertion inventory drift")
    mismatch = [k for k, a in assertions.items() if "expected" in a and a["observed"] != a["expected"]]
    return dict(scenario=row["name"], body_sha256=row["body_sha256"], setup="visual" if visual else "default",
                observations=assertions, differences=mismatch)


def audit(app, folder):
    rows, revision = reference()
    cases = {r["name"]: r for r in rows if r["suite"] == "markdown-journeys"}
    path = folder / "操作 Markdown.md"
    results = [replay(app, path, cases[name], name != SHORTCUTS) for name in (SHORTCUTS, TABLE_HISTORY, TASKS)]
    default_table = replay(app, path, cases[TABLE_HISTORY], False)
    return dict(revision=revision, acl_sha256=cases[TASKS]["source_sha256"], app_sha256=sha256_file(app),
                cases=results, default_table=default_table,
                limitations=["split preview instead of host textbox", "no host save callback",
                             "no native focus, CSS visibility or rendered-text observation"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=ROOT / "target/bin/koffice")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="markdown journeys ") as folder:
        report = audit(args.app.resolve(strict=True), Path(folder).resolve())
    print(json.dumps(report, ensure_ascii=False, indent=2))
    require(not any(r["differences"] for r in report["cases"]), "Markdown functional differences")
