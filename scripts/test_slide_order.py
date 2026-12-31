"""Exercise the presentation editor and verify saved slide and notes owners in both readers."""
import argparse
from pathlib import Path
import json
import posixpath
import subprocess
import tempfile
import unittest
from xml.etree import ElementTree as ET
from zipfile import ZipFile

from test_aster_annotations import small_png
from test_aster_cell_styles import invoke
from test_aster_sheet_copy import read
from test_aster_slide_arrange import order
from toolchain import ROOT, aster_office_baseline

SAVE = dict(action="save")
UNDO = dict(action="shortcut", key="z", mods=1)
REDO = dict(action="shortcut", key="z", mods=3)
DUP = dict(action="duplicate_slide")
COPY = dict(action="copy_slide")
CUT = dict(action="cut_slide")
PASTE = dict(action="paste_slide")
DEL = dict(action="delete_slide")
FIRST = "KOffice Deck 1"
LAST = "演示文稿第 1 页"
R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"


def click(x, y=64):
    return dict(action="input", type="click", x=x, y=y)


def pointer(kind, y, x=72):
    return dict(action="input", type=kind, x=x, y=y)


def key(name, mods=0):
    return dict(action="input", type="key", key=name, mods=mods)


def select(index):
    return dict(action="select_slide", index=index)


def linked(parts, source, role):
    folder, name = posixpath.split(source)
    rels = ET.fromstring(parts[posixpath.join(folder, "_rels", name+".rels")])
    matches = [r for r in rels if r.get("Type") == f"{R}/{role}"]
    if len(matches) != 1:
        raise ValueError((source, role, len(matches)))
    return posixpath.normpath(posixpath.join(folder, matches[0].get("Target"))).lstrip("/")


def pack(file, parts):
    with ZipFile(file, "w") as book:
        for name, data in parts.items():
            book.writestr(name, data)


