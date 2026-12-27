"""Deterministic desktop transitions selected by Bombadil, backed by real files."""
import json
from pathlib import Path
import posixpath
import re
import shutil
import subprocess
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from check_format_ranges import GUI, SAVE, WORD, cells, check, runs
from toolchain import ROOT


ACTIONS = (
    "docx.append", "docx.splice", "docx.format", "docx.review",
    "xlsx.paste", "xlsx.fill", "xlsx.formula",
    "pptx.slide", "pptx.text", "pptx.notes",
    "md.append", "md.ime", "md.branch",
    "pdf.rotate", "pdf.annotate", "pdf.revise",
)
SURFACES = dict(docx="document", xlsx="spreadsheet", pptx="presentation", md="markdown", pdf="pdf")
UNDO = dict(action="shortcut", key="z", mods=1)
REDO = dict(action="shortcut", key="z", mods=3)


def characters(path):
    # Ignore arbitrary run boundaries but check the style of every character.
    return [[(ch, frozenset(styles)) for text, styles in line for ch in text] for line in runs(path)]


def review_threads(path):
    with ZipFile(path) as archive:
        if "word/comments.xml" not in archive.namelist():
            return []
        doc = ET.fromstring(archive.read("word/document.xml"))
        notes = ET.fromstring(archive.read("word/comments.xml"))
        ext = ET.fromstring(archive.read("word/commentsExtended.xml"))
    w14 = "{http://schemas.microsoft.com/office/word/2010/wordml}"
    w15 = "{http://schemas.microsoft.com/office/word/2012/wordml}"
    comments = {}
    for note in notes:
        key = note.find(WORD + "p").attrib[w14 + "paraId"]
        comments[key] = (note.attrib[WORD + "id"], "".join(note.itertext()))
    anchor = doc.findall(f"./{WORD}body/{WORD}p")[2]
    ids = [item.attrib[WORD + "id"] for item in anchor.findall(".//" + WORD + "commentReference")]
    links = {item.attrib[w15 + "paraId"]: item for item in ext}
    check(len(links) == len(notes) == len(comments) == 2 * len(ids), "Lost or duplicate review IDs")
    result = []
    for key, item in links.items():
        if w15 + "paraIdParent" in item.attrib:
            continue
        children = [k for k, v in links.items() if v.get(w15 + "paraIdParent") == key]
        ident, text = comments[key]
        check(ident in ids and len(children) == 1 and item.get(w15 + "done") == "1",
              "Broken comment anchor, resolution or reply")
        result.append((text, comments[children[0]][1]))
    return result


def read_slides(path):
    """Follow presentation order and the actual notes relationships."""
    with ZipFile(path) as archive:
        def xml(name):
            return ET.fromstring(archive.read(name))

        def related(part, kind):
            folder, name = posixpath.split(part)
            links = xml(posixpath.join(folder, "_rels", name + ".rels"))
            return {r.attrib["Id"]: posixpath.normpath(posixpath.join(folder, r.attrib["Target"])).lstrip("/")
                    for r in links if r.get("Type", "").endswith("/" + kind)}

        check(archive.testzip() is None, "Corrupt slide package")
        pres = "ppt/presentation.xml"
        parts = related(pres, "slide")
        rid = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}id"
        result = []
        for entry in xml(pres).findall("./{*}sldIdLst/{*}sldId"):
            part = parts[entry.attrib[rid]]
            texts = [t.text for t in xml(part).findall(".//{*}t")]
            notes = related(part, "notesSlide")
            body = ""
            if notes:
                note, = notes.values()
                check(list(related(note, "slide").values()) == [part], "Notes point to another slide")
                shape, = [s for s in xml(note).findall(".//{*}sp")
                          if s.find(".//{*}ph[@type='body']") is not None]
                body = "\n".join("".join(t.text or "" for t in p.findall(".//{*}t"))
                                 for p in shape.findall("./{*}txBody/{*}p"))
            result.append([texts, body])
        return result


