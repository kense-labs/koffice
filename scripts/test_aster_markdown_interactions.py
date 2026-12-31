"""Exercise Markdown edit history and focus through KOffice's windowless UiEvent path.

Based on markdown-journeys.acl. The split preview and a link draft provide
non-editor focus targets on desktop. This does not test a browser or AppKit.
"""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


def click(x, y=18):
    return dict(action="input", type="click", x=x, y=y)


def key(key, mods=1):
    return dict(action="input", type="key", key=key, mods=mods)


def text(value, kind="text"):
    return dict(action="input", type=kind, text=value)


VISUAL, SOURCE, SPLIT = click(1136), click(1190), click(1242)
TABLE, UNDO, REDO = click(785), click(23), click(52)
EMPTY = "|  |  |  |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |"


def desktop(app, path, events):
    script = path.parent / "events.json"
    script.write_text(json.dumps(events, ensure_ascii=False), encoding="utf-8")
    result = subprocess.run([app, "--open", path, "--script", script, "--width", "1280", "--height", "900"],
                            cwd=path.parent, capture_output=True, timeout=30)
    if result.returncode:
        raise AssertionError((events, result.stderr[:400]))
    state = json.loads(result.stdout)
    if not (state["ok"] and state["eventsProcessed"] == len(events) and state["path"] == str(path)
            and state["surface"] == "markdown"):
        raise AssertionError(state)
    return state


