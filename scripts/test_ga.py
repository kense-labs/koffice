"""GA negative controls. No test receipt or signing key enters the project."""
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import unittest
from unittest import mock

import enterprise_candidate as rc
import enterprise_cli as cli_cases
import enterprise_promote as release
import gate_ga as ga


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else json.dumps(data).encode())


def inputs(root):
    coverage = "verification/ga/coverage.json"
    registry = ga.parse((ga.ROOT / coverage).read_bytes())
    for path in ("k.lock", "k.kcl", ".kact/products.json", "justfile", "verification/baseline/office.json",
                 "verification/baseline/functional.json", "verification/ga/requirements.json", coverage, ga.LEDGER_SQL, "sdk/include/koffice.h",
                 "packages/koffice_sdk/runtime.k",
                 *registry["partial_tests"], *(b["test"] for b in registry["bindings"].values())):
        write(root / path, (ga.ROOT / path).read_bytes())


def key_pair(root, name):
    private = root / f"temporary-{name}.pem"
    public = root / "verification/ga" / (name + ".pem")
    public.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["openssl", "genrsa", "-out", private, "2048"], capture_output=True, check=True)
    subprocess.run(["openssl", "rsa", "-in", private, "-pubout", "-out", public], capture_output=True, check=True)
    return private, ga.hash_file(public)


def sign_file(private, path):
    subprocess.run(["openssl", "dgst", "-sha256", "-sign", private, "-out", path.with_suffix(".sig"), path],
                   check=True, capture_output=True)