def check_pdf(before, after, angle, annotations):
    # The fixture has a classic full xref. Only inspect objects referenced by
    # the latest page so obsolete copies cannot hide a lost edit.
    check(after.startswith(before) and after.endswith(b"%%EOF\n"), "Broken incremental PDF save")
    xref = int(after.rsplit(b"startxref", 1)[1].split()[0])
    lines = after[xref:].splitlines()
    check(xref >= len(before) and lines[:2] == [b"xref", f"0 {6 + len(annotations)}".encode()],
          "Unexpected active PDF xref")

    def obj(index):
        offset = int(lines[index + 2].split()[0])
        data = after[offset:].split(b"endobj", 1)[0]
        check(data.startswith(f"{index} 0 obj".encode()), f"Broken PDF reference {index}")
        return data

    page = obj(3)
    check(int(re.search(rb"/Rotate\s+(\d+)", page)[1]) == angle, "Wrong persisted rotation")
    check(b"/Contents 4 0 R" in page and b"/F1 5 0 R" in page and
          all(obj(i) + b"endobj" in before for i in (4, 5)), "Original PDF content changed")
    links = re.search(rb"/Annots\s*\[([^]]*)\]", page)[1]
    refs = [int(n) for n in re.findall(rb"(\d+) 0 R", links)]
    check(len(set(refs)) == len(refs) == len(annotations), "Lost or duplicated annotation")
    for ref, text in zip(refs, annotations):
        data = obj(ref)
        encoded = text.encode("utf-16-be").hex().upper().encode()
        check(b"/Subtype /FreeText" in data and b"/Contents <FEFF" + encoded + b">" in data,
              "PDF annotation does not match its input")


