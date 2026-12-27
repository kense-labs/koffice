"""Check shared Word run formatting and spreadsheet ranges in desktop clients."""
import json
import os
from pathlib import Path
import subprocess
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from toolchain import ROOT, sha256_file


GUI = ROOT / "target/bin" / ("koffice.exe" if os.name == "nt" else "koffice")
SAVE = {"action": "save"}
SYNC = {"action": "sync"}
WORD = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def reopen(path, surface, part):
    proc = subprocess.run([GUI, "--open", path], cwd=ROOT, timeout=30,
                          capture_output=True, text=True, encoding="utf-8")
    check(proc.returncode == 0, f"{path.name} failed to reopen offline")
    state = json.loads(proc.stdout)
    check(state["ok"] and not state["dirty"] and state["surface"] == surface and "room" not in state,
          f"{path.name} reopened in an unexpected workspace state")
    with ZipFile(path) as package:
        check(package.testzip() is None and package.namelist().count(part) == 1,
              f"{path.name} is corrupt or contains duplicate parts")
        return ET.fromstring(package.read(part))


def runs(path):
    doc = reopen(path, "document", "word/document.xml")
    result = []
    for paragraph in doc.findall(f"./{WORD}body/{WORD}p"):
        line = []
        for run in paragraph.findall(WORD + "r"):
            text = "".join(t.text or "" for t in run.findall(WORD + "t"))
            flags = set()
            for tag in ("b", "i", "u", "strike"):
                props = run.findall(f"./{WORD}rPr/{WORD}{tag}")
                check(len(props) <= 1, f"{path.name} duplicate {tag} on {text!r}")
                if props:
                    value = props[0].get(WORD + "val", "1")
                    if value not in ("0", "false", "off", "none"):
                        check(tag != "u" or value == "single", f"{path.name} wrong underline style")
                        flags.add(tag)
            line.append((text, flags))
        result.append(line)
    return result


def cells(path):
    sheet = reopen(path, "spreadsheet", "xl/worksheets/sheet1.xml")
    result = {}
    for row in sheet.findall("./{*}sheetData/{*}row"):
        for cell in row.findall("./{*}c"):
            address = cell.attrib["r"]
            check(address not in result and address.lstrip("ABCDEFGHIJKLMNOPQRSTUVWXYZ") == row.get("r"),
                  f"{path.name} duplicate or misplaced cell {address}")
            kind = cell.get("t")
            values = cell.findall("./{*}is/{*}t" if kind == "inlineStr" else "./{*}v")
            formulas = cell.findall("./{*}f")
            check(len(values) <= 1 and len(formulas) <= 1, f"{path.name} ambiguous cell {address}")
            result[address] = (kind, values[0].text if values else None, formulas[0].text if formulas else None)
    return result


def exercise(room, read, first, second, kinds, expected_first, expected_final):
    def verify(path, expected):
        actual = read(path)
        check(actual == expected, f"{path.name} persisted {actual!r}, expected {expected!r}")

    with room.serving():
        initial, path = room.client("owner", [*first, SAVE], "initial")
        check(initial["room"]["revision"] == 1, "First action must create one version")
        verify(path, expected_first)
        room.client("view", [*first, SAVE], "view-denied", reject="permission_denied")
        room.client("comment", [*second, SAVE], "comment-denied", reject="permission_denied")
        edited, path = room.client("edit", [SYNC, *second, SAVE], "combined")
        history = edited["room"]["versions"]
        check([v["kind"] for v in history] == kinds and
              [v["actor"] for v in history] == [initial["room"]["actor"]] + [edited["room"]["actor"]] * (len(kinds) - 1),
              f"{path.name} actions were split, dropped or misattributed")
        verify(path, expected_final)
        observed, path = room.client("view", [SYNC, SAVE], "observer")
        check(observed["room"]["versions"] == history, "Observer history diverged")
        verify(path, expected_final)
        restore = dict(action="restore_version", version=1)
        room.client("edit", [restore, SAVE], "restore-denied", reject="permission_denied")
        for version, expected in ((1, expected_first), (len(kinds), expected_final)):
            state, path = room.client("owner", [dict(restore, version=version), SAVE], f"restore-{version}")
            versions = state["room"]["versions"]
            check(versions[:-1] == history and versions[-1].get("restoredFrom") == version,
                  f"{path.name} room history was rewritten")
            verify(path, expected)
            history = versions
        journal = sha256_file(room.journal)
    with room.serving():
        replay, path = room.client("edit", [SYNC, SAVE], "replayed")
        check(replay["room"]["versions"] == history and sha256_file(room.journal) == journal,
              "Restart changed the shared history")
        verify(path, expected_final)
    return dict(edits=kinds, versions=len(history), restored=[1, len(kinds)], denied=3,
                replay=True, offline_exports=6, journal_sha256=journal)


