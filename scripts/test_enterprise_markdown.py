"""Negative controls on independent ACL assertions and observed KOffice behavior."""
from pathlib import Path
import tempfile
import unittest

from enterprise_markdown import compare, inputs, inspect_desktop, key, reference


class MarkdownMatrixChecks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with tempfile.TemporaryDirectory() as temp:
            cases, _ = reference(Path(temp))
        cls.cases = {case["id"].split(".")[-1]: case for case in cases}

    def test_extraction_and_shortcut_aliases(self):
        self.assertEqual(len(self.cases), 234)
        self.assertEqual(sum(bool(c["shortcut"]) for c in self.cases.values()), 132)
        self.assertEqual(sum(c["dialog"] for c in self.cases.values()), 18)
        self.assertEqual(self.cases["source-strike-meta-shift-s"]["command"], "strike")
        self.assertEqual(self.cases["split-heading-3-control-alt-3"]["command"], "h3")

    def test_modifiers_and_selection_are_distinct(self):
        steps = inputs(self.cases["source-strike-meta-shift-s"])
        self.assertEqual(steps[-2:], [key("s", 5), key("s", 1)])
        self.assertEqual(steps.count(key("ArrowRight", 4)), 5)
        other = inputs(self.cases["split-heading-3-control-alt-3"])
        self.assertEqual(other[-2], key("3", 10))
        self.assertNotEqual(steps[0], other[0])

    def test_modal_suppresses_saves_and_must_close(self):
        case = self.cases["split-image-cancel"]
        state = dict(mdMode=2, mdPromptOpen=False, saveCount=0, dirty=False, mdBytes=5, contentGen=0)
        self.assertEqual(inputs(case).count(key("s", 1)), 2)
        self.assertEqual(inspect_desktop(case, state, "Alpha"), "dismissed")
        for bad in (dict(mdPromptOpen=True), dict(mdMode=0), dict(contentGen=1),
                    dict(saveCount=1), dict(mdBytes=4), dict(dirty=True)):
            self.assertNotEqual(inspect_desktop(case, {**state, **bad}, "Alpha"), "dismissed")

    def test_saved_content_is_observed_independently(self):
        case = self.cases["visual-save-control-s"]
        state = dict(mdMode=0, mdPromptOpen=False, saveCount=1, dirty=False, mdBytes=9, contentGen=1)
        self.assertEqual(inspect_desktop(case, state, "**Alpha**"), "edited")
        self.assertEqual(inspect_desktop(case, state, "**Bravo**"), "content_mismatch")
        self.assertNotEqual(inspect_desktop(case, dict(state, saveCount=0), "**Alpha**"), "edited")

    def test_exact_whitespace_and_distinct_modes(self):
        observed = ["Alpha", "# Alpha"]
        result = {"accepted": True}
        self.assertEqual(compare(self.cases["source-heading-1-button"], observed, result), "text_match")
        self.assertEqual(compare(self.cases["visual-heading-1-button"], observed, result), "mismatch")
        self.assertEqual(compare(self.cases["source-heading-1-button"], observed, {"accepted": False}),
                         "unsupported")

    def test_missing_intermediate_undo_and_missing_save(self):
        case = self.cases["source-redo-button"]
        self.assertEqual(compare(case, ["Alpha", "**Alpha**"], {"accepted": True}), "mismatch")
        case = self.cases["visual-save-control-s"]
        self.assertEqual(compare(case, ["Alpha", "**Alpha**"], {"accepted": True}), "mismatch")

    def test_save_requires_one_independent_host_write_and_unchanged_history(self):
        for mode, number in (("visual", 0), ("source", 1), ("split", 2)):
            for modifier in ("meta", "control"):
                case = self.cases[f"{mode}-save-{modifier}-s"]
                history = ["Alpha", "**Alpha**", "**Alpha**"]
                observed = dict(accepted=True, callbackCount=1, saved=["**Alpha**"], mode=number,
                                dirtyBefore=True, dirtyAfter=False, saving=False, undoDepth=1, redoDepth=0)
                self.assertEqual(compare(case, history, observed), "save_match")
                for bad in (dict(callbackCount=0), dict(callbackCount=True), dict(callbackCount=2),
                            dict(saved=[]), dict(saved=["Alpha"]), dict(saved=["**Alpha**\n"]),
                            dict(dirtyBefore=False), dict(dirtyAfter=True), dict(saving=True),
                            dict(undoDepth=0), dict(redoDepth=1), dict(mode=(number+1)%3)):
                    self.assertEqual(compare(case, history, {**observed, **bad}), "mismatch")
                self.assertEqual(compare(case, history[:-1], observed), "mismatch")
                self.assertEqual(compare(case, [*history[:-1], "Alpha"], observed), "mismatch")

    def test_table_count_alone_and_unsafe_url_are_not_success(self):
        structure = {"accepted": True, "table": 1}
        case = self.cases["source-table-button"]
        self.assertEqual(compare(case, ["", "| a | b |\n|---|---|\n|  |  |"], structure), "mismatch")
        case = self.cases["split-image-cancel"]
        result = {"accepted": True, "validUrl": True, "alternateUrl": True}
        self.assertEqual(compare(case, ["Alpha"], result), "mismatch")


if __name__ == "__main__":
    unittest.main()