class SlideOrder(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(prefix="KOffice 演示 ")
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.file = self.folder/"多 页.pptx"
        self.source = (ROOT/"verification/fixtures/pptx/deck_01.pptx").read_bytes()
        self.file.write_bytes(self.source)

    def desktop(self, *actions, also=None, reject=None, size=(1280, 800)):
        script = self.folder/"steps.json"
        script.write_text(json.dumps(actions, ensure_ascii=False), encoding="utf-8")
        args = [APP, "--open", self.file]
        if also:
            args.extend(["--open", also])
        result = subprocess.run([*args, "--width", str(size[0]), "--height", str(size[1]), "--script", script, "--json"],
                                capture_output=True, cwd=self.folder, timeout=30)
        if reject is not None:
            self.assertEqual(result.returncode, 1, result.stdout)
            error = json.loads(result.stdout)["error"]
            self.assertEqual(error["code"], "use.office.script_failed")
            self.assertEqual(error["details"]["stepIndex"], reject)
            return
        self.assertEqual(result.returncode, 0, result.stdout or result.stderr)
        return json.loads(result.stdout)["data"]

    def check_saved(self, state, selected, texts):
        self.assertFalse(state["dirty"])
        self.assertEqual((state["deckSlides"], state["activeSlide"]), (len(texts), selected))
        self.assertEqual(self.desktop()["deckSlides"], len(texts))
        parts = read(self.file)
        slides = order(parts)
        self.assertEqual(len(slides), len(texts))
        self.assertEqual(len({item[0] for item in slides}), len(slides))
        self.assertEqual(len({item[1] for item in slides}), len(slides))
        self.assertEqual([item[2][0][-1][0] for item in slides], texts)
        for reader in (ASTER, APP):
            self.assertTrue(invoke(reader, "validate", self.file)["valid"])
            for index, text in enumerate(texts, 1):
                self.assertEqual(invoke(reader, "get", self.file, f"/slide[{index}]/shape[1]")["node"]["text"], text)
        return parts

    def test_duplicate_is_inserted_after_the_active_slide(self):
        for duplicate in (click(244), key("d", 1), key("d", 2), dict(action="shortcut", key="D"), DUP):
            with self.subTest(duplicate=duplicate):
                self.file.write_bytes(self.source)
                before = read(self.file)
                after = self.check_saved(self.desktop(duplicate, SAVE), 1, [FIRST, FIRST, LAST])
                first, second, last = [p for _, p, _ in order(after)]
                self.assertEqual(after[first], before[first])
                self.assertEqual(after[second], before[first])
                self.assertEqual(after[last], before[last])
                self.assertEqual(linked(after, first, "slideLayout"), linked(after, second, "slideLayout"))

    def test_delete_keeps_a_neighbor_and_the_last_slide(self):
        for action in (click(311), key("Delete"), key("Backspace"), DEL):
            with self.subTest(action=action):
                self.file.write_bytes(self.source)
                self.check_saved(self.desktop(action, SAVE), 0, [LAST])
                once = self.file.read_bytes()
                self.desktop(DEL, SAVE, reject=0)
                self.assertEqual(self.file.read_bytes(), once)
                self.assertEqual(self.desktop(click(311), key("Delete"))["undoDepth"], 0)
        self.file.write_bytes(self.source)
        self.check_saved(self.desktop(select(1), DEL, SAVE), 0, [FIRST])

    def test_move_selects_destination_and_undo_crosses_save(self):
        move = dict(action="move_slide", index=1)
        self.check_saved(self.desktop(move, SAVE), 1, [LAST, FIRST])
        self.file.write_bytes(self.source)
        self.check_saved(self.desktop(move, SAVE, UNDO, SAVE), 0, [FIRST, LAST])
        self.assertEqual(self.file.read_bytes(), self.source)
        self.check_saved(self.desktop(move, UNDO, REDO, DUP, UNDO, SAVE), 1, [LAST, FIRST])
        before = self.file.read_bytes()
        self.desktop(dict(action="move_slide", index=2), SAVE, reject=0)
        self.assertEqual(self.file.read_bytes(), before)
        self.assertEqual(self.desktop(dict(action="move_slide", index=0))["undoDepth"], 0)

    def test_copy_and_cut_paste_after_the_current_slide(self):
        for copy, cut, paste in [(COPY, CUT, PASTE), (click(391), click(449), click(507)),
                                  (key("c", 1), key("x", 1), key("v", 1)),
                                  (key("C", 2), key("X", 2), key("V", 2))]:
            with self.subTest(copy=copy):
                self.file.write_bytes(self.source)
                state = self.desktop(copy, select(1), paste, SAVE)
                self.check_saved(state, 2, [FIRST, LAST, FIRST])
                self.assertEqual(state["undoDepth"], 1)
                self.file.write_bytes(self.source)
                state = self.desktop(cut, paste, SAVE)
                self.check_saved(state, 1, [LAST, FIRST])
                self.assertEqual(state["undoDepth"], 2)

    def test_paste_uses_the_snapshot_and_undo_keeps_the_right_copy(self):
        note = dict(action="set_notes", text="Original <🌍>")
        updated = dict(action="set_notes", text="Changed")
        selected = self.desktop(note, COPY, updated, select(1), PASTE, PASTE, select(1), COPY,
                                PASTE, SAVE, UNDO, UNDO, REDO, REDO, SAVE)
        parts = self.check_saved(selected, 2, [FIRST, LAST, LAST, FIRST, FIRST])
        slides = [p for _, p, _ in order(parts)]
        owners = [linked(parts, slides[index], "notesSlide") for index in (0, 3, 4)]
        self.assertEqual(len(set(owners)), 3)
        for i, name in [(0, updated["text"]), (3, note["text"]), (4, note["text"])]:
            for reader in (ASTER, APP):
                data = invoke(reader, "get", self.file, f"/slide[{i+1}]/notes")
                self.assertEqual(data["node"]["text"], name)
        for i, path in zip((0, 3, 4), owners):
            self.assertEqual(linked(parts, path, "slide"), slides[i])

    def test_cut_and_undo_retain_image_data_and_the_original_note(self):
        image = self.folder/"共用.png"
        image.write_bytes(small_png())
        added = invoke(ASTER, "add", self.file, "/slide[1]", "--type", "picture", "--input", image,
                       "--name", "Snapshot", "--width", "42", "--height", "32")
        media = added["createdImage"]["part"].lstrip("/")
        state = self.desktop(dict(action="set_notes", text="保留"), CUT, SAVE, PASTE, UNDO, REDO, SAVE)
        parts = self.check_saved(state, 1, [LAST, FIRST])
        slide = order(parts)[1][1]
        self.assertEqual(linked(parts, slide, "image"), media)
        self.assertEqual(parts[media], image.read_bytes())
        self.assertEqual(invoke(ASTER, "get", self.file, "/slide[2]/notes")["node"]["text"], "保留")

    def test_cross_tab_paste_requires_matching_resources(self):
        other = self.folder/"同 模板.pptx"
        other.write_bytes(self.source)

        def go(n):
            return dict(action="switch_tab", index=n)

        actions = [go(1), select(1), COPY, go(0), PASTE, SAVE]
        self.check_saved(self.desktop(*actions, also=other), 1, [FIRST, LAST, LAST])
        self.assertEqual(other.read_bytes(), self.source)
        parts = read(other)
        layout = linked(parts, order(parts)[1][1], "slideLayout")
        parts[layout] += b"<!-- different layout -->"
        pack(other, parts)
        self.file.write_bytes(self.source)
        original = other.read_bytes()
        self.desktop(*actions, also=other, reject=4)
        self.assertEqual(self.file.read_bytes(), self.source)
        self.assertEqual(other.read_bytes(), original)

    def test_empty_clipboard_and_cut_last_page_cannot_write(self):
        self.desktop(PASTE, SAVE, reject=0)
        self.assertEqual(self.desktop(click(507), key("v", 1))["undoDepth"], 0)
        self.assertEqual(self.desktop(COPY, COPY)["undoDepth"], 0)
        self.assertEqual(self.file.read_bytes(), self.source)
        self.desktop(DEL, SAVE)
        left = self.file.read_bytes()
        self.desktop(CUT, SAVE, reject=0)
        self.assertEqual(self.desktop(click(449), key("x", 1))["undoDepth"], 0)
        self.assertEqual(self.file.read_bytes(), left)

    def test_drag_to_a_new_slot_cancel_and_drop_outside_the_rail(self):
        drag = [pointer("mousedown", 170), pointer("move", 276)]
        release = pointer("mouseup", 276)
        for actions in [(*drag, key("Escape"), release), (*drag, pointer("mouseup", 276, 410)),
                        (click(72, 170), drag[1], release), (drag[0], release)]:
            with self.subTest(actions=actions):
                self.file.write_bytes(self.source)
                state = self.desktop(*actions, SAVE)
                self.assertEqual((state["activeSlide"], state["undoDepth"]), (0, 0))
                self.assertEqual(self.file.read_bytes(), self.source)
        self.file.write_bytes(self.source)
        self.check_saved(self.desktop(*drag, release, SAVE), 1, [LAST, FIRST])
        self.check_saved(self.desktop(pointer("mousedown", 270), pointer("move", 140),
                                      pointer("mouseup", 140), SAVE), 0, [FIRST, LAST])

    def test_long_rail_reveals_keyboard_selection_and_scrolls_without_selecting(self):
        pages = [dict(action="add_slide", text=f"slide {n}") for n in range(8)]
        upwards = dict(pointer("wheel", 166), deltaY=37)
        for actions, active, first in [
            ([], 9, 4), ([upwards], 9, 3), ([upwards, click(72, 166)], 3, 3),
            ([key("Home")], 0, 0), ([select(0), key("End")], 9, 4),
            ([select(0), key("ArrowDown")], 1, 0), ([select(1), key("ArrowUp")], 0, 0),
            ([select(1), key("ArrowRight"), key("ArrowLeft")], 1, 1),
        ]:
            with self.subTest(actions=actions):
                state = self.desktop(*pages, *actions)
                self.assertEqual((state["activeSlide"], state["firstVisibleSlide"]), (active, first))
                self.assertEqual((state["deckSlides"], state["undoDepth"]), (10, 8))
        self.assertEqual(self.file.read_bytes(), self.source)

    def test_sorter_uses_the_same_keys_drag_and_save_order_as_the_rail(self):
        sorter = dict(action="set_slide_view", mode="sorter")
        state = self.desktop(click(1068, 785), click(370, 190))
        self.assertEqual((state["slideView"], state["activeSlide"], state["dirty"]), ("sorter", 1, False))
        self.assertFalse(state["notesFocused"])
        selected = self.desktop(sorter, key("ArrowRight"), key("Enter"))
        self.assertEqual((selected["slideView"], selected["activeSlide"], selected["undoDepth"]), ("normal", 1, 0))
        state = self.desktop(sorter, pointer("mousedown", 190), pointer("move", 190, 599),
                             pointer("mouseup", 190, 599), UNDO, REDO, SAVE)
        self.assertEqual(state["slideView"], "sorter")
        self.check_saved(state, 1, [LAST, FIRST])
        self.assertEqual(self.desktop(sorter, click(1041, 785))["slideView"], "normal")

    def test_sorter_reveals_offscreen_slides_and_is_local_to_the_tab(self):
        pages = [dict(action="add_slide", text=f"Slide {n}") for n in range(14)]
        sorter = dict(action="set_slide_view", mode="sorter")
        last = self.desktop(*pages, sorter)
        self.assertEqual((last["activeSlide"], last["firstVisibleSlide"]), (15, 4))
        wheel = dict(pointer("wheel", 190), deltaY=17)
        state = self.desktop(*pages, sorter, wheel, click(95, 195))
        self.assertEqual((state["activeSlide"], state["firstVisibleSlide"]), (0, 0))
        self.assertEqual((state["deckSlides"], state["undoDepth"]), (16, 14))
        other = self.folder/"另一份.pptx"
        other.write_bytes(self.source)
        left = dict(action="switch_tab", index=0)
        right = dict(action="switch_tab", index=1)
        self.assertEqual(self.desktop(left, sorter, right, also=other)["slideView"], "normal")
        self.assertEqual(self.desktop(left, sorter, right, left, also=other)["slideView"], "sorter")
        self.assertEqual(self.file.read_bytes(), self.source)
        self.assertEqual(other.read_bytes(), self.source)

    def test_narrow_slide_button_opens_a_grid_and_zoom_stays_accessible(self):
        size = (375, 812)
        base = self.desktop(size=size)
        selected = self.desktop(click(35, 137), click(235, 172), size=size)
        self.assertEqual((selected["slideView"], selected["activeSlide"]), ("sorter", 1))
        state = self.desktop(click(188, 796), click(235, 172), click(161, 796), click(356, 799), size=size)
        self.assertEqual((state["slideView"], state["activeSlide"]), ("normal", 1))
        self.assertEqual(state["zoomPct"], base["zoomPct"] + 10)
        self.assertFalse(state["dirty"])

    def test_view_and_clipboard_discovery_validate_before_the_first_save(self):
        schema = invoke(APP, "schema", "desktop")["scriptSchema"]["items"]["oneOf"]
        actions = {s["properties"]["action"]["const"]: s for s in schema}
        self.assertEqual(actions["set_slide_view"]["properties"]["mode"]["enum"], ["normal", "sorter", "slideshow", "presenter"])
        for action in (COPY, CUT, PASTE, DEL, DUP):
            self.assertIn(action["action"], actions)
        self.desktop(DEL, SAVE, dict(action="set_slide_view", mode="other"), reject=2)
        self.assertEqual(self.file.read_bytes(), self.source)

    def test_add_button_is_limited_to_its_drawn_bounds(self):
        state = self.desktop(click(11, 332), click(72, 355))
        self.assertEqual((state["deckSlides"], state["undoDepth"]), (2, 0))
        created = self.desktop(click(72, 327), SAVE)
        self.assertEqual((created["deckSlides"], created["activeSlide"]), (3, 2))
        self.assertEqual(self.desktop()["deckSlides"], 3)

    def test_notes_have_separate_owners_after_reorder_and_delete(self):
        source = "第一页 🗒"
        copy = "副本 & <2>"
        state = self.desktop(dict(action="set_notes", text=source), DUP, dict(action="set_notes", text=copy),
                             dict(action="move_slide", index=2), SAVE)
        parts = self.check_saved(state, 2, [FIRST, LAST, FIRST])
        pages = [p for _, p, _ in order(parts)]
        notes = []
        for index, text in [(0, source), (2, copy)]:
            path = linked(parts, pages[index], "notesSlide")
            self.assertEqual(linked(parts, path, "slide"), pages[index])
            notes.append(path)
            for reader in (ASTER, APP):
                self.assertEqual(invoke(reader, "get", self.file, f"/slide[{index+1}]/notes")["node"]["text"], text)
        self.assertNotEqual(*notes)
        self.assertEqual(linked(parts, notes[0], "notesMaster"), linked(parts, notes[1], "notesMaster"))
        result = self.check_saved(self.desktop(select(2), DEL, UNDO, REDO, SAVE), 1, [FIRST, LAST])
        self.assertNotIn(notes[1], result)
        self.assertEqual(result[notes[0]], parts[notes[0]])

    def test_tabs_replay_their_own_uncommitted_order(self):
        other = self.folder/"另一份.pptx"
        other.write_bytes(self.source)
        state = self.desktop(dict(action="switch_tab", index=0), select(1), DUP,
                             dict(action="switch_tab", index=1), DEL,
                             dict(action="switch_tab", index=0), UNDO, REDO, SAVE, also=other)
        self.check_saved(state, 2, [FIRST, LAST, LAST])
        self.assertEqual(other.read_bytes(), self.source)

    def test_shared_image_survives_deleting_the_original_slide(self):
        image = self.folder/"图 片.png"
        image.write_bytes(small_png())
        image_info = invoke(ASTER, "add", self.file, "/slide[1]", "--type", "picture", "--input", image,
                            "--name", "图 & 例", "--alt", "Chart <A>", "--width", "96", "--height", "48")
        media = image_info["createdImage"]["part"].lstrip("/")
        before = read(self.file)
        result = self.check_saved(self.desktop(DUP, SAVE), 1, [FIRST, FIRST, LAST])
        first, copy, _ = [p for _, p, _ in order(result)]
        self.assertEqual(result[copy], before[first])
        self.assertEqual(linked(result, first, "image"), media)
        self.assertEqual(linked(result, copy, "image"), media)
        after = self.check_saved(self.desktop(DEL, SAVE), 0, [FIRST, LAST])
        self.assertNotIn(first, after)
        self.assertEqual(after[media], image.read_bytes())
        self.assertEqual(linked(after, copy, "image"), media)

    def test_delete_key_in_speaker_notes_does_not_delete_a_slide(self):
        state = self.desktop(dict(action="set_notes", text="Notes 🗒"), click(405, 709), key("Backspace"), SAVE)
        self.check_saved(state, 0, [FIRST, LAST])
        self.assertEqual(invoke(ASTER, "get", self.file, "/slide[1]/notes")["node"]["text"], "Notes ")

    def test_unknown_ownership_or_ambiguous_action_cannot_overwrite_the_deck(self):
        data = read(self.file)
        rels = "ppt/slides/_rels/slide1.xml.rels"
        data[rels] = data[rels].replace(b"</Relationships>",
            b'<Relationship Id="rId20" Type="urn:unknown/notesSlide" Target="../slides/slide2.xml"/></Relationships>')
        pack(self.file, data)
        before = self.file.read_bytes()
        for action in [DUP, COPY, CUT, dict(action="move_slide"), dict(action="delete_slide", index=1)]:
            self.desktop(action, SAVE, reject=0)
            self.assertEqual(self.file.read_bytes(), before)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    APP = args.app.resolve(strict=True)
    ASTER = Path(args.aster or aster_office_baseline()).resolve(strict=True)
    unittest.main(argv=["test_slide_order"])