def exercise_edits(work, manifest, Room):
    def start(fmt):
        folder = Path(work) / f"edit-{fmt}"
        folder.mkdir(parents=True)
        source = next(ROOT / item["path"] for item in manifest[fmt] if item["valid"])
        return Room(folder, source)

    word = start("docx")
    original = runs(word.seed)
    paragraph, = original[1]
    text, flags = paragraph
    check(not flags and text.startswith("中文段落与排版测试"), "Unexpected Word fixture paragraph")
    bold = original.copy()
    bold[1] = [(text[:1], set()), (text[1:5], {"b"}), (text[5:], set())]
    combined = original.copy()
    combined[1] = [(text[:1], set()), (text[1:3], {"b"}), (text[3:5], {"b", "i", "u", "strike"}),
                   (text[5:7], {"i", "u", "strike"}), (text[7:], set())]
    select = dict(action="select_text", paragraph=2, start=1, end=5)
    initial = [select, dict(action="format_text", style="bold", enabled=True)]
    overlap = [dict(select, start=3, end=7)]
    overlap.extend(dict(action="format_text", style=style, enabled=True)
                   for style in ("italic", "underline", "strike"))
    docx = exercise(word, runs, initial, overlap, [13] * 4, bold, combined)
    docx["formatted_paragraph_runs"] = len(combined[1])

    book = start("xlsx")
    paste = dict(action="paste_range", row=2, col=0,
                 text='"商品\t<&>"\t2\t3\t=B3+C3\r\n旧值\t7\t6\t=B4+C4\r\n')
    # Place a real operand after byte 1024 so truncation in evaluation or
    # replay cannot accidentally yield the expected cached result.
    suffix = " " * 1200 + "+$B$3"
    fill = dict(action="fill_range", row=2, col=4, rows=2, cols=2, text="=B3" + suffix)
    change = dict(action="paste_range", row=3, col=0, text="\t9")
    seed = cells(book.seed)
    pasted = {
        "A3": ("inlineStr", "商品\t<&>", None), "B3": ("n", "2", None),
        "C3": ("n", "3", None), "D3": ("n", "5", "B3+C3"),
        "A4": ("inlineStr", "旧值", None), "B4": ("n", "7", None),
        "C4": ("n", "6", None), "D4": ("n", "13", "B4+C4"),
    }
    check(seed.keys().isdisjoint(pasted), "Unexpected spreadsheet fixture rows")
    first = {**seed, **pasted}
    final = {**first, "A4": (None, None, None), "B4": ("n", "9", None),
             "D4": ("n", "15", "B4+C4"), "E3": ("n", "4", "B3" + suffix),
             "F3": ("n", "5", "C3" + suffix), "E4": ("n", "11", "B4" + suffix),
             "F4": ("n", "8", "C4" + suffix)}
    xlsx = exercise(book, cells, [paste], [fill, change], [14, 15, 14], first, final)
    xlsx["cells_checked"] = len(final)
    xlsx["formula_bytes"] = len(suffix) + 2
    return {"docx": docx, "xlsx": xlsx}
