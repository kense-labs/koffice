"""Use real Word selection and keyboard/pointer events, then inspect both readers."""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from xml.etree import ElementTree as ET

from toolchain import aster_office_baseline
from test_aster_cell_styles import invoke
from test_aster_paragraph_reset import fixture, P
from test_aster_word_parts import DOC, entries, write
from test_word_desktop import key, SAVE
from test_word_desktop_styles import NS, WORD


def click(x, y):
    return dict(action="input", type="click", x=x, y=y)


def text(value):
    return dict(action="input", type="text", text=value)


def desktop(app, path, steps, *, width=1280, locale="zh-CN", dpr=1):
    script = path.with_suffix(".json")
    script.write_text(json.dumps(steps), encoding="utf-8")
    image = path.with_suffix(".png")
    proc = subprocess.run([app, "--open", path, "--script", script, "--width", str(width),
                           "--height", "720", "--locale", locale, "--theme", "light", "--dpr", str(dpr),
                           "--headless-capture", image], capture_output=True, timeout=30)
    assert not proc.returncode, (steps, proc.stderr)
    return json.loads(proc.stdout)


def exercise(app, aster, root):
    seed = fixture(aster, root)
    original = entries(seed)
    language = b'<w:lang w:val="en-US" w:eastAsia="zh-CN" w:bidi="ar-SA"/>'
    xml = original[DOC].replace(b"<w:b/>", b"<w:b/>" + language, 1)
    select = dict(action="select_text", paragraph=1, start=8, end=1)
    middle = dict(select, start=3, end=6)
    open_button = click(1038, 705)
    choose = click(640, 274)
    apply = click(780, 550)
    keyboard = [key("ArrowDown"), key("Enter"), key("Enter")]
    custom = [open_button, text("pt-BR"), key("Tab"), key("Tab"), key("Enter")]

    def attempt(name, steps, *, source=xml, selection=select, byte_range=None, **kwargs):
        path = root / f"{name} 合同.docx"
        before = {**original, DOC: source}
        write(path, before)
        previous = path.read_bytes()
        state = desktop(app, path, [selection, *steps], **kwargs)
        if state["undoDepth"] == 0:
            assert path.read_bytes() == previous, name
        offsets = byte_range or (selection["start"], selection["end"])
        assert (state["paragraph"], state["anchorByte"], state["caretByte"]) == (1, *offsets), (name, state)
        data = entries(path)
        assert data.keys() == before.keys() and all(before[k] == data[k] for k in before if k != DOC)
        return path, state, data[DOC]

    def check(name, steps, tag, **kwargs):
        path, state, saved = attempt(name, [*steps, SAVE], **kwargs)
        assert not state["dirty"] and state["undoDepth"] == 1 and state["dialog"] == 0, state
        assert desktop(app, path, [])["undoDepth"] == 0
        tree = ET.fromstring(saved)
        runs = tree.find(WORD + "body").find(WORD + "p").findall(WORD + "r")
        assert [r.findtext(WORD + "t") for r in runs] == ["A", "BC", "DEF", "GH", "I"]
        for index, run in enumerate(runs):
            prop = run.find(WORD + "rPr/" + WORD + "lang")
            if index in (0, 4):
                assert prop is None
            else:
                assert prop.get(WORD + "val") == tag
        for reader in (aster, app):
            p = invoke(reader, "get", path, P, "--depth", "3")["node"]
            assert p["text"] == "ABCDEFGHI"
            fmt = p["children"][2]["format"]
            assert fmt["language"] == tag and fmt["bold"] == "true", fmt
            assert fmt["language.eastAsia"] == "zh-CN" and fmt["language.complexScript"] == "ar-SA", fmt

    for width, trigger, close_x in ((320, click(56, 709), 270), (375, click(56, 709), 325),
                                    (420, click(56, 709), 364), (1280, open_button, 794)):
        for locale in ("zh-CN", "en-US"):
            for dpr in (1, 2):
                close = click(close_x, 154)
                steps = [trigger, text("fr-CA"), close]
                for reopen in (False, True):
                    extra = [key("Enter")] if reopen else []
                    _, state, saved = attempt(f"close-{width}-{locale}-{dpr}-{reopen}", steps + extra,
                                               width=width, locale=locale, dpr=dpr)
                    assert state["dialog"] == (7 if reopen else 0) and not state["dirty"], state
                    assert state["undoDepth"] == state["saveCount"] == 0 and saved == xml
    review = [click(293, 18), click(336, 72), click(364, 154), key("Enter")]
    _, state, saved = attempt("review-return", review, width=420)
    assert state["dialog"] == 7 and not state["dirty"] and saved == xml
    check("pointer", [open_button, choose, apply], "en-GB")
    check("custom", custom, "pt-BR", locale="en-US")
    for width in (320, 375, 420):
        trigger = click(56, 709)
        path = root / f"controls-{width}.docx"
        write(path, {**original, DOC: xml})
        baseline = path.read_bytes()
        for dpr in (1, 2):
            for prefix in ([], [select]):
                for button, zoom in ((trigger, 90), (click(width-148, 706), 80), (click(width-22, 706), 100)):
                    state = desktop(app, path, [*prefix, button], width=width, dpr=dpr)
                    assert bool(state["dialog"]) == (bool(prefix) and button == trigger), (width, dpr, state)
                    assert state["zoomPct"] == zoom and state["undoDepth"] == state["saveCount"] == 0
                    assert not state["dirty"] and path.read_bytes() == baseline
            narrow = [trigger, click(width//2, 274), click(width-80, 550)]
            check(f"narrow-{width}-{dpr}", narrow, "en-GB", width=width, dpr=dpr)
    check("no-latin", custom, "pt-BR", source=xml.replace(b' w:val="en-US"', b""))
    body = xml.replace(b"DEF", "合同A".encode(), 1)
    path, state, saved = attempt("unicode", [*custom, SAVE], source=body, selection=dict(select, start=6, end=4),
                                  byte_range=(10, 6))
    assert state["undoDepth"] == 1
    for reader in (aster, app):
        p = invoke(reader, "get", path, P, "--depth", "3")["node"]
        assert p["text"] == "ABC合同AGHI"
        left, right = p["children"][1:3]
        assert left["text"] == "合" and left["format"]["language"] == "en-US"
        assert right["text"] == "同A" and right["format"]["language"] == "pt-BR"
        assert right["format"]["language.eastAsia"] == "zh-CN"
    for mod in (1, 2):
        check(f"keyboard-{mod}", [open_button, *keyboard, key("z", mod), key("z", mod | 4)], "en-GB")
        _, state, saved = attempt(f"undo-{mod}", [*custom, key("z", mod), SAVE])
        assert state["undoDepth"] == 0 and saved == xml
    alias = xml.replace(b"w:", b"d:").replace(b"xmlns:w=", b"xmlns:d=")
    default = alias.replace(b"<d:document ", f'<document xmlns="{NS}" xmlns:w="urn:vendor" '.encode(), 1)
    default = default.replace(b"<d:", b"<").replace(b"</d:", b"</")
    for label, body in (("alias", alias), ("default", default)):
        check(label, custom, "pt-BR", source=body)
    inherit = [open_button, click(780, 186), apply]
    typed = [open_button, text("pt-BR"), key("Tab"), key("Enter"), key("Enter")]
    for label, body, steps in (("mixed", xml, inherit), ("keyboard", xml, typed),
                               ("alias", alias, inherit), ("default", default, inherit),
                               ("redo", xml, [*inherit, key("z", 1), key("z", 5)]),
                               ("small", xml, [click(56, 709), click(250, 186), click(240, 550)])):
        path, state, saved = attempt("inherit-"+label, [*steps, SAVE], source=body,
                                     width=320 if label == "small" else 1280)
        assert state["dialog"] == 0 and state["undoDepth"] == state["saveCount"] == 1 and not state["dirty"]
        assert desktop(app, path, [])["undoDepth"] == 0
        tree = ET.fromstring(saved)
        runs = tree.find(WORD + "body").find(WORD + "p").findall(WORD + "r")
        assert [r.findtext(WORD + "t") for r in runs] == ["ABC", "DEF", "GHI"]
        props = runs[1].find(WORD + "rPr")
        assert props.find(WORD + "b") is not None
        assert props.find(WORD + "lang").attrib == {WORD + "eastAsia": "zh-CN", WORD + "bidi": "ar-SA"}
        for reader in (aster, app):
            fmt = invoke(reader, "get", path, P, "--depth", "3")["node"]["children"][1]["format"]
            assert not fmt.get("language") and fmt["language.eastAsia"] == "zh-CN"
            assert fmt["language.complexScript"] == "ar-SA" and fmt["bold"] == "true"
    for label, steps in (("cancel", [*inherit[:-1], key("Escape")]), ("undo", [*inherit, key("z", 1)])):
        _, state, saved = attempt("inherit-"+label, [*steps, SAVE])
        assert state["undoDepth"] == 0 and state["dialog"] == 0 and saved == xml
    _, state, saved = attempt("inherit-twice", [*inherit, *inherit, SAVE])
    assert state["undoDepth"] == 1 and b'en-US' not in saved
    check("inherit-replaced", [*inherit[:-1], text("fr-FR"), apply], "fr-FR")
    _, state, saved = attempt("collapsed", [open_button], selection=dict(select, start=1))
    assert state["dialog"] == 0 and state["undoDepth"] == 0 and saved == xml
    escape = key("Escape")
    for name, steps in (("escape", [open_button, escape, escape]), ("cancel", [open_button, text("pt-BR"), click(680, 550)]),
                        ("outside", [open_button, click(300, 300)]), ("invalid", [open_button, text("en_US"), apply, escape])):
        _, state, saved = attempt(name, steps)
        assert not state["dirty"] and state["undoDepth"] == 0 and state["dialog"] == 0 and saved == xml
    _, state, saved = attempt("equal", [open_button, key("Enter"), key("Enter")], selection=middle)
    assert state["undoDepth"] == 0 and saved == xml
    for name, steps in (("open", [open_button]), ("one-escape", [open_button, escape]),
                        ("bad-tag", [open_button, text("en_US"), apply])):
        _, state, saved = attempt(name, steps)
        assert state["dialog"] != 0 and not state["dirty"] and state["undoDepth"] == 0 and saved == xml
    # Collapse the nested list, click back into the field and commit a replacement.
    field = click(640, 215)
    check("field-focus", [open_button, escape, field, text("pt-BR"), key("Tab"), key("Tab"), key("Enter")],
          "pt-BR", locale="en-US")
    for locale in ("zh-CN", "en-US"):
        for name, dismiss in (("cancel", [text("pt-BR"), click(680, 550)]),
                              ("nested-escape", [escape, escape])):
            _, state, saved = attempt(f"{locale}-{name}", [open_button, *dismiss, SAVE], locale=locale)
            assert state["dialog"] == 0 and not state["dirty"] and state["undoDepth"] == 0
            assert state["saveCount"] == 1 and saved == xml
    existing = xml.replace(b'en-US', b'pt-BR')
    _, state, saved = attempt("no-suggestion", [open_button, key("Enter"), key("Enter"), SAVE],
                              source=existing, selection=middle)
    assert saved == existing and state["dialog"] == 0 and not state["dirty"]
    ambiguous = xml.replace(language, language * 2)
    _, state, saved = attempt("unsupported", [open_button, apply, escape, SAVE], source=ambiguous)
    assert state["undoDepth"] == 0 and saved == ambiguous
    field = xml.replace(b"<w:t>ABC", b'<w:fldChar w:fldCharType="begin"/><w:t>ABC', 1)
    _, state, saved = attempt("field", [open_button, apply, escape, SAVE], source=field)
    assert state["undoDepth"] == 0 and saved == field


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="koffice-proofing-") as folder:
        exercise(args.app.resolve(), (args.aster or aster_office_baseline()).resolve(), Path(folder))
    print("Word proofing controls, selection, language preservation and history passed")
