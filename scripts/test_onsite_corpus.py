"""Exercise the onsite validator with synthetic temporary bytes only."""
import contextlib
from copy import deepcopy
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock

import gate_ga as ga
import onsite_corpus as onsite


def write(path, data):
    path.write_bytes(json.dumps(data, ensure_ascii=False).encode())


class OnsiteCorpus(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix="private corpus ")
        cls.root = Path(cls.temp.name).resolve()
        cls.vault = cls.root / "客户专用"
        cls.vault.mkdir()
        cls.manifest = cls.vault / "manifest.json"
        cls.files = {"scripts/onsite_corpus.py": ga.digest(b"test validator only")}
        cls.source = ga.canonical(cls.files)
        cls.scope = "linux"
        cls.candidate = dict(source=cls.source, id=ga.digest(b"dummy candidate"), builds={
            p: dict(artifact=ga.digest(("mock " + p).encode())) for p in ga.PLATFORMS})
        cls.identity = dict(source=cls.source, candidate=cls.candidate["id"], scope=cls.scope,
                            artifact=cls.candidate["builds"][cls.scope]["artifact"])
        cls.reader = ga.digest(b"dummy independent reader")
        cls.entries = []
        cls.private = set()
        cls.formats = sorted(ga.REQUIRED_FORMATS)
        for i in range(2000):
            kind = "secretformat" if i == 1999 else cls.formats[i % len(cls.formats)]
            original = f"customer-ID-{i}.{kind}"
            output = f"result-{i}.{kind}"
            reopen = f"review-{i}.json"
            raw, saved = f"private original {i}".encode(), f"private output {i}".encode()
            (cls.vault / original).write_bytes(raw)
            (cls.vault / output).write_bytes(saved)
            receipt = dict(cls.identity, gate=onsite.REOPEN_GATE, format=kind, independent_reopen=True,
                           original_sha256=ga.digest(raw), output_sha256=ga.digest(saved), reader_sha256=cls.reader,
                           note="sensitive-reader-identifier")
            write(cls.vault / reopen, receipt)
            cls.entries.append(dict(original=original, output=output, reopen=reopen, format=kind,
                                    licensed=True, real=True, sanitized=True, account="sensitive-account"))
            cls.private.update((ga.digest(raw), ga.digest(saved), ga.hash_file(cls.vault / reopen)))
        cls.sample = dict(cls.identity, gate=onsite.INPUT_GATE, samples=cls.entries, customer="onsite-private-label")
        write(cls.manifest, cls.sample)
        with mock.patch.object(ga, "check_details", wraps=ga.check_details) as details:
            cls.summary = onsite.summarize(cls.manifest, cls.scope, cls.candidate, cls.source)
            details.assert_called_once()
            cls.rule, checked = details.call_args.args
            cls.sample_count = len(checked["samples"])

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def verify(self, data):
        return onsite.verify_summary(data, self.scope, self.candidate, self.source)

    def test_retryable_unsigned_export_has_no_local_identifiers(self):
        self.assertEqual(self.rule, "wps.interchange")
        self.assertEqual(self.sample_count, 2000)
        self.assertTrue(self.verify(self.summary))
        self.assertEqual(self.summary["distinct_samples"], 2000)
        self.assertEqual(self.summary["counts"]["other"], 1)
        self.assertEqual(set(self.summary["counts"]), set(self.formats) | {"other"})
        expected = dict(self.identity, gate="ga-onsite-corpus-v1", rule="wps.interchange", validator_version=1,
                        distinct_samples=2000, counts={k: sum(i["format"] == k for i in self.entries)
                                                      for k in self.formats})
        expected["counts"]["other"] = 1
        encoded = onsite.encode_summary(self.summary)
        self.assertEqual(encoded, json.dumps(expected, sort_keys=True, separators=(",", ":")).encode())
        for token in (*self.private, self.reader, "secretformat", "customer-ID-", "sensitive-", str(self.vault),
                      "onsite-private-label", '"samples":', "reopen", "private original"):
            self.assertNotIn(token.encode(), encoded)

    def test_strict_validation_detects_identity_leaks_and_insufficient_totals(self):
        for change in (dict(scope="windows"), dict(candidate="f"*64), dict(artifact="e"*64), dict(source="d"*64),
                       dict(rule="wps.preservation"), dict(validator_version=True), dict(validator_version=2),
                       dict(gate="self-report"), dict(original="private"), dict(samples={}), dict(signature="test"),
                       dict(distinct_samples=1999), dict(distinct_samples=2000.0), dict(distinct_samples=2100)):
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.verify(dict(self.summary, **change))
        counts = self.summary["counts"]
        for invalid in (dict(counts, private=1), dict(counts, docx=0), dict(counts, other=-1),
                        dict(counts, other=True), dict(counts, other=1.0), dict(counts, pdf=1)):
            with self.assertRaises(ValueError):
                self.verify(dict(self.summary, counts=invalid, distinct_samples=sum(invalid.values())))
        for field, value in (("scope", "enterprise"), ("scope", "windows"), ("source", "a"*64),
                             ("candidate", dict(self.candidate, id="0"*64))):
            args = dict(scope=self.scope, source=self.source, candidate=self.candidate)
            args[field] = value
            with self.assertRaises(ValueError):
                onsite.verify_summary(self.summary, **args)

    def reject(self, data):
        path = self.vault / "invalid.json"
        write(path, data)
        with self.assertRaises((ValueError, KeyError)):
            onsite.summarize(path, self.scope, self.candidate, self.source)

    def test_no_duplicate_aliases_outside_paths_or_insufficient_inputs(self):
        self.reject(dict(self.sample, samples=self.entries[:-1]))
        self.reject(dict(self.sample, scope="windows"))
        first = self.entries[0]
        copy = self.vault / "copy"
        copy.write_bytes((self.vault / first["original"]).read_bytes())
        link = self.vault / "source-link"
        link.symlink_to(self.vault / first["original"])
        outside = self.root / "not-local"
        outside.write_bytes(b"not a corpus member")
        for name in ("../not-local", str(outside), "C:\\secret", "source-link", first["output"]):
            self.reject(dict(self.sample, samples=[dict(first, original=name), *self.entries[1:]]))
        duplicate = dict(self.entries[1], original="copy")
        self.reject(dict(self.sample, samples=[first, duplicate, *self.entries[2:]]))

    def test_mutated_output_and_invalid_local_reader_receipt(self):
        first = self.entries[0]
        receipt = ga.parse((self.vault / first["reopen"]).read_bytes())
        for change in (dict(independent_reopen=False), dict(reader_sha256=self.identity["artifact"]),
                       dict(format="wrong"), dict(candidate="a"*64), dict(scope="macos"),
                       dict(output_sha256="0"*64), dict(original_sha256="b"*64)):
            write(self.vault / "bad-reopen", dict(receipt, **change))
            self.reject(dict(self.sample, samples=[dict(first, reopen="bad-reopen"), *self.entries[1:]]))
        (self.vault / "changed").write_bytes(b"customer changed the output")
        self.reject(dict(self.sample, samples=[dict(first, output="changed"), *self.entries[1:]]))

    def test_ga_rule_cannot_be_bypassed_by_precomputed_totals(self):
        for key in ("real", "licensed", "sanitized"):
            bad = dict(self.entries[0], **{key: False})
            self.reject(dict(self.sample, samples=[bad, *self.entries[1:]], counts=self.summary["counts"]))

    def test_ga_rejects_sample_details_and_noncanonical_observation_even_with_matching_trace(self):
        base = self.root / ga.OUT / "evidence" / self.scope
        observed = base / "observations/wps.interchange/1"
        trace = base / "traces/wps.interchange.json"
        for folder in (observed.parent, trace.parent):
            folder.mkdir(parents=True, exist_ok=True)
        test = "scripts/onsite_corpus.py"
        name = "onsite-interchange"
        binding = dict(test=test, assertions=[dict(name=name, rule=onsite.RULE)])
        row = dict(id=onsite.RULE, binding=binding)

        def verify(payload):
            observed.write_bytes(payload)
            write(trace, dict(self.identity, id=onsite.RULE, status="passed", test=test, test_sha256=self.files[test],
                              binding_sha256=ga.canonical(binding), steps=["onsite-verify", "independent-reopen", "aggregate"],
                              assertions=[dict(name=name, observed_sha256=ga.digest(payload))]))
            return ga.check_case(self.root, self.scope, row, ga.hash_file(trace), self.source, self.candidate, self.files)

        payload = onsite.encode_summary(self.summary)
        self.assertEqual(verify(payload)["assertions"], 1)
        for bad in (payload + b" ", b'{"samples":{}}', onsite.encode_summary(dict(self.summary, customer="secret"))):
            with self.assertRaises(ValueError):
                verify(bad)

    def test_cli_atomic_export_and_redacted_failure(self):
        destination = self.root / "unsigned.json"
        args = ["--manifest", str(self.manifest), "--output", str(destination), "--scope", self.scope]
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(ga, "sources", return_value=self.files), \
                mock.patch("enterprise_candidate.checked_candidate", return_value=self.candidate), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            self.assertEqual(onsite.main(args), 0)
            previous = destination.read_bytes()
            self.assertEqual(previous, onsite.encode_summary(self.summary))
            if os.name == "posix":
                self.assertEqual(destination.stat().st_mode & 0o077, 0)
            with self.assertRaises(FileExistsError):
                onsite._publish(destination, b"should never replace")
            self.assertEqual(previous, destination.read_bytes())
            self.assertFalse(list(self.root.glob(".onsite-*")))
            args[1] = str(self.vault / "sensitive-original-id")
            self.assertEqual(onsite.main(args), 1)
            self.assertEqual(previous, destination.read_bytes())
        self.assertNotIn("sensitive", err.getvalue() + out.getvalue())
        self.assertNotIn(str(self.vault), err.getvalue() + out.getvalue())

    def test_local_identity_cannot_replace_enterprise_or_another_host(self):
        scope = "linux"
        artifact = ga.digest(b"local binaries and SDK only")
        candidate = dict(id=ga.canonical(["local-functional-v1", self.source, scope, artifact]),
                         builds={scope: dict(artifact=artifact)})
        local_data = dict(self.summary, candidate=candidate["id"], artifact=artifact)
        self.assertTrue(onsite.verify_summary(local_data, scope, candidate, self.source))
        with self.assertRaises(ValueError):
            self.verify(local_data)
        with self.assertRaises(ValueError):
            onsite.verify_summary(self.summary, scope, candidate, self.source)
        destination = self.root / "local.json"
        with mock.patch.object(ga, "sources", return_value=self.files), \
                mock.patch("aster_functional.host_scope", return_value=scope), \
                mock.patch("aster_functional.identity", return_value=candidate) as identity, \
                mock.patch("enterprise_candidate.checked_candidate", side_effect=AssertionError("wrong channel")), \
                mock.patch.object(onsite, "summarize", return_value=local_data) as run, \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            args = ["--local", "--manifest", str(self.manifest), "--output", str(destination), "--scope"]
            self.assertEqual(onsite.main([*args, "macos"]), 1)
            identity.assert_not_called()
            self.assertFalse(destination.exists())
            self.assertEqual(onsite.main([*args, scope]), 0)
            self.assertEqual(identity.call_args_list, [mock.call(scope, self.source)] * 2)
            run.assert_called_once_with(self.manifest, scope, candidate, self.source)
            self.assertEqual(destination.read_bytes(), onsite.encode_summary(local_data))

    def test_candidate_change_refuses_publication(self):
        dest = self.root / "changed-candidate.json"
        replacement = deepcopy(self.candidate)
        replacement["id"] = "e"*64
        with mock.patch.object(ga, "sources", return_value=self.files), \
                mock.patch("enterprise_candidate.checked_candidate", side_effect=[self.candidate, replacement]), \
                mock.patch.object(onsite, "summarize", return_value=self.summary):
            with self.assertRaisesRegex(ValueError, "changed"):
                onsite.prepare(self.manifest, dest, self.scope)
        self.assertFalse(dest.exists())


if __name__ == "__main__":
    unittest.main()