class Editors:
    def __init__(self, work: Path):
        self.folder = Path(work).resolve() / "editors"
        self.folder.mkdir(parents=True)
        manifest = json.loads((ROOT / "verification/fixtures/manifest.json").read_text("utf-8"))
        self.paths = {}
        for fmt in SURFACES:
            seed = next(ROOT / item["path"] for item in manifest[fmt] if item["valid"])
            self.paths[fmt] = self.folder / seed.name
            shutil.copyfile(seed, self.paths[fmt])
        self.document = characters(self.paths["docx"])
        self.threads = []
        self.grid = cells(self.paths["xlsx"])
        self.slides = read_slides(self.paths["pptx"])
        self.markdown = self.paths["md"].read_bytes()
        self.angle = 0
        self.annotations = []
        self.sequence = 0

    def actions(self) -> list[str]:
        return list(ACTIONS)

    def _run(self, fmt, actions):
        path = self.paths[fmt]
        cmd = [GUI, "--open", path]
        if actions:
            script = self.folder / "edits.json"
            script.write_text(json.dumps(actions, ensure_ascii=False), encoding="utf-8")
            cmd.extend(["--script", script])
        proc = subprocess.run(cmd, capture_output=True, encoding="utf-8", cwd=ROOT, timeout=30)
        check(proc.returncode == 0, f"{fmt} desktop rc={proc.returncode} {proc.stderr[-300:]}")
        state = json.loads(proc.stdout)
        check(state["ok"] and not state["dirty"] and state["surface"] == SURFACES[fmt] and
              state["eventsProcessed"] == len(actions) and state["contentGen"] == state["savedGen"],
              f"{fmt} wrong desktop state or incomplete save")
        return state

    def step(self, name: str, value: int) -> dict:
        if name not in ACTIONS or type(value) is not int or not 0 <= value <= 9:
            raise ValueError(f"Invalid editor input {name!r} {value!r}")
        self.sequence += 1
        fmt, action = name.split(".")
        path = self.paths[fmt]
        before = path.read_bytes()
        marker = f"{self.sequence}-{value} <&> 中文"
        commands, depth = getattr(self, "_" + fmt)(action, value, marker)
        # Check undo after saving by comparing the entire artifact against the
        # preceding version. Then redo in a second process and reopen afresh.
        undo = [UNDO] * depth
        probe = self._run(fmt, commands + [SAVE] + undo + [SAVE])
        check(probe["saveCount"] == 2 and probe["undoDepth"] == 0 and
              probe["redoDepth"] == depth and path.read_bytes() == before, f"{name} undo failed")
        state = self._run(fmt, commands + undo + [REDO] * depth + [SAVE])
        after = path.read_bytes()
        check(state["saveCount"] == 1 and state["undoDepth"] == depth and
              state["redoDepth"] == 0 and after != before, f"{name} redo failed")
        fresh = self._run(fmt, [])
        check(not any(fresh[k] for k in ("undoDepth", "redoDepth", "saveCount", "contentGen")),
              f"{name} leaked edit history on reopen")
        observed = self._verify(fmt, before, after)
        for field, expected in observed.items():
            check(fresh[field] == state[field] == expected, f"{name} inconsistent {field}")
        check(path.read_bytes() == after, f"{name} reopening modified its file")
        return dict(action=name, value=value, surface=fresh["surface"],
                    undo=probe["redoDepth"], redo=state["undoDepth"],
                    saved=state["saveCount"] == 1, reopened=fresh["ok"],
                    saved_dirty=state["dirty"], reopen_dirty=fresh["dirty"],
                    undo_depth=state["undoDepth"], redo_depth=state["redoDepth"],
                    after_undo_depth=probe["undoDepth"], after_undo_redo_depth=probe["redoDepth"],
                    reopen_undo_depth=fresh["undoDepth"], reopen_redo_depth=fresh["redoDepth"],
                    save_count=state["saveCount"], reopen_save_count=fresh["saveCount"],
                    **{key: fresh[key] for key in observed})

    def _verify(self, fmt, before, after):
        path = self.paths[fmt]
        if fmt == "docx":
            check(characters(path) == self.document, "Word text or formatting changed outside the selection")
            check(review_threads(path) == self.threads, "Wrong comment thread contents")
            return dict(docBlocks=len(self.document), comments=len(self.threads),
                        resolvedComments=len(self.threads), replies=len(self.threads))
        if fmt == "xlsx":
            actual = cells(path)
            for key in self.grid.keys() | actual.keys():
                check(self.grid.get(key) == actual.get(key),
                      f"Cell {key} expected {self.grid.get(key)}, got {actual.get(key)}")
            return dict(sheetCount=1)
        if fmt == "pptx":
            check(read_slides(path) == self.slides, "Slide order, text or notes mismatch")
            return dict(deckSlides=len(self.slides))
        if fmt == "md":
            check(after == self.markdown, "Markdown bytes changed outside the expected append")
            return dict(mdBytes=len(self.markdown))
        check_pdf(before, after, self.angle, self.annotations)
        return dict(pdfPages=1, pdfAnnotations=len(self.annotations), pdfRotation0=self.angle)

    def _docx(self, action, value, marker):
        if action == "append":
            self.document.append([(ch, frozenset()) for ch in marker])
            return [dict(action="ime_start"), dict(action="ime_commit", text=marker)], 1
        if action == "splice":
            # Replacing the same leading grapheme remains meaningful on retries.
            text = f"字{marker}"
            self.document[0][:1] = [(ch, frozenset()) for ch in text]
            return [dict(action="select_text", paragraph=1, start=0, end=1),
                    dict(action="type_text", text=text)], 1
        if action == "review":
            self.threads.append((marker, "回复 " + marker))
            index = len(self.threads)
            return [dict(action="add_comment", paragraph=3, text=marker),
                    dict(action="reply_comment", id=index, text="回复 " + marker),
                    dict(action="resolve_comment", id=index, resolved=True)], 3
        label, tag = (("bold", "b"), ("italic", "i"), ("underline", "u"), ("strike", "strike"))[value % 4]
        start = value % 6
        end = start + 2 + value % 3
        line = self.document[1]
        enable = not all(tag in styles for _, styles in line[start:end])
        line[start:end] = [(ch, styles | {tag} if enable else styles - {tag}) for ch, styles in line[start:end]]
        return [dict(action="select_text", paragraph=2, start=start, end=end),
                dict(action="format_text", style=label)], 1

    def _xlsx(self, action, value, marker):
        n = 10 * self.sequence + value
        grid = self.grid
        commands = []

        def number(key):
            return int(grid[key][1]) if key in grid else 0

        def put(key, val, formula=None):
            grid[key] = ("n", str(val), formula)

        if action == "paste" or (action == "fill" and "B3" not in grid):
            first = f'"{marker}\tA"\t{n}\t{n+1}\t=B3+C3'
            second = f"\t{n+2}\t{n+3}\t=B4+C4"
            commands.append(dict(action="paste_range", row=2, col=0, text=f"{first}\r\n{second}\r\n"))
            grid["A3"] = ("inlineStr", marker + "\tA", None)
            grid["A4"] = (None, None, None)
            for i, key in enumerate(("B3", "C3", "B4", "C4")):
                put(key, n + i)
            for row in (3, 4):
                put(f"D{row}", number(f"B{row}") + number(f"C{row}"), f"B{row}+C{row}")
        if action == "fill":
            self.fill_offset = n
            commands.append(dict(action="fill_range", row=2, col=4, rows=2, cols=2, text=f"=B3+$B$3+{n}"))
        if action == "formula":
            commands.extend([dict(action="set_cell", row=1, col=1, number=str(n)),
                             dict(action="set_cell", row=1, col=6, formula="SUM(B2:B3)")])
            put("B2", n)
        # Recompute previously filled targets when a later paste changes their operands.
        if action == "fill" or "E3" in grid:
            for row in (3, 4):
                for dest, source in (("E", "B"), ("F", "C")):
                    ref = f"{source}{row}"
                    put(f"{dest}{row}", number(ref) + number("B3") + self.fill_offset,
                        f"{ref}+$B$3+{self.fill_offset}")
        if action == "formula" or "G2" in grid:
            put("G2", number("B2") + number("B3"), "SUM(B2:B3)")
        return commands, len(commands)

    def _pptx(self, action, value, marker):
        if action == "slide":
            self.slides.append([[marker], ""])
            return [dict(action="add_slide", text=marker)], 1
        index = value % len(self.slides)
        select = dict(action="select_slide", index=index)
        if action == "notes":
            text = f"讲解 {marker}\n下一页"
            self.slides[index][1] = text
            return [select, dict(action="set_notes", index=index, text=text)], 1
        self.slides[index][0].append(marker)
        return [select, dict(action="type_text", text=marker)], 1

    def _md(self, action, value, marker):
        if action == "ime":
            text = f"- [{'x' if value % 2 else ' '}] {marker} 🌟"
            commands = [dict(action="ime_start"), dict(action="ime_update"), UNDO,
                        dict(action="ime_commit", text=text)]
        elif action == "branch":
            text = f"~~~text\n{marker}\n~~~"
            commands = [dict(action="type_text", text="discarded"), UNDO,
                        dict(action="type_text", text=text), REDO]
        else:
            text = "#" * (value % 6 + 1) + " " + marker
            commands = [dict(action="type_text", text=text)]
        self.markdown += (text + "\n").encode()
        return commands, 1

    def _pdf(self, action, value, marker):
        commands = []
        if action != "rotate":
            text = marker + " 🌟"
            self.annotations.append(text)
            commands.append(dict(action="ime_commit", text=text))
        if action != "annotate":
            delta = (90, -90, 180)[value % 3]
            self.angle = (self.angle + delta) % 360
            commands.append(dict(action="rotate_pdf", delta=delta))
        return commands, len(commands)