def exercise(app, root):
    path = root / "任务 and tables.md"
    count = 0

    def check(original, events, expected, history, *, save=True, caret=None):
        nonlocal count
        path.write_bytes(original.encode())
        state = desktop(app, path, events + ([key("s", 2)] if save else []))
        data = path.read_bytes()
        if (data != expected.encode() or state["dirty"] or state["mdBytes"] != len(data)
                or state["mdPromptOpen"] or state["saveCount"] != int(save)
                or (state["undoDepth"], state["redoDepth"]) != history
                or (caret is not None and (state["mdAnchor"], state["mdHead"]) != caret)):
            raise AssertionError((events, expected, data, state))
        fresh = desktop(app, path, [])
        if (fresh["saveCount"] or fresh["undoDepth"] or fresh["redoDepth"] or fresh["dirty"]
                or fresh["mdBytes"] != len(data) or path.read_bytes() != data):
            raise AssertionError(("reopen", fresh))
        count += 1

    # A blank visual document has no layout block. A click still sets a
    # collapsed caret so the first input does not append a paragraph break.
    word = "中文🌟 Alpha"
    typed = [VISUAL, click(105, 110), text(word, "ime_commit")]
    check("", typed, word, (1, 0), caret=(10, 10))
    check("", typed + [UNDO], "", (0, 1), caret=(0, 0))
    check("", typed + [UNDO, REDO, SOURCE], word, (1, 0), caret=(10, 10))

    created = [VISUAL, TABLE]
    restored = created + [SOURCE, UNDO, REDO, VISUAL]
    edited = restored + [text("X")]
    first = EMPTY.replace("|  |", "| X |", 1)
    check("", created, EMPTY, (1, 0), caret=(2, 2))
    check("", created + [SOURCE, UNDO], "", (0, 1))
    check("", restored, EMPTY, (1, 0), caret=(2, 2))
    check("", edited, first, (2, 0), caret=(3, 3))
    check("", edited + [key("z")], EMPTY, (1, 1), caret=(2, 2))
    check("", edited + [key("z"), key("z", 5)], first, (2, 0), caret=(3, 3))
    check("", restored + [key("Backspace", 0), text("X")], first, (2, 0))
    check("", [SOURCE, TABLE, text("X")],
          "| X | Column 2 | Column 3 |\n" + EMPTY.split("\n", 1)[1], (2, 0))

    # A fresh process must find the same cells in real source, including CRLF.
    body = EMPTY.replace("\n", "\r\n")
    place = [VISUAL, click(600, 180)]
    edit = place + [text("中文", "ime_preedit"), text("中文🌟", "ime_commit")]
    updated = body.replace("\r\n|  |  |  |", "\r\n|  | 中文🌟 |  |", 1)
    check(body, edit, updated, (1, 0))
    check(body, edit + [key("z"), key("y", 2)], updated, (1, 0))
    check(updated, [VISUAL, click(686, 180), key("Backspace", 0)], updated.replace("🌟", ""), (1, 0))
    check(body, place + [text("a|b")], body.replace("\r\n|  |  |  |", "\r\n|  | a\\|b |  |", 1), (1, 0))

    for suffix, encoded in (("|", "\\|"), ("\\", "\\\\"), ("\n", "<br>")):
        erased = created + [text("甲" + suffix), key("Backspace", 0)]
        after = EMPTY.replace("|  |", "| 甲 |", 1)
        check("", erased, after, (3, 0))
        check("", erased + [UNDO], after.replace("甲", "甲" + encoded), (2, 1))
        check("", erased + [UNDO, REDO], after, (3, 0))

    task, done = "- [ ] Alpha", "- [x] Alpha"
    toggle = [SPLIT, click(704, 124)]
    check(task, toggle, done, (1, 0))
    check(task, toggle + [UNDO], task, (0, 1))
    check(task, toggle + [UNDO, REDO], done, (1, 0))
    check(done, [VISUAL, click(349, 108)], task, (1, 0))
    mixed = "```md\r\n- [ ] Example\r\n```\r\n\t* [X] ✅\r\n+ [ ] 二\r\n"
    check(mixed, [SPLIT, click(704, 205)], mixed.replace("[ ] 二", "[x] 二"), (1, 0))
    check(task, [click(45, 110), click(704, 124), key("z"), key("y", 2)], done, (1, 0), caret=(0, 0))

    # While focus is elsewhere, neither text nor editor shortcuts may reach the source.
    outside = [click(738, 124), key("b"), key("k"), key("s"), text("ignored")]
    check("Alpha", outside, "Alpha", (0, 0), save=False)
    check("Alpha", outside + [click(45, 110), key("a"), key("b")], "**Alpha**", (1, 0))
    check("Alpha", [click(619), key("b"), key("k"), key("s"), key("Escape", 0)],
          "Alpha", (0, 0), save=False)
    # Confirm a real prompt first so a missing shortcut cannot look like cancellation.
    prompt = [SOURCE, key("a"), key("k"), text("discard-me")]
    path.write_text("Alpha", encoding="utf-8")
    opened = desktop(app, path, prompt)
    if not opened["mdPromptOpen"] or opened["dirty"] or path.read_bytes() != b"Alpha":
        raise AssertionError(opened)
    dismissed = prompt + [key("Escape", 0)]
    check("Alpha", dismissed, "Alpha", (0, 0), save=False)
    check("Alpha", dismissed + [key("b")], "**Alpha**", (1, 0))
    for x, prefix in ((625, ""), (690, "!")):
        show = [SOURCE, key("a"), click(x)]
        cancelled = show + [text("discard-me"), key("Escape", 0), key("Enter", 0)]
        state = desktop(app, path, cancelled)
        assert state["mdPromptOpen"] and not state["dirty"]
        edit = cancelled + [text("https://example.org"), key("Tab", 0), text("甲👩🏽‍💻é乙"),
                            key("ArrowLeft", 0), key("Backspace", 0), key("ArrowLeft", 4),
                            text("新", "ime_commit"), key("Enter", 0)]
        expected = prefix + "[甲新乙](https://example.org)"
        check("Alpha", edit, expected, (1, 0))
        check("Alpha", edit + [key("z")], "Alpha", (0, 1))
        check("Alpha", edit + [key("z"), key("y", 2)], expected, (1, 0))
        check("Alpha", show + [text("https://example.org"), click(710, 530)], "Alpha", (0, 0), save=False)
        path.write_text("Alpha")
        invalid = show + [text("https://example.org/"), text("a"*240), key("Enter", 0)]
        state = desktop(app, path, invalid)
        assert state["mdPromptOpen"] and state["mdInvalid"] and not state["dirty"]
        check("Alpha", invalid + [key("a", 2), text("https://ok.org"), key("Enter", 0)],
              prefix + "[Alpha](https://ok.org)", (1, 0))
    source = "[Alpha](https://example.org)"
    check(source, [SOURCE, key("a"), key("k"), key("End", 0), key("ArrowLeft", 4),
                   key("ArrowLeft", 4), key("ArrowLeft", 4), text("net"), key("Enter", 0)],
          "[Alpha](https://example.net)", (1, 0))
    return count


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=Path(__file__).resolve().parents[1] / "target/bin/koffice")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="koffice markdown ") as folder:
        print(exercise(args.app.resolve(), Path(folder).resolve()), "Markdown event and reopen checks passed")
