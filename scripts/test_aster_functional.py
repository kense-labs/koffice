"""Exercise the local and release trace checks on an isolated fixture."""
import copy
import json
from pathlib import Path
import tempfile
import unittest

import aster_catalog
import aster_functional as functional
import gate_ga as ga
import onsite_corpus


class Coverage(unittest.TestCase):
    def test_cli_missing_option_rejection_or_side_effects(self):
        command = "collab create"
        catalog = {"commands": {command: ["--json"]}}
        items = []
        for flag in ("", " --json"):
            for mode in ("valid", "invalid"):
                items.append(dict(name=f"cli/{command}{flag}/{mode}", expected={
                    "argv": (command + flag).split(), "exit": int(mode == "invalid"),
                    "result": {"version": 1}, "effects": {}}))
        row = dict(id="wps.automation", binding=dict(assertions=items))
        functional.bind(row, catalog)
        for missing in ("effects", "result", "exit", "argv"):
            bad = copy.deepcopy(row)
            del bad["binding"]["assertions"][-1]["expected"][missing]
            with self.assertRaises(ValueError):
                functional.bind(bad, catalog)
        items.pop()
        with self.assertRaises(ValueError):
            functional.bind(row, catalog)

    def test_open_only_or_reopen_disagreement(self):
        catalog = aster_catalog.load(ga.ROOT)
        for key, kind in (("wps.desktop", "template"), ("wps.preservation", "extension")):
            items = [dict(name=f"{kind}/{name}", expected=dict(
                surface=surface, before=dict(row=1), after=dict(row=2), independent_reopen=dict(row=2)))
                for name, surface in catalog[kind + "s"].items()]
            row = dict(id=key, binding=dict(assertions=items))
            functional.bind(row, catalog)
            items[-1]["expected"]["independent_reopen"]["row"] = 1
            with self.assertRaises(ValueError):
                functional.bind(row, catalog)
            items.pop()
            with self.assertRaises(ValueError):
                functional.bind(row, catalog)


class Observations(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.scope = "macos"
        self.base = self.root / functional.OUT / "evidence" / self.scope
        self.test = "scripts/test_aster_functional.py"
        self.files = {self.test: ga.hash_file(ga.ROOT / self.test)}
        self.source = ga.canonical(self.files)
        self.candidate = dict(source=self.source, id="a" * 64, builds={self.scope: dict(artifact="b" * 64)})

    def trace(self, key, steps, binding, values, **extra):
        base = self.base / "observations" / key
        base.mkdir(parents=True, exist_ok=True)
        assertions = []
        for n, (item, data) in enumerate(zip(binding["assertions"], values), 1):
            (base / str(n)).write_bytes(data)
            assertions.append(dict(name=item["name"], observed_sha256=ga.digest(data)))
        trace = dict(id=key, source=self.source, scope=self.scope, candidate=self.candidate["id"],
                     artifact=self.candidate["builds"][self.scope]["artifact"], status="passed",
                     test=self.test, test_sha256=self.files[self.test], steps=steps, assertions=assertions,
                     binding_sha256=ga.canonical(binding), **extra)
        path = self.base / "traces" / (key + ".json")
        path.parent.mkdir(exist_ok=True)
        path.write_bytes(json.dumps(trace).encode())

    def run_case(self, row):
        entry = dict(row, owner="test", stage={self.scope: "mapped"}, required=[self.scope])
        rows = {row["id"]: entry}
        result = functional.check_local(self.root, self.scope, self.candidate, self.files, rows)
        return result[row["id"]]["stage"]

    def test_reordered_or_partial_scenario_cannot_pass(self):
        catalog = aster_catalog.load(ga.ROOT)
        key, scenario = next(iter(catalog["scenarios"].items()))
        obs = [dict(value=i) for i in range(len(scenario["assertions"]))]
        assertions = [dict(name=name, expected=item) for name, item in zip(scenario["assertions"], obs)]
        row = dict(id=key, binding=dict(test=self.test, assertions=assertions))
        functional.bind(row, catalog)
        steps = scenario["steps"]
        data = [json.dumps(v).encode() for v in obs]
        for seq, window, result in [(steps, True, "observed"), (steps[:-1], True, "mapped"),
                                    (steps[::-1], True, "mapped"), (steps, False, "mapped")]:
            self.trace(key, seq, row["binding"], data, driver="native", real_window=window)
            self.assertEqual(self.run_case(row), result)
        assertions.pop()
        with self.assertRaises(ValueError):
            functional.bind(row, catalog)

    def test_no_public_paths_or_per_file_hashes(self):
        key = "wps.interchange"
        row = dict(id=key, binding=dict(test=self.test, assertions=[dict(name="site", rule=key)]))
        counts = dict.fromkeys(ga.REQUIRED_FORMATS, 100)
        counts["other"] = 2000 - sum(counts.values())
        summary = dict(source=self.source, scope=self.scope, candidate=self.candidate["id"], artifact="b"*64,
                       gate=onsite_corpus.GATE, validator_version=1, rule=key, counts=counts, distinct_samples=2000)
        steps = ["onsite-verify", "independent-reopen", "aggregate"]
        public = onsite_corpus.encode_summary(summary)
        self.trace(key, steps, row["binding"], [public])
        self.assertEqual(self.run_case(row), "observed")
        for payload in (public + b"\n", onsite_corpus.encode_summary(dict(summary, samples={})),
                        onsite_corpus.encode_summary(dict(summary, artifact="c"*64))):
            self.trace(key, steps, row["binding"], [payload])
            self.assertEqual(self.run_case(row), "mapped")
        self.trace(key, steps, row["binding"], [public], file="private")
        self.assertEqual(self.run_case(row), "mapped")
        self.trace(key, steps + ["private-file.docx"], row["binding"], [public])
        self.assertEqual(self.run_case(row), "mapped")


if __name__ == "__main__":
    unittest.main()
