"""Read back the selected language and prove that preflight precedes every write."""
import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET

from aster_journeys import require
from response_schema import matches
from test_aster_cell_styles import invoke
from test_aster_paragraph_reset import fixture, P
from test_aster_word_parts import DOC, entries, write
from test_word_desktop import key, SAVE
from test_word_desktop_styles import WORD
from toolchain import aster_office_baseline


def language(value):
    return dict(action="set_proofing_language", language=value)


def exercise(app, aster, root):
    original = entries(fixture(aster, root))
    prior = b'<w:lang w:eastAsia="zh-CN" w:bidi="ar-SA" w:val="en-US"/>'
    base = {**original, DOC: original[DOC].replace(b"<w:b/>", b"<w:b/>" + prior, 1)}
    path = root / "英文 proofing.docx"
    script = root / "selection.json"
    select = dict(action="select_text", paragraph=1, start=6, end=3)
    desktop = invoke(app, "schema", "desktop")
    variant, = [v for v in desktop["scriptSchema"]["items"]["oneOf"]
                if v["properties"]["action"]["const"] == "set_proofing_language"]

    def run(steps, error=None):
        before = path.read_bytes()
        script.write_text(json.dumps(steps, ensure_ascii=False), encoding="utf-8")
        result = subprocess.run([app, "--open", path, "--script", script, "--json"], cwd=root,
                                capture_output=True, timeout=30)
        reply = json.loads(result.stdout)
        require(result.returncode == int(error is not None), str(reply)[:320])
        if error:
            phase, reason, index = error
            require(matches(desktop["scriptErrorSchema"], reply), str(reply))
            require(reply["error"]["details"] == dict(phase=phase, reason=reason, stepIndex=index), str(reply))
            require(path.read_bytes() == before, "rejected action changed the file")
            return None
        state = reply["data"]
        require(matches(desktop["stateSchema"], state), str(state))
        return state

    changed = 0
    for code in ("en-GB", "pt-BR", "zh-Hans-CN", "x-none", "fr", "en-12345678-abcdefgh-abcdefgh-abcde"):
        write(path, base)
        action = language(code)
        require(matches(variant, action), f"undiscoverable language {code}")
        state = run([select, action, action, key("z", 1), key("z", 5), SAVE])
        require((state["anchorByte"], state["caretByte"], state["undoDepth"], state["redoDepth"],
                 state["dirty"]) == (6, 3, 1, 0, False), "selection or history")
        require(run([])["undoDepth"] == 0, "history survived reopening")
        result = entries(path)
        require(result.keys() == base.keys() and all(result[k] == base[k] for k in base if k != DOC), "unrelated part")
        tree = ET.fromstring(result[DOC])
        para = tree.find(WORD + "body").find(WORD + "p")
        runs = para.findall(WORD + "r")
        require([r.findtext(WORD + "t") for r in runs] == ["ABC", "DEF", "GHI"], "selection changed text")
        require(all(r.find(WORD + "rPr/" + WORD + "lang") is None for r in (runs[0], runs[2])),
                "language escaped its selection")
        for reader in (app, aster):
            node = invoke(reader, "get", path, P, "--depth", "3")["node"]
            fmt = node["children"][1]["format"]
            require((node["text"], fmt["bold"], fmt["language"], fmt["language.eastAsia"],
                     fmt["language.complexScript"]) == ("ABCDEFGHI", "true", code, "zh-CN", "ar-SA"), str(node))
        changed += 1

    write(path, base)
    unchanged = path.read_bytes()
    state = run([select, language("en-US")])
    require(state["undoDepth"] == 0 and not state["dirty"] and path.read_bytes() == unchanged, "redundant write")
    failed = 0
    for code in ("", "a", "x", "a-GB", "en--GB", "en_", "zh-语言", "123", "englishuk", "us-",
                 "en-123456789", "en-12345678-abcdefgh-abcdefgh-abcdef", 1, True, None):
        require(not matches(variant, language(code)), f"schema permits invalid language {code}")
        run([select, language("fr"), SAVE, language(code)], ("validation", "invalid_script_action", 3))
        failed += 1
    for bad in ({"action": "set_proofing_language"}, dict(language("en-GB"), paragraph=1)):
        run([select, language("fr"), SAVE, bad], ("validation", "invalid_script_action", 3))
        failed += 1
    for prefix in ([], [dict(select, start=3)], [select, dict(action="ime_start")],
                   [select, dict(action="open_dialog", kind=1)]):
        run([*prefix, language("fr"), SAVE], ("execution", "invalid_proofing_selection", len(prefix)))
        failed += 1
    return dict(roundTrips=changed, rejected=failed, noOp=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="语言选择 ") as folder:
        print(json.dumps(exercise(args.app.resolve(strict=True), args.aster or aster_office_baseline(), Path(folder))))
