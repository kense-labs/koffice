"""Validate a private interchange corpus locally. Export only unsigned aggregate bytes."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path, PureWindowsPath
import re
import sys
import tempfile

import gate_ga as ga

GATE = "ga-onsite-corpus-v1"
VERSION = 1
RULE = "wps.interchange"
INPUT_GATE = "ga-onsite-input-v1"
REOPEN_GATE = "ga-independent-reopen-v1"
MIN_SAMPLES = 2000
BUCKETS = ga.REQUIRED_FORMATS | {"other"}


def _hash(value):
    return type(value) is str and bool(re.fullmatch("[0-9a-f]{64}", value))


def _identity(scope, candidate, source):
    ga.require(type(scope) is str and scope in ga.PLATFORMS and _hash(source)
               and type(candidate) is dict and _hash(candidate.get("id")), "invalid onsite build identity")
    ga.require(type(candidate.get("builds")) is dict, "invalid candidate build list")
    build = candidate["builds"].get(scope)
    ga.require(type(build) is dict and _hash(build.get("artifact")), "missing platform artifact")
    # Enterprise manifests carry the source directly. The local functional
    # identity instead commits to it in its domain-separated identifier.
    if "source" in candidate:
        ga.require(candidate["source"] == source, "wrong candidate source")
    else:
        ga.require(candidate["id"] == ga.canonical(["local-functional-v1", source, scope, build["artifact"]]),
                   "wrong local functional identity")
    return dict(source=source, candidate=candidate["id"], artifact=build["artifact"], scope=scope)


def verify_summary(data, scope, candidate, source):
    """Check the strict public schema. The GA caller verifies the signed index and exact bytes."""
    identity = _identity(scope, candidate, source)
    fixed = dict(identity, gate=GATE, rule=RULE, validator_version=VERSION)
    ga.require(type(data) is dict and set(data) == set(fixed) | {"counts", "distinct_samples"}
               and all(type(data[k]) is type(v) and data[k] == v for k, v in fixed.items()),
               "invalid onsite summary schema, validator or build identity")
    counts = data["counts"]
    ga.require(type(counts) is dict and set(counts) == BUCKETS and
               all(type(n) is int and n >= (0 if k == "other" else 1) for k, n in counts.items()),
               "invalid onsite format counts")
    ga.require(type(data["distinct_samples"]) is int and sum(counts.values()) == data["distinct_samples"]
               and data["distinct_samples"] >= MIN_SAMPLES, "invalid distinct onsite sample count")
    return True


def encode_summary(data):
    """The exact bytes hashed in the trace. No final newline or optional fields."""
    return json.dumps(data, ensure_ascii=True, sort_keys=True, separators=(",", ":"), allow_nan=False).encode("ascii")


def _local_file(root, name):
    ga.require(type(name) is str and name and not PureWindowsPath(name).drive and "\\" not in name
               and ":" not in name and all(part not in ("", ".", "..") for part in name.split("/")),
               "unsafe onsite relative path")
    return ga.file_at(root, name)


def _stamp(path):
    stat = path.stat()
    return (stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns)


def _bound(data, gate, identity):
    ga.require(data.get("gate") == gate and all(data.get(k) == v for k, v in identity.items()),
               "onsite evidence does not match candidate")


def summarize(manifest, scope, candidate, source):
    identity = _identity(scope, candidate, source)
    path = Path(manifest)
    ga.require(not path.is_symlink(), "linked onsite manifest")
    path = path.resolve(strict=True)
    root = path.parent
    stamps = {path: _stamp(path)}
    local = ga.parse(path.read_bytes())
    _bound(local, INPUT_GATE, identity)
    rows = local.get("samples")
    ga.require(type(rows) is list and len(rows) >= MIN_SAMPLES, "insufficient onsite corpus")
    samples = {}
    used_files = {stamps[path][:2]}
    for index, item in enumerate(rows, 1):
        ga.require(type(item) is dict and all(item.get(k) is True for k in ("real", "licensed", "sanitized")),
                   f"missing onsite eligibility at record {index}")
        locations = {}
        for role in ("original", "output", "reopen"):
            target = _local_file(root, item[role])
            stamp = _stamp(target)
            ga.require(stamp[:2] not in used_files, f"reused onsite file at record {index}")
            used_files.add(stamp[:2])
            stamps[target] = stamp
            locations[role] = target
        original = ga.hash_file(locations["original"])
        output = ga.hash_file(locations["output"])
        ga.require(original not in samples, f"duplicate original content at record {index}")
        report = ga.parse(locations["reopen"].read_bytes())
        _bound(report, REOPEN_GATE, identity)
        kind = item.get("format")
        ga.require(type(kind) is str and re.fullmatch("[a-z0-9]{1,16}", kind)
                   and report.get("independent_reopen") is True
                   and report.get("format") == kind and report.get("original_sha256") == original
                   and report.get("output_sha256") == output and _hash(report.get("reader_sha256"))
                   and report["reader_sha256"] != identity["artifact"],
                   f"invalid independent reader evidence at record {index}")
        # Only the private record contains the content hashes. Preserve the GA
        # rule's strict Boolean checks. Never trust precomputed format totals.
        samples[original] = dict(format=kind, output_sha256=output, real=item.get("real"),
                                 licensed=item.get("licensed"), sanitized=item.get("sanitized"),
                                 independent_reopen=report.get("independent_reopen"))
    ga.check_details(RULE, {"samples": samples})
    ga.require(all(_stamp(p) == stamp for p, stamp in stamps.items()), "onsite files changed during verification")
    counts = Counter(s["format"] if s["format"] in ga.REQUIRED_FORMATS else "other" for s in samples.values())
    # Construct a fresh public object. No free-text field or sample identifier
    # is copied from the local manifest, its paths or the reader's receipts.
    result = dict(identity, gate=GATE, rule=RULE, validator_version=VERSION,
                  distinct_samples=len(samples), counts={k: counts[k] for k in sorted(BUCKETS)})
    verify_summary(result, scope, candidate, source)
    return result


def _publish(path, payload):
    # The destination must be new. A same-directory hard link makes all bytes
    # visible together without replacing an earlier summary or a customer file.
    path = Path(path)
    stream = tempfile.NamedTemporaryFile(dir=path.parent, prefix=".onsite-", delete=False)
    temporary = Path(stream.name)
    try:
        with stream:
            stream.write(payload)
            stream.flush()
            os.fsync(stream.fileno())
        os.link(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


def prepare(manifest, output, scope, root=ga.ROOT, *, local=False):
    files = ga.sources(root)
    source = ga.canonical(files)
    def resolve():
        if local:
            import aster_functional
            ga.require(scope == aster_functional.host_scope(), "local scope must match this host")
            return aster_functional.identity(scope, source)
        from enterprise_candidate import checked_candidate
        return checked_candidate(root, files)

    candidate = resolve()
    data = summarize(manifest, scope, candidate, source)
    ga.require(files == ga.sources(root) and candidate == resolve(),
               "source or candidate changed during onsite verification")
    _publish(output, encode_summary(data))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scope", choices=ga.PLATFORMS, required=True)
    parser.add_argument("--local", action="store_true", help="bind to this host's functional build before signing")
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        prepare(args.manifest, args.output, args.scope, local=args.local)
    except (SystemExit, RuntimeError, *ga.ERRORS):
        # Never echo exception text: it can include filenames, JSON keys,
        # input content or customer-specific identity.
        print("Onsite verification failed. No new summary was issued.", file=sys.stderr)
        return 1
    print("Local functional summary only." if args.local else "Unsigned enterprise summary prepared for onsite review.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