class Matrix(unittest.TestCase):
    def test_exact_counts_and_platforms(self):
        rows = ga.inventory(ga.ROOT)
        counts = ga.Counter(row["group"] for row in rows.values())
        self.assertEqual(dict(counts), dict(scenario=278, cli=29, mcp=23, wps=17, sdk=10, enterprise=8))
        self.assertEqual(sum(len(row["required"]) for row in rows.values()), 1079)
        self.assertEqual(rows["cli.get"]["required"], list(ga.PLATFORMS))
        self.assertEqual(rows["enterprise.capacity"]["required"], ["enterprise"])
        self.assertTrue(all(row["owner"] for row in rows.values()))
        self.assertEqual(rows["sdk.formal"]["stage"]["macos"], "mapped")
        self.assertIn("scripts/gate_ab_cli_mcp.py", rows["cli.get"]["partial_tests"])
        self.assertTrue(all(not row["verified"] for row in rows.values()))

    def test_motion_mapping_does_not_promote_injected_preferences_to_verification(self):
        cases = {"scenario.controls-journeys.dialog-motion-lifetime": "no-preference",
                 "scenario.controls-reduced-motion.dialog-reduced-motion-lifetime": "reduce"}
        rows = ga.inventory(ga.ROOT)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            inputs(root)
            path = root / "verification/ga/coverage.json"
            registry = ga.parse(path.read_bytes())
            for key, value in cases.items():
                row = rows[key]
                self.assertEqual(row["binding"]["test"], "scripts/aster_appkit_contracts.py")
                self.assertEqual(row["binding"]["assertions"][0]["expected"]["value"], value)
                self.assertEqual(row["stage"], dict.fromkeys(ga.PLATFORMS, "mapped"))
                self.assertFalse(row["verified"])
                del registry["bindings"][key]
            write(path, registry)
            injected = ga.inventory(root)
            for key in cases:
                self.assertIn("tests/sheet_format_dialog_test.k", injected[key]["partial_tests"])
                self.assertEqual(injected[key]["stage"], dict.fromkeys(ga.PLATFORMS, "partial"))
                self.assertFalse(injected[key]["verified"])

    def test_deployment_sources_and_local_ledger_never_authorize(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            inputs(root)
            write(root / "verification/ga/authorities.json", dict.fromkeys(ga.SCOPES))
            files = ga.sources(root)
            self.assertEqual(files[ga.LEDGER_SQL], ga.hash_file(ga.ROOT / ga.LEDGER_SQL))
            checks = ["postgres16", "tenant_scope", "no_direct_dml", "transaction_rollback", "competing_writes",
                      "restart_receipt", "contiguous_revisions", "audit_atomicity", "redacted_owner_audit"]
            report = dict(gate="enterprise-postgres", ok=True, sdk_connected=False, object_store_connected=False,
                          network="none", server_version="160016", image="sha256:" + "0"*64, tests=checks,
                          inputs={k: files[k] for k in (ga.LEDGER_TEST, ga.LEDGER_SQL)})
            write(root / ga.LEDGER_REPORT, report)

            def persistence():
                status = ga.assess(root, diagnostics=True)
                self.assertEqual(status["missing_receipts"], 1079)
                item = next(x for x in status["matrix"] if x["id"] == "enterprise.persistence")
                self.assertIn(ga.LEDGER_TEST, item["partial_tests"])
                self.assertEqual(item["stage"], {"enterprise": "partial"})
                return item

            self.assertTrue(persistence()["local_postgres"]["diagnostic_only"])
            for patch in (dict(tests=checks[:-1]), dict(server_version="150001"), dict(sdk_connected=True)):
                write(root / ga.LEDGER_REPORT, dict(report, **patch))
                self.assertIn("local_postgres_error", persistence())
            write(root / ga.LEDGER_REPORT, report)
            for name in (ga.LEDGER_SQL, ga.LEDGER_TEST):
                original = (root / name).read_bytes()
                write(root / name, original + b" changed")
                self.assertNotEqual(ga.canonical(files), ga.canonical(ga.sources(root)))
                self.assertIn("local_postgres_error", persistence())
                write(root / name, original)
            self.assertEqual(files, ga.sources(root))
            write(root / "deploy/offline/config.yaml", b"mode: isolated")
            self.assertIn("deploy/offline/config.yaml", ga.sources(root))
            (root / "deploy/linked.sql").symlink_to(root / ga.LEDGER_SQL)
            with self.assertRaises(ValueError):
                ga.sources(root)

    def test_owner_conflict_unbound_metric_and_bad_test(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            inputs(root)
            path = root / "verification/ga/coverage.json"
            data = ga.parse(path.read_bytes())
            for section, entry in (("owners", {"overlap": ["sdk.*"]}),
                                   ("bindings", {"unknown": {}}),
                                   ("bindings", {"sdk.native": dict(test="scripts/gate_sdk.py",
                                                                      assertions=[dict(name="fake", expected={"a": 1})])}),
                                   ("partial_tests", {"scripts/missing.py": ["sdk.runtime"]})):
                with self.subTest(section=section):
                    write(path, {**data, section: {**data[section], **entry}})
                    with self.assertRaises(ValueError):
                        ga.inventory(root)

    def test_duplicate_and_omitted_inventory(self):
        with self.assertRaises(ValueError):
            ga.parse(b'{"cli.get": 1, "cli.get": 2}')
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            office = Path("verification/baseline/office.json")
            manual = Path("verification/ga/requirements.json")
            for rel in (office, manual):
                write(root / rel, (ga.ROOT / rel).read_bytes())
            for rel, group in ((office, "commands"), (manual, "enterprise")):
                src = (ga.ROOT / rel).read_bytes()
                altered = json.loads(src)
                del altered[group][next(iter(altered[group])) if rel == manual else 0]
                write(root / rel, altered)
                with self.assertRaises(ValueError):
                    ga.inventory(root)
                write(root / rel, src)

    def test_report_only_never_authorizes_even_if_all_checks_pass(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            ga.dashboard({"gate": "ga", "ok": True}, root)
            self.assertEqual(ga.parse((root / ga.OUT / "report.json").read_bytes()),
                             {"gate": "ga-readiness", "ok": False, "diagnostic_only": True})

    def test_dashboard_and_fake_indexes_cannot_replace_credentials(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            inputs(root)
            write(root / "verification/ga/authorities.json", dict.fromkeys(ga.SCOPES))
            write(root / ga.OUT / "report.json", {"gate": "ga", "ok": True})
            for scope in ga.SCOPES:
                write(root / ga.OUT / "evidence" / scope / "index.json", {"ok": True})
            result = ga.assess(root)
            self.assertFalse(result["ok"])
            self.assertEqual(result["missing_receipts"], 1079)
            self.assertTrue(all(scope["errors"] for scope in result["scopes"].values()))

    def test_capacity_and_recovery(self):
        for key, (low, high) in ga.LIMITS.items():
            good = dict(low, **high)
            ga.check_metrics(key, good)
            for name, v in good.items():
                for bad in (v - 1 if name in low else v + 1, True, float("nan"), -1):
                    with self.subTest(key=key, name=name, value=bad), self.assertRaises(ValueError):
                        ga.check_metrics(key, dict(good, **{name: bad}))

    def test_three_pilots_and_no_severe_defects(self):
        pilots = [dict(host_sha256=f"{n:064x}", consecutive_days=30, sessions=2000, crashes=1) for n in range(3)]
        good = dict(pilots=pilots, open_p0=0, open_p1=0)
        ga.check_details("enterprise.support", good)
        for patch in (dict(open_p1=1), dict(pilots=pilots[:2]), dict(pilots=pilots[:2]+pilots[:1]),
                      dict(pilots=pilots[:2]+[dict(pilots[2], consecutive_days=29)]),
                      dict(pilots=pilots[:2]+[dict(pilots[2], crashes=2)])):
            with self.assertRaises(ValueError):
                ga.check_details("enterprise.support", dict(good, **patch))

    def test_offline_and_five_individual_native_replays(self):
        good = dict(installed=True, upgraded=True, rolled_back=True)
        data = dict(private_cloud=good, offline=dict(good, external_network=False))
        ga.check_details("enterprise.private-deployment", data)
        data["offline"]["external_network"] = True
        with self.assertRaises(ValueError):
            ga.check_details("enterprise.private-deployment", data)
        walks = {k: dict(steps=100000, replayed=100000, driver="bombadil", real_window=True,
                         digest=ga.digest(k.encode()), replay_digest=ga.digest(k.encode())) for k in ga.EDITORS}
        ga.check_details("sdk.native", walks)
        for change in (dict(steps=10000, replayed=10000), dict(replayed=99999), dict(real_window=False),
                       dict(replay_digest="f"*64)):
            with self.assertRaises(ValueError):
                ga.check_details("sdk.native", dict(walks, pdf=dict(walks["pdf"], **change)))

    def test_independent_native_sequence_and_replay(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            target = {"id": "c"*64, "builds": {"windows": {"artifact": "d"*64}}}
            events = [dict(seq=i, format="pdf", scope="windows", candidate=target["id"],
                           artifact=target["builds"]["windows"]["artifact"], action="rotate",
                           args={"page": i}, state_sha256=ga.digest(str(i).encode())) for i in (1, 2)]
            digest = hashlib.sha256(b"".join(bytes.fromhex(ga.canonical(e)) for e in events)).hexdigest()
            record = dict(steps=2, digest=digest)
            for phase in ("walk", "replay"):
                lines = b"".join(json.dumps(dict(e, phase=phase)).encode() + b"\n" for e in events)
                write(root / f"pdf-{phase}.jsonl", lines)
                record[phase + "_sha256"] = ga.digest(lines)
                ga.check_native_trace(root, Path(), "pdf", record, phase, "windows", target)
            for lines in ([dict(events[0], phase="replay")],
                          [dict(e, phase="walk") for e in events],
                          [dict(e, phase="replay", action="other") for e in events],
                          [dict(e, phase="replay", artifact="f"*64) for e in events]):
                raw = b"".join(json.dumps(e).encode() + b"\n" for e in lines)
                write(root / "pdf-replay.jsonl", raw)
                record["replay_sha256"] = ga.digest(raw)
                with self.assertRaises(ValueError):
                    ga.check_native_trace(root, Path(), "pdf", record, "replay", "windows", target)

    def test_formal_reports_bound_to_locks_controls_and_unit_inventory(self):
        from gate_formal import TLC_CONTROLS, DESKTOP_CONTRACTS, DESKTOP_ENTRY, DESKTOP_FILES
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            name = next(name for name, controls in TLC_CONTROLS.items() if controls)
            locked = {name + ext: ga.digest(ext.encode()) for ext in (".cfg", ".tla")}
            write(root / "verification/models.lock", locked)
            for extension in (".cfg", ".tla"):
                write(root / "verification/tla" / (name + extension), extension.encode())
            for filename in ("verification/policy.lock", "k.lock", "k.kcl", "justfile", ".kact/products.json",
                             "packages/koffice_policy/policy.k", *DESKTOP_FILES):
                write(root / filename, b"sample")
            write(root / "tests/sample.k", b"fn test_a() {}")
            files = ga.sources(root)
            model = dict(model=name, distinct_states=1, tla_sha256=locked[name + ".tla"],
                         cfg_sha256=locked[name + ".cfg"], negative_controls=[v[2] for v in TLC_CONTROLS[name]])
            smt = dict(lock_sha256=ga.digest(b"sample"), policy_sha256=ga.digest(b"sample"),
                       cert_verified=True, freeze_ok=True, obligations_verified=119, z3_replayed=119)
            unit = dict(gate="unit", ok=True, passed=1, failed=0, declared=["tests/sample.k::test_a"],
                        k_lock_sha256=files["k.lock"])
            builtin = dict(compiler="test", solver="builtin", entry=DESKTOP_ENTRY, total=233,
                           sources={p: files[p] for p in DESKTOP_FILES},
                           verified={k: v.split() for k, (_, v) in DESKTOP_CONTRACTS.items()})
            report = dict(formal=dict(gate="formal", ok=True, smt=smt, builtin=builtin, tla=[model]), unit=unit)
            ga.check_formal(root, files, report)
            for obj, key, value in ((builtin, "verified", {}), (builtin, "total", 119),
                                    (builtin["sources"], DESKTOP_ENTRY, "0"*64), (builtin, "solver", "other"),
                                    (unit, "passed", 0), (unit, "declared", []), (model, "negative_controls", []),
                                    (model, "cfg_sha256", "0"*64), (smt, "z3_replayed", 0)):
                with mock.patch.dict(obj, {key: value}), self.assertRaises(ValueError):
                    ga.check_formal(root, files, report)

    def test_real_samples_by_format(self):
        kinds = sorted(ga.REQUIRED_FORMATS)
        files = {f"{n:064x}": dict(licensed=True, real=True, sanitized=True, independent_reopen=True,
                                  output_sha256=f"{n+1:064x}", format=kinds[n % len(kinds)]) for n in range(2000)}
        ga.check_details("wps.interchange", {"samples": files})
        for item in files.values():
            if item["format"] == "et":
                item["format"] = "xlsx"
        with self.assertRaises(ValueError):
            ga.check_details("wps.interchange", {"samples": files})


class NativeSessions(unittest.TestCase):
    """Synthetic signed traces exist only inside the test's temporary directory."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.candidate = dict(id=ga.digest(b"synthetic candidate"), builds={
            scope: {"artifact": ga.digest(scope.encode())} for scope in ga.PLATFORMS})
        self.base = ga.OUT / "evidence/linux/observations/sdk.native"

    def fixtures(self, scope="linux", *, patch=None, label_steps=2):
        data = dict(target="linux-x64", sessions={}) if scope == "linux" else {}
        for seed, backend in enumerate(ga.LINUX_BACKENDS if scope == "linux" else (None,), 1):
            formats, identity = data, {}
            folder = self.root / ga.OUT / "evidence" / scope / "observations/sdk.native"
            if backend:
                session = dict(session_id=ga.digest(backend.encode()), seed=seed, formats={})
                data["sessions"][backend] = session
                formats = session["formats"]
                folder /= backend
                identity = dict(target=data["target"], backend=backend, session_id=session["session_id"], seed=seed)
            for kind in ga.EDITORS:
                record = dict(steps=label_steps, replayed=label_steps, real_window=True, driver="bombadil")
                for phase in ("walk", "replay"):
                    raw, h = bytearray(), hashlib.sha256()
                    for i in (1, 2):
                        event = dict(seq=i, format=kind, scope=scope, candidate=self.candidate["id"],
                                     artifact=self.candidate["builds"][scope]["artifact"], action="native." + kind,
                                     args=dict(index=i, x=seed*50), state_sha256=ga.digest(f"{kind}-{seed}-{i}".encode()),
                                     **identity)
                        if patch and backend == "wayland" and kind == "pdf":
                            patch(event, phase)
                        h.update(bytes.fromhex(ga.canonical(event)))
                        raw.extend(json.dumps(dict(event, phase=phase)).encode() + b"\n")
                    write(folder / f"{kind}-{phase}.jsonl", bytes(raw))
                    record[phase + "_sha256"] = ga.digest(raw)
                    record["digest" if phase == "walk" else "replay_digest"] = h.hexdigest()
                formats[kind] = record
        return data

    def test_linux_requires_two_real_sessions_and_ten_thresholds(self):
        data = self.fixtures(label_steps=100000)
        sessions = data["sessions"]
        ga.check_details("sdk.native", data, "linux")
        # Only two real events were written. The summary alone must not pass.
        with self.assertRaisesRegex(ValueError, "invalid native"):
            ga.check_native_sessions(self.root, self.base, data, "linux", self.candidate)
        x11, wayland = sessions["x11"], sessions["wayland"]
        for invalid in (x11["formats"], dict(data, target="linux-arm64"), dict(data, sessions={"x11": x11}),
                        dict(data, sessions={"wayland": wayland}), dict(data, sessions=dict(sessions, headless=x11))):
            with self.assertRaises(ValueError):
                ga.check_details("sdk.native", invalid, "linux")
        for change in (dict(session_id=x11["session_id"]), dict(seed=x11["seed"]), dict(seed=False),
                       dict(seed=-1), dict(formats={})):
            with self.subTest(change=change), self.assertRaises(ValueError):
                ga.check_details("sdk.native", dict(data, sessions=dict(sessions, wayland=dict(wayland, **change))),
                                 "linux")
        for backend, session in sessions.items():
            for kind in ga.EDITORS:
                for patch in (dict(steps=99999, replayed=99999), dict(replayed=99999), dict(real_window=False),
                              dict(driver="headless"), dict(replay_digest="a"*64)):
                    with self.subTest(backend=backend, kind=kind, patch=patch), self.assertRaises(ValueError):
                        with mock.patch.dict(session["formats"][kind], patch):
                            ga.check_details("sdk.native", data, "linux")

    def test_signed_linux_receipt_and_missing_session(self):
        private, pin = key_pair(self.root, "linux")
        folder = self.root / ga.OUT / "evidence/linux"
        test = "tests/mock_native.py"
        files = {test: ga.digest(b"synthetic native driver")}
        source = ga.canonical(files)
        identity = dict(scope="linux", source=source, candidate=self.candidate["id"],
                        artifact=self.candidate["builds"]["linux"]["artifact"])
        binding = dict(test=test, assertions=[dict(name="native", rule="sdk.native")])

        def assess(data):
            observed = self.root / self.base / "1"
            write(observed, data)
            trace = folder / "traces/sdk.native.json"
            write(trace, dict(identity, id="sdk.native", status="passed", test=test, test_sha256=files[test],
                              binding_sha256=ga.canonical(binding), steps=["synthetic walk", "synthetic replay"],
                              assertions=[dict(name="native", observed_sha256=ga.hash_file(observed))]))
            index = folder / "index.json"
            write(index, dict(identity, gate="ga-platform-v2", mode="native", cases={"sdk.native": ga.hash_file(trace)}))
            sign_file(private, index)
            rows = {"sdk.native": dict(id="sdk.native", binding=binding, required=["linux"], verified=[], stage={})}
            return ga.assess_scope(self.root, "linux", pin, rows, source, files, self.candidate)

        data = self.fixtures()
        self.assertEqual(assess(data)["verified"], 0)
        # Bound the integration fixture only. Production thresholds are tested above.
        with mock.patch.object(ga, "MIN_NATIVE_STEPS", 2):
            result = assess(data)
            self.assertEqual(result["errors"], [])
            self.assertEqual(result["verified"], 1)
            self.assertEqual(assess(data["sessions"]["x11"]["formats"])["verified"], 0)
            replay = self.root / self.base / "wayland/pdf-replay.jsonl"
            replay.unlink()
            self.assertEqual(assess(data)["verified"], 0)
            os.link(self.root / self.base / "x11/pdf-replay.jsonl", replay)
            self.assertIn("reused Linux native trace file", str(assess(data)["errors"]))

    @mock.patch.object(ga, "MIN_NATIVE_STEPS", 2)
    def test_linux_resigned_invalid_events_and_relabelled_walk(self):
        for change in (dict(action=" "), dict(action="no-op"), dict(action="idle"), dict(args={}),
                       dict(state_sha256="0"*64), dict(backend="x11"), dict(target="linux-arm64"),
                       dict(seed=True), dict(session_id="f"*64), dict(candidate="a"*64), dict(artifact="b"*64),
                       dict(scope="windows"), dict(seq=1)):
            with self.subTest(change=change), self.assertRaises(ValueError):
                data = self.fixtures(patch=lambda row, phase: row.update(change))
                ga.check_native_sessions(self.root, self.base, data, "linux", self.candidate)
        # Recompute every digest with the correct session metadata but feed the
        # X11 actions to Wayland. Changing state labels must not hide reuse.
        data = self.fixtures(patch=lambda row, phase: row["args"].update(x=50))
        with self.assertRaisesRegex(ValueError, "reused Linux pdf action stream"):
            ga.check_native_sessions(self.root, self.base, data, "linux", self.candidate)

    @mock.patch.object(ga, "MIN_NATIVE_STEPS", 2)
    def test_single_session_platforms_still_require_every_replay(self):
        for scope in ("macos", "windows"):
            base = ga.OUT / "evidence" / scope / "observations/sdk.native"
            data = self.fixtures(scope)
            ga.check_native_sessions(self.root, base, data, scope, self.candidate)
            (self.root / base / "xlsx-walk.jsonl").unlink()
            with self.assertRaisesRegex(ValueError, "missing"):
                ga.check_native_sessions(self.root, base, data, scope, self.candidate)


class CliCases(unittest.TestCase):
    def test_mapped_contracts_keep_independent_docx_fixture(self):
        rows = ga.inventory(ga.ROOT)
        references = {k for k, row in rows.items() if "scripts/enterprise_cli.py" in row["partial_tests"]}
        self.assertEqual(references, set(cli_cases.GAPS))
        for key in references:
            self.assertEqual(rows[key]["stage"]["macos"], "mapped")
            self.assertFalse(rows[key]["verified"])
            binding = rows[key]["binding"]
            self.assertEqual(binding["test"], "scripts/aster_local_contracts.py")
            fixture = binding["assertions"][0]["expected"]["fixture"]
            self.assertGreater(fixture["invocations"], 0)
            self.assertEqual(fixture["checks"][key[4:] + ".writes"], fixture["invocations"])
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "sample.docx"
            cli_cases.make_contract(path)
            original = path.read_bytes()
            self.assertEqual(cli_cases.paragraphs(path), cli_cases.LINES)
            cli_cases.make_contract(path)
            self.assertEqual(path.read_bytes(), original)

    def test_report_detects_write_despite_claimed_rejection(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            probe = cli_cases.Probe(root / "unused", root)
            fixture = root / cli_cases.DOC
            cli_cases.make_contract(fixture)

            def overwritten(*args, **kwargs):
                fixture.write_bytes(b"written despite error")
                return subprocess.CompletedProcess(args, 1, stdout=json.dumps(dict(
                    schemaVersion=1, ok=False, error=dict(code="use.office.package_exists"))).encode())

            with mock.patch.object(subprocess, "run", overwritten):
                probe.call("create", cli_cases.DOC, reject="use.office.package_exists")
            self.assertEqual(probe.differences, [dict(case="create.writes", expected=[], observed=[cli_cases.DOC])])

    def test_report_detects_forged_revision_and_unrelated_edit(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            probe = cli_cases.Probe(root / "unused", root)
            fixture = root / cli_cases.DOC
            cli_cases.make_contract(fixture)

            def incorrect(*args, **kwargs):
                fixture.write_bytes(b"unrelated edit")
                (root / "result.docx").write_bytes(b"replacement")
                return subprocess.CompletedProcess(args, 0, stdout=json.dumps(dict(
                    schemaVersion=1, ok=True, data=dict(outputPath="result.docx",
                                                        revision=dict(sha256="0"*64, archiveBytes=11)))).encode())

            with mock.patch.object(subprocess, "run", incorrect):
                probe.call("set", cli_cases.DOC, "/body", "--output", "result.docx", dest="result.docx")
            self.assertEqual([v["case"] for v in probe.differences], ["set.writes", "set.receipt"])


class SignedTrace(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.root = Path(cls.tmp.name).resolve()
        cls.private, cls.pin = key_pair(cls.root, "macos")

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def setUp(self):
        self.folder = self.root / ga.OUT / "evidence" / "macos"
        if self.folder.exists():
            shutil.rmtree(self.folder)
        self.key = "cli.get"
        self.test = "tests/demo.k"
        self.files = {self.test: ga.digest(b"test source")}
        self.source = ga.canonical(self.files)
        self.observed = self.folder / "observations" / self.key / "1"
        self.trace = self.folder / "traces" / (self.key + ".json")
        self.index = self.folder / "index.json"
        write(self.observed, {"paragraphs": 4})
        self.binding = dict(test=self.test, assertions=[dict(name="paragraph count", expected={"paragraphs": 4})])
        identity = dict(scope="macos", source=self.source, artifact=ga.digest(b"unpublished test bundle"),
                        candidate=ga.digest(b"candidate"))
        self.candidate = dict(id=identity["candidate"], builds={"macos": {"artifact": identity["artifact"]}})
        self.item = dict(identity, id=self.key, status="passed", test=self.test, test_sha256=self.files[self.test],
                         binding_sha256=ga.canonical(self.binding), steps=["open fixture", "read paragraphs"],
                         assertions=[dict(name="paragraph count", observed_sha256=ga.hash_file(self.observed))])
        self.manifest = dict(identity, gate="ga-platform-v2", mode="native")

    def sign(self, **updates):
        write(self.trace, self.item)
        index = dict(self.manifest, cases={self.key: ga.hash_file(self.trace)})
        write(self.index, {**index, **updates})
        sign_file(self.private, self.index)

    def verify(self, pin=None, scope="macos"):
        rows = {self.key: dict(id=self.key, binding=self.binding, required=list(ga.PLATFORMS), verified=[], stage={})}
        return ga.assess_scope(self.root, scope, self.pin if pin is None else pin, rows, self.source, self.files,
                               self.candidate)

    def refused(self, **opts):
        result = self.verify(**opts)
        self.assertTrue(result["errors"], result)
        self.assertEqual(result["verified"], 0)

    def test_authenticated_case_and_missing_platform(self):
        self.sign()
        self.assertEqual(self.verify()["verified"], 1)
        self.refused(scope="windows")
        self.refused(pin="a" * 64)
        write(self.index, {"ok": True})
        self.refused()

    def test_tampering(self):
        self.sign()
        for file in (self.observed, self.trace, self.index, self.index.with_suffix(".sig")):
            with self.subTest(file=file):
                data = file.read_bytes()
                write(file, b'{"ok":true}')
                self.refused()
                write(file, data)

    def test_valid_signature_cannot_select_another_oracle_or_test(self):
        for value in ({"paragraphs": 9}, {"paragraphs": True}, {"ok": True}):
            write(self.observed, value)
            self.item["assertions"][0]["observed_sha256"] = ga.hash_file(self.observed)
            self.sign()
            self.refused()
        write(self.observed, {"paragraphs": 4})
        self.item["assertions"][0]["observed_sha256"] = ga.hash_file(self.observed)
        self.files["tests/other.k"] = self.files[self.test]
        self.item["test"] = "tests/other.k"
        self.sign()
        self.refused()
        self.item["test"] = self.test
        self.binding = None
        self.sign()
        self.refused()

    def test_signed_summary_wrong_mode_or_unbound_trace(self):
        for invalid in (dict(scope="windows"), dict(mode="headless"), dict(source="old"),
                        dict(artifact="other"), dict(candidate="other"), dict(gate="ga-platform-v1"),
                        dict(cases={}), dict(cases={"cli.unknown": "present"})):
            with self.subTest(invalid=invalid):
                self.sign(**invalid)
                self.refused()
        original = self.item
        for patch in (dict(assertions=[]), dict(steps=[]), dict(status="skipped"), dict(scope="linux"),
                      dict(test_sha256="old"), dict(id="cli.query"), dict(test=42)):
            self.item = dict(original, **patch)
            self.sign()
            self.refused()
        self.item = {"ok": True}
        self.sign()
        self.refused()
        self.item = original
        write(self.observed, b'{"ok": true}')
        self.item["assertions"][0]["expected_sha256"] = ga.hash_file(self.observed)
        self.sign()
        self.refused()


class EnterpriseDelivery(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        folder = Path(cls.tmp.name).resolve()
        cls.keys = {s: key_pair(folder, s) for s in (*ga.SCOPES, "builder")}

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        inputs(self.root)
        dest = self.root / "verification/ga"
        for scope in self.keys:
            name = f"{scope}.pem"
            shutil.copyfile(Path(self.tmp.name) / "verification/ga" / name, dest / name)
        write(dest / "authorities.json", {s: self.keys[s][1] for s in ga.SCOPES})
        write(dest / "builder.json", {"builder": self.keys["builder"][1]})
        self.tests = {"cli.get": {"paragraphs": 3}, "enterprise.capacity": dict(
            online=1000, editors_per_document=50, active_documents=100, sustained_ops_s=200,
            lan_p95_ms=100, lan_p99_ms=200)}
        self.source_test = "tests/temporary.k"
        write(self.root / self.source_test, b"only for temporary test fixtures")
        registry = ga.parse((dest / "coverage.json").read_bytes())
        registry["bindings"]["cli.get"] = dict(test=self.source_test, assertions=[
            dict(name="observation", expected=self.tests["cli.get"])])
        registry["bindings"]["enterprise.capacity"] = dict(test=self.source_test, assertions=[
            dict(name="observation", rule="enterprise.capacity")])
        write(dest / "coverage.json", registry)
        self.capabilities = dict(channel="enterprise", version="1.0.0")
        write(self.root / "sdk/contract.json", dict(capabilities=self.capabilities))
        write(self.root / "sdk/include/koffice.h", b'#define KO_SDK_VERSION "1.0.0"\n')
        runtime = ('fn sdk_version() -> const u8[:] { return "1.0.0"; }\n'
                   'fn capabilities() -> const u8[:] { return """' + json.dumps(self.capabilities) + '"""; }\n')
        write(self.root / "packages/koffice_sdk/contract.k", runtime.encode())
        self.files = ga.sources(self.root)
        self.source = ga.canonical(self.files)
        self.incoming = self.root / "build-output"
        for scope in ga.SCOPES:
            self.make_scope(scope)

    def make_scope(self, scope, *, version="1.0.0", channel=rc.CHANNEL, preview=False, bad_source=False,
                   wrong_arch=False, migration="original", stale_caps=False, stale_files=False):
        path = self.incoming / scope
        path.mkdir(parents=True, exist_ok=True)
        identity = dict(product="koffice", channel=channel, source=self.source, scope=scope,
                        version=version, target=rc.TARGETS[scope])
        payload = {"enterprise.json": json.dumps(identity).encode(), "sbom.json": b'{"format":"fixture"}'}
        samples = {
            "macos": bytes.fromhex("cffaedfe0c000001"),
            "windows": b"MZ" + bytes(58) + bytes.fromhex("40000000504500006486"),
            "linux": bytes.fromhex("7f454c460201") + bytes(12) + bytes.fromhex("3e00")
        }
        if scope == "enterprise":
            payload["bin/koffice-server"] = samples["linux"]
            if migration != "omitted":
                payload[ga.LEDGER_SQL] = (self.root / ga.LEDGER_SQL).read_bytes()
            if migration == "changed":
                payload[ga.LEDGER_SQL] += b" changed"
            if migration == "extra":
                payload["deploy/postgres/unreviewed.sql"] = b"SELECT 1;"
            for member in ("deployment/private-cloud.json", "deployment/offline.json"):
                payload[member] = b"test"
        else:
            suffix = ".exe" if scope == "windows" else ""
            for member in ("bin/koffice" + suffix, "bin/koffice-cli" + suffix, "sdk/bin/koffice-sdk-mcp" + suffix,
                           "sdk/lib/" + rc.LIBRARIES[scope]):
                payload[member] = samples["windows" if wrong_arch else scope]
            for member in ("k.lock", "k.kcl"):
                payload["sdk/" + member] = (self.root / member).read_bytes()
            payload["sdk/packages/koffice_sdk/contract.k"] = (self.root / "packages/koffice_sdk/contract.k").read_bytes()
            payload["sdk/contract.json"] = (self.root / "sdk/contract.json").read_bytes()
            payload["sdk/include/koffice.h"] = (self.root / "sdk/include/koffice.h").read_bytes()
            payload["sdk/packages/koffice_sdk/runtime.k"] = (self.root / "packages/koffice_sdk/runtime.k").read_bytes()
            if bad_source:
                payload["sdk/include/koffice.h"] = b"unrelated header"
            sdk_files = {k[4:]: ga.digest(v) for k, v in payload.items() if k.startswith("sdk/")}
            if stale_files:
                sdk_files["include/koffice.h"] = "0"*64
            caps = dict(self.capabilities, channel="preview") if stale_caps else self.capabilities
            sdk = dict(identity, channel="preview" if preview else "enterprise", capabilities=caps, files=sdk_files)
            payload["sdk/sdk.json"] = json.dumps(sdk).encode()
        with tarfile.open(path / "release.bundle", "w:gz") as archive:
            for name, content in payload.items():
                entry = tarfile.TarInfo(name)
                entry.mode = 0o755
                entry.size = len(content)
                archive.addfile(entry, io.BytesIO(content))
        statement = path / "build.json"
        write(statement, dict(identity, gate="ga-build-v1", toolchain_sha256="1"*64,
                              artifact=ga.hash_file(path / "release.bundle")))
        sign_file(self.keys["builder"][0], statement)

    def sign_receipt(self, scope, candidate):
        key = "cli.get" if scope != "enterprise" else "enterprise.capacity"
        folder = self.root / ga.OUT / "evidence" / scope
        observed = folder / "observations" / key / "1"
        trace = folder / "traces" / (key + ".json")
        index = folder / "index.json"
        binding = ga.inventory(self.root)[key]["binding"]
        write(observed, self.tests[key])
        identity = dict(scope=scope, candidate=candidate["id"], artifact=candidate["builds"][scope]["artifact"],
                        source=self.source)
        write(trace, dict(identity, id=key, status="passed", test=self.source_test,
                          test_sha256=self.files[self.source_test], binding_sha256=ga.canonical(binding),
                          steps=["verify fixture"], assertions=[dict(name="observation",
                                                                      observed_sha256=ga.hash_file(observed))]))
        write(index, dict(identity, gate="ga-platform-v2", mode="private" if scope == "enterprise" else "native",
                          cases={key: ga.hash_file(trace)}))
        sign_file(self.keys[scope][0], index)

    def test_preview_stale_build_mixed_version_and_missing_scope(self):
        for patch in (dict(version="0.1.0-preview.2"), dict(channel="integration"), dict(version="1.0.1"),
                      dict(preview=True), dict(bad_source=True), dict(wrong_arch=True),
                      dict(stale_caps=True), dict(stale_files=True)):
            with self.subTest(patch=patch):
                self.make_scope("macos", **patch)
                with self.assertRaises(ValueError):
                    rc.stage(self.root, self.incoming)
                self.assertFalse((self.root / rc.CANDIDATE).exists())
        self.make_scope("macos")
        path = self.incoming / "windows"
        (path / "build.sig").unlink()
        with self.assertRaises(ValueError):
            rc.stage(self.root, self.incoming)
        sign_file(self.keys["windows"][0], path / "build.json")
        with self.assertRaises(ValueError):
            rc.stage(self.root, self.incoming)
        self.make_scope("windows")
        write(self.root / "justfile", b"source changed")
        with self.assertRaises(ValueError):
            rc.stage(self.root, self.incoming)

    def test_stale_generated_contract_rejected_even_when_all_build_statements_match(self):
        for name in ("sdk/include/koffice.h", "packages/koffice_sdk/contract.k"):
            with self.subTest(name=name):
                path = self.root / name
                original = path.read_bytes()
                write(path, original.replace(b"1.0.0", b"0.1.0-preview.3"))
                self.files = ga.sources(self.root)
                self.source = ga.canonical(self.files)
                for scope in ga.SCOPES:
                    self.make_scope(scope)
                with self.assertRaisesRegex(ValueError, "differs? from contract"):
                    rc.stage(self.root, self.incoming)
                write(path, original)

    def test_signed_enterprise_migrations_must_match_source_and_candidate(self):
        for mode in ("changed", "omitted", "extra"):
            with self.subTest(mode=mode):
                self.make_scope("enterprise", migration=mode)
                with self.assertRaises(ValueError):
                    rc.stage(self.root, self.incoming)
        self.make_scope("enterprise")
        candidate = rc.stage(self.root, self.incoming)
        self.sign_receipt("enterprise", candidate)
        self.assertEqual(ga.assess(self.root)["missing_receipts"], 1078)
        write(self.root / ga.LEDGER_SQL, b"SELECT 2;")
        self.assertEqual(ga.assess(self.root)["missing_receipts"], 1079)

    def test_candidate_manifests_cannot_override_a_preview_contract(self):
        write(self.root / "sdk/contract.json", dict(capabilities=dict(channel="preview", version="1.0.0")))
        with self.assertRaisesRegex(ValueError, "preview SDK contract"):
            rc.stage(self.root, self.incoming)

    def test_build_and_acceptance_need_different_keys_even_if_pem_format_varies(self):
        folder = self.root / "verification/ga"
        altered = folder / "macos.pem"
        write(altered, (folder / "builder.pem").read_bytes() + b"\n")
        pins = ga.parse((folder / "authorities.json").read_bytes())
        pins["macos"] = ga.hash_file(altered)
        write(folder / "authorities.json", pins)
        with self.assertRaisesRegex(ValueError, "reused authority"):
            rc.stage(self.root, self.incoming)

    def test_no_promotion_even_with_signed_partial_and_unsigned_observation(self):
        candidate = rc.stage(self.root, self.incoming)
        for scope in ga.SCOPES:
            self.sign_receipt(scope, candidate)
        sig = self.root / ga.OUT / "evidence/windows/index.sig"
        sig.unlink()
        report = ga.assess(self.root, diagnostics=True)
        self.assertFalse(report["ok"])
        self.assertEqual(report["missing_receipts"], 1076)
        self.assertEqual(report["progress"]["windows"]["observed"], 1)
        self.assertEqual(report["progress"]["windows"]["verified"], 0)
        with self.assertRaises(ValueError):
            release.promote(self.root, check_only=False)
        self.assertFalse((self.root / "target/enterprise").exists())
        write(self.root / rc.CANDIDATE / "macos/release.bundle", b"stale")
        self.assertEqual(ga.assess(self.root)["missing_receipts"], 1079)

    def test_local_promotion_of_original_bytes_in_isolated_miniature_matrix(self):
        candidate = rc.stage(self.root, self.incoming)
        with self.assertRaises(ValueError):
            rc.stage(self.root, self.incoming)
        for scope in ga.SCOPES:
            self.sign_receipt(scope, candidate)
        # This reduced inventory exists only in this process and temporary tree.
        # Never write synthetic receipts, pass flags or test keys to real inputs.
        original = ga.inventory

        def miniature(root):
            self.assertEqual(root, self.root)
            return {k: v for k, v in original(root).items() if k in self.tests}

        dest = self.root / "target/enterprise" / candidate["version"]
        with mock.patch.object(ga, "inventory", miniature):
            self.assertEqual(release.promote(self.root, check_only=True), candidate)
            self.assertFalse(dest.exists())
            copy = rc.copy_inputs

            def changed(source, target):
                copy(source, target)
                write(target / "macos/release.bundle", b"changed during promotion")

            with mock.patch.object(rc, "copy_inputs", changed), self.assertRaises(ValueError):
                release.promote(self.root, check_only=False)
            self.assertFalse(dest.exists())
            original_assess = ga.assess

            def changed_during_recheck(root):
                result = original_assess(root)
                for bundle in dest.parent.glob("*/verified/macos/release.bundle"):
                    write(bundle, b"changed during evidence recheck")
                return result

            with mock.patch.object(ga, "assess", changed_during_recheck), self.assertRaises(ValueError):
                release.promote(self.root, check_only=False)
            self.assertFalse(dest.exists())
            self.assertEqual(release.promote(self.root, check_only=False), candidate)
            self.assertEqual(rc.validate(self.root, dest, self.files), candidate)
            with self.assertRaises(ValueError):
                release.promote(self.root, check_only=False)
        self.assertFalse(ga.assess(self.root)["ok"])


if __name__ == "__main__":
    unittest.main()
