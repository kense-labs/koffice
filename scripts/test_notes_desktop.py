"""Exercise real presentation notes through desktop actions and Aster round trips."""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory
from zipfile import ZipFile

import generate_fixtures as fixtures
from toolchain import aster_office_baseline


NOTE = "ppt/notesSlides/notesSlide1.xml"
PATH = "/slide[1]/notes"
SUFFIX = " 改<&>"
PLAIN = b"<a:r><a:t>Before</a:t></a:r>"
RICH = (
    '<a:pPr lvl="1"><a:buChar char="•"/></a:pPr>'
    '<a:r><a:rPr lang="en-US" b="1"/><a:t>Bold </a:t></a:r>'
    '<a:r><a:rPr i="1"/><a:t>Tail</a:t></a:r><a:endParaRPr sz="1400"/>'
).encode()


def parts(path):
    with ZipFile(path) as archive:
        return {key: archive.read(key) for key in archive.namelist()}


def write(path, data):
    with ZipFile(path, "w") as archive:
        for key, value in data.items():
            archive.writestr(key, value)


def run(*cmd, reject=False):
    result = subprocess.run(cmd, capture_output=True, timeout=30, encoding="utf-8")
    if reject:
        assert result.returncode != 0 and "unsupported_slide_notes" in (
            result.stderr + result.stdout
        ), result
        return
    assert result.returncode == 0, result
    report = json.loads(result.stdout)
    assert report["ok"], report
    return report


def desktop(app, paths, actions, reject=False):
    root = paths[0].parent
    script = root / "操作.json"
    script.write_text(json.dumps(actions), encoding="utf-8")
    files = [arg for path in paths for arg in ("--open", path)]
    return run(app, *files, "--width", "1280", "--height", "800", "--script",
               script, "--output-state", root / "state.json", reject=reject)


def verify(app, aster, root, seed, rich):
    name = "富文本" if rich else "普通文本"
    data = parts(seed)
    if rich:
        data[NOTE] = data[NOTE].replace(PLAIN, RICH)
    initial = "Bold Tail" if rich else "Before"
    needle = "Tail" if rich else "Before"
    original = root / f"原稿 {name}.pptx"
    write(original, data)
    before = original.read_bytes()
    target = root / f"演示 {name}.pptx"
    shutil.copyfile(original, target)
    reference = root / f"参考 {name}.pptx"
    report = run(aster, "set", original, PATH, "--find", needle,
                 "--replace", needle + SUFFIX, "--output", reference, "--json")
    assert report["data"]["matches"] == 1
    events = [
        dict(action="input", type="click", x=400, y=710),
        dict(action="input", type="ime_commit", text=SUFFIX),
        dict(action="switch_tab", index=0),
        dict(action="switch_tab", index=1),
        dict(action="shortcut", key="z", mods=1),
    ]
    undone = desktop(app, [original, target], events)
    assert undone["noteBytes"] == len(initial.encode()) and undone["redoDepth"] == 1
    assert target.read_bytes() == before
    state = desktop(app, [original, target], events + [
        dict(action="shortcut", key="z", mods=3), dict(action="save")
    ])
    assert state["activeTab"] == 1 and state["tabCount"] == 2 and not state["dirty"]
    assert state["undoDepth"] == 1 and state["saveCount"] == 1
    assert original.read_bytes() == before
    after = parts(target)
    assert after.keys() == data.keys()
    assert [key for key in data if data[key] != after[key]] == [NOTE]
    expected = data[NOTE].replace(needle.encode(), (needle + " 改&lt;&amp;&gt;").encode())
    assert parts(reference)[NOTE] == expected
    assert after[NOTE] == expected, after[NOTE]
    text = initial + SUFFIX
    reopened = desktop(app, [target], [dict(action="select_slide", index=0)])
    assert reopened["noteBytes"] == len(text.encode()) and reopened["deckSlides"] == 2
    for reader in (app, aster):
        assert run(reader, "get", target, PATH, "--json")["data"]["node"]["text"] == text


def main():
    cli = argparse.ArgumentParser()
    cli.add_argument("--app", type=Path, required=True)
    cli.add_argument("--aster", type=Path)
    args = cli.parse_args()
    with TemporaryDirectory(prefix="notes-test-") as directory:
        root = Path(directory)
        seed = root / "两页.pptx"
        fixtures.make_pptx(seed, ["Title", "Second"])
        desktop(args.app, [seed], [dict(action="set_notes", index=0, text="Before"),
                                   dict(action="save")])
        for rich in (False, True):
            verify(args.app, args.aster or aster_office_baseline(), root, seed, rich)
        for middle in (b'<a:fld type="slidenum"><a:t>1</a:t></a:fld>',
                       b'<a:r><a:t xmlns:a="urn:foreign">unrelated</a:t></a:r>',
                       b'</a:p><a:bodyPr rot="123"/><a:p>',
                       b'</a:p><a:extLst/><a:p>'):
            data = parts(seed)
            data[NOTE] = data[NOTE].replace(PLAIN, PLAIN + middle + PLAIN)
            target = root / "只读.pptx"
            write(target, data)
            before = target.read_bytes()
            desktop(args.app, [target], [dict(action="set_notes", index=0, text="After"),
                                         dict(action="save")], reject=True)
            assert target.read_bytes() == before
    print("OK: plain and styled notes, two tabs, undo/redo, dual readers, four rejected edits")


if __name__ == "__main__":
    main()
