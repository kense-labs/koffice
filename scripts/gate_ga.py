"""Read-only GA decision. Diagnostic mode writes a non-authorizing dashboard."""
import argparse
from collections import Counter
import hashlib
import json
import math
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PLATFORMS = ("macos", "windows", "linux")
SCOPES = (*PLATFORMS, "enterprise")
OUT = Path("target/verification/ga")
LEDGER_SQL = "deploy/postgres/001_document_ledger.sql"
LEDGER_TEST = "scripts/test_enterprise_postgres.py"
LEDGER_REPORT = Path("target/verification/enterprise-postgres/report.json")
# Reviewed inventories. Renaming a requirement must invalidate old coverage too.
BASELINE = "0d38d4c76c9e4e419a868236c255ee9b982d781d04d5fea0423cd59597c8c9ee"
MANUAL = "6a539990dc839973456c15a6e40099ce5d8f1e94fc530117cf7bc2ad4ef53880"
ERRORS = (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError, RecursionError, OverflowError)
LIMITS = {
    "sdk.runtime": ({}, {"init_p95_ms": 300, "interactive_p95_ms": 1500, "input_p95_ms": 50}),
    "wps.calc-scale": ({"cells": 100000, "formulas": 10000}, {"recalculate_ms": 2000}),
    "enterprise.capacity": ({"online": 1000, "editors_per_document": 50, "active_documents": 100,
                             "sustained_ops_s": 200}, {"lan_p95_ms": 200, "lan_p99_ms": 500}),
    "enterprise.resilience": ({"stable_hours": 72}, {"acknowledged_losses": 0, "failover_s": 60}),
}
EDITORS = ("docx", "xlsx", "pptx", "md", "pdf")
LINUX_BACKENDS = ("x11", "wayland")
MIN_NATIVE_STEPS = 100_000
REQUIRED_FORMATS = {*EDITORS, "doc", "xls", "ppt", "wps", "et", "dps", "odt", "ods", "odp",
                    "csv", "tsv", "rtf", "html", "txt"}
DETAILS = {"sdk.native", "enterprise.support", "enterprise.private-deployment", "wps.interchange"}


def require(value, message):
    if not value:
        raise ValueError(message)


def unique(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, f"duplicate field {key}")
        result[key] = value
    return result


def invalid_number(value):
    raise ValueError(f"non-JSON number {value}")


def parse(data):
    value = json.loads(data, object_pairs_hook=unique, parse_constant=invalid_number)
    require(type(value) is dict, "expected a JSON object")
    return value


def digest(data):
    return hashlib.sha256(data).hexdigest()


def canonical(obj):
    return digest(json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode())


def file_at(root, relative):
    path = root / relative
    require(path.resolve() == path and path.is_relative_to(root) and path.is_file() and path.stat().st_size > 0,
            f"missing, empty or linked file {relative}")
    return path


def hash_stream(stream):
    h = hashlib.sha256()
    for block in iter(lambda: stream.read(1024 * 1024), b""):
        h.update(block)
    return h.hexdigest()


def hash_file(path):
    with path.open("rb") as stream:
        return hash_stream(stream)


def assign_coverage(root, rows):
    registry = parse(file_at(root, "verification/ga/coverage.json").read_bytes())

    def select(pattern):
        keys = [key for key in rows if (key.startswith(pattern[:-1]) if pattern.endswith("*") else key == pattern)]
        require(keys, f"unknown requirement pattern {pattern}")
        return keys

    def test_path(path):
        require(isinstance(path, str) and path.startswith(("tests/", "scripts/", "verification/bombadil/"))
                and path.endswith((".py", ".k", ".ts", ".c", ".m")), f"invalid test {path}")
        file_at(root, path)

    require(set(registry) == {"owners", "partial_tests", "bindings"} and
            all(type(group) is dict for group in registry.values()), "invalid coverage registry")
    for team, patterns in registry["owners"].items():
        require(team.strip() and type(patterns) is list, "invalid owner")
        for pattern in patterns:
            for key in select(pattern):
                require("owner" not in rows[key], f"ambiguous owner for {key}")
                rows[key]["owner"] = team
    require(all("owner" in row for row in rows.values()), "every requirement needs an owner")
    for path, patterns in registry["partial_tests"].items():
        require(type(patterns) is list and patterns, "invalid partial test assignment")
        test_path(path)
        for pattern in patterns:
            for key in select(pattern):
                rows[key]["partial_tests"].append(path)
    bindings = registry["bindings"]
    require(type(bindings) is dict and bindings.keys() <= rows.keys(), "unknown test mapping")
    import aster_functional
    catalog = None
    for key, binding in bindings.items():
        require(type(binding) is dict and set(binding) == {"test", "assertions"}, f"unknown fields for {key}")
        test_path(binding["test"])
        assertions = binding["assertions"]
        require(type(assertions) is list and assertions, f"missing independent oracle {key}")
        names = set()
        dynamic = key in LIMITS or key in DETAILS or key == "sdk.formal"
        for i, assertion in enumerate(assertions):
            name = assertion["name"]
            require(isinstance(name, str) and name.strip() and name not in names, f"invalid assertion for {key}")
            names.add(name)
            if i == 0 and dynamic:
                require(assertion == {"name": name, "rule": key}, f"missing mandatory rule for {key}")
            else:
                expected = assertion["expected"]
                require(set(assertion) == {"name", "expected"} and type(expected) is dict and expected and
                        set(expected) - {"ok", "status", "passed"}, f"missing structured expectation for {key}")
        rows[key]["binding"] = binding
        if key.startswith("scenario.") or key in aster_functional.CATALOG_KEYS:
            if catalog is None:
                from aster_catalog import load
                catalog = load(root)
            aster_functional.bind(rows[key], catalog)
    for row in rows.values():
        row["stage"] = dict.fromkeys(row["required"], "mapped" if row["binding"] else
                                     ("partial" if row["partial_tests"] else "unmapped"))


def inventory(root):
    office = parse(file_at(root, "verification/baseline/office.json").read_bytes())
    extra = parse(file_at(root, "verification/ga/requirements.json").read_bytes())
    rows = {}

    def add(group, name, label):
        key = group + "." + name
        require(key not in rows and re.fullmatch(r"[a-zA-Z0-9._-]+", key) and label, f"invalid ID {key}")
        rows[key] = {"id": key, "group": group, "title": label, "partial_tests": [], "binding": None,
                     "required": ["enterprise"] if group == "enterprise" else list(PLATFORMS), "verified": []}

    for suite, scenarios in office["suites"].items():
        for scenario in scenarios:
            add("scenario", suite + "." + scenario, scenario)
    for group, key in (("cli", "commands"), ("mcp", "mcp")):
        for name in office[key]:
            add(group, name, name)
    for group, requirements in extra.items():
        for name, title in requirements.items():
            add(group, name, title)
    require(canonical({k: office[k] for k in ("suites", "commands", "mcp", "revision")}) == BASELINE,
            "unreviewed Aster inventory")
    require(canonical(extra) == MANUAL, "unreviewed GA requirements")
    assign_coverage(root, rows)
    return rows


def sources(root):
    files = {}
    for name in ("k.lock", "k.kcl", ".kact/products.json", "justfile"):
        files[name] = hash_file(file_at(root, name))
    for name in ("apps", "packages", "assets/fonts", "assets/templates", "sdk", "scripts", "tests", "verification", "deploy"):
        directory = root / name
        require(directory.resolve() == directory, f"linked source directory {name}")
        for path in directory.rglob("*"):
            if "__pycache__" in path.parts or path.suffix == ".pyc" or path.name == ".DS_Store":
                continue
            require(not path.is_symlink(), f"linked source {path}")
            if path.is_file():
                files[path.relative_to(root).as_posix()] = hash_file(path)
    return files


def postgres_diagnostic(root, files):
    """Optional local integration evidence. Never used in the GA decision."""
    raw = file_at(root, LEDGER_REPORT).read_bytes()
    data = parse(raw)
    require(data["gate"] == "enterprise-postgres" and data["ok"] is True and
            data["inputs"] == {k: files[k] for k in (LEDGER_SQL, LEDGER_TEST)}, "stale PostgreSQL report")
    require(data["network"] == "none" and data["sdk_connected"] is False and
            data["object_store_connected"] is False and re.fullmatch("16[0-9]{4}", data["server_version"])
            and re.fullmatch("sha256:[0-9a-f]{64}", data["image"]), "unexpected PostgreSQL test environment")
    checks = data["tests"]
    require(type(checks) is list and all(type(check) is str and check for check in checks) and
            {"postgres16", "tenant_scope", "no_direct_dml", "transaction_rollback", "competing_writes",
             "restart_receipt", "contiguous_revisions", "audit_atomicity", "redacted_owner_audit"} <= set(checks),
            "missing PostgreSQL integration checks")
    return dict(report=LEDGER_REPORT.as_posix(), sha256=digest(raw), checks=len(checks),
                server_version=data["server_version"], image=data["image"], sdk_connected=False,
                object_store_connected=False, diagnostic_only=True)


def verify_signature(root, scope, pin, data, sig):
    require(isinstance(pin, str) and re.fullmatch("[0-9a-f]{64}", pin), "no reviewed signing authority")
    key = file_at(root, f"verification/ga/{scope}.pem")
    require(hash_file(key) == pin, "untrusted signing key")
    result = subprocess.run(["openssl", "dgst", "-sha256", "-verify", str(key), "-signature", str(sig)],
                            input=data, capture_output=True, timeout=15)
    require(result.returncode == 0, "invalid evidence signature")


def check_metrics(key, metrics):
    low, high = LIMITS[key]
    for name in (*low, *high):
        value = metrics[name]
        require(type(value) in (int, float) and math.isfinite(value) and value >= 0, f"invalid {name}")
        require(value >= low[name] if name in low else value <= high[name], f"threshold failed {name}")
    if key == "enterprise.capacity":
        require(metrics["lan_p95_ms"] <= metrics["lan_p99_ms"], "invalid latency distribution")


def native_sessions(scope, data):
    """Linux uses one signed observation containing both native display sessions."""
    if scope != "linux":
        return [(None, None, data)]
    sessions = data.get("sessions")
    require(data.get("target") == "linux-x64" and type(sessions) is dict
            and set(sessions) == set(LINUX_BACKENDS), "Linux x64 needs independent X11 and Wayland sessions")
    result = []
    for backend in LINUX_BACKENDS:
        session = sessions[backend]
        require(type(session) is dict and isinstance(session.get("session_id"), str)
                and re.fullmatch("[0-9a-f]{64}", session["session_id"])
                and type(session.get("seed")) is int and 0 <= session["seed"] < 2**64
                and type(session.get("formats")) is dict and set(session["formats"]) == set(EDITORS),
                f"invalid Linux {backend} session or missing formats")
        identity = dict(target="linux-x64", backend=backend, session_id=session["session_id"], seed=session["seed"])
        result.append((backend, identity, session["formats"]))
    for field in ("session_id", "seed"):
        require(len({s[field] for s in sessions.values()}) == len(LINUX_BACKENDS), f"reused Linux {field}")
    return result


def check_details(key, data, scope=None):
    if key == "enterprise.support":
        for priority in ("open_p0", "open_p1"):
            require(type(data[priority]) is int and data[priority] == 0, f"unresolved {priority}")
        pilots = data["pilots"]
        require(type(pilots) is list and len(pilots) >= 3, "need three independent pilots")
        hosts = set()
        for pilot in pilots:
            host = pilot["host_sha256"]
            days, total, crashes = (pilot[k] for k in ("consecutive_days", "sessions", "crashes"))
            require(isinstance(host, str) and re.fullmatch("[0-9a-f]{64}", host) and host not in hosts,
                    "missing or repeated pilot host")
            hosts.add(host)
            require(all(type(n) is int for n in (days, total, crashes)) and days >= 30 and
                    total > 0 and crashes >= 0 and crashes * 2000 <= total, "insufficient pilot reliability")
    elif key == "sdk.native":
        for backend, _, formats in native_sessions(scope, data):
            for kind in EDITORS:
                record = formats.get(kind)
                require(type(record) is dict and type(record.get("steps")) is int
                        and record["steps"] >= MIN_NATIVE_STEPS and type(record.get("replayed")) is int
                        and record["replayed"] == record["steps"] and record.get("real_window") is True
                        and record.get("driver") == "bombadil" and isinstance(record.get("digest"), str)
                        and re.fullmatch("[0-9a-f]{64}", record["digest"])
                        and record["digest"] == record.get("replay_digest"),
                        f"missing {backend or scope or 'platform'} {kind} native walk and replay")
    elif key == "enterprise.private-deployment":
        for mode in ("private_cloud", "offline"):
            require(data[mode]["installed"] is True and data[mode]["upgraded"] is True and
                    data[mode]["rolled_back"] is True, f"incomplete {mode} deployment")
        require(data["offline"]["external_network"] is False, "offline test used the public network")
    elif key == "wps.interchange":
        samples = data["samples"]
        require(type(samples) is dict and len(samples) >= 2000, "too few distinct real samples")
        formats = set()
        for file_hash, result in samples.items():
            require(re.fullmatch("[0-9a-f]{64}", file_hash) and result["licensed"] is True and
                    result["sanitized"] is True and result["real"] is True and result["independent_reopen"] is True
                    and re.fullmatch("[0-9a-f]{64}", result["output_sha256"]), "invalid compatibility sample")
            formats.add(result["format"])
        require(formats >= REQUIRED_FORMATS, "missing file formats")


def check_native_trace(root, base, kind, record, phase, scope, candidate, session=None):
    require(scope in PLATFORMS and kind in EDITORS and phase in ("walk", "replay"), "invalid native trace scope")
    if scope == "linux":
        require(session and session["backend"] in LINUX_BACKENDS, "missing Linux session identity")
        base = base / session["backend"]
    path = file_at(root, base / f"{kind}-{phase}.jsonl")
    raw, events = hashlib.sha256(), hashlib.sha256()
    # A second backend label, different seed, sequence nonce or metadata must
    # not disguise a copied action stream. Keep memory bounded over long walks.
    inputs = hashlib.sha256()
    first_input = first_state = None
    different_input = different_state = False
    count = 0
    with path.open("rb") as stream:
        for count, line in enumerate(stream, 1):
            raw.update(line)
            row = parse(line)
            require(row.pop("phase", None) == phase and type(row["seq"]) is int and row["seq"] == count
                    and row["format"] == kind and row["scope"] == scope and row["candidate"] == candidate["id"]
                    and row["artifact"] == candidate["builds"][scope]["artifact"]
                    and isinstance(row["action"], str) and row["action"].strip() and type(row["args"]) is dict
                    and re.fullmatch("[0-9a-f]{64}", row["state_sha256"]),
                    f"wrong {kind} native {phase} event at {count}")
            if scope == "linux":
                require(all(type(row.get(k)) is type(v) and row[k] == v for k, v in session.items()),
                        f"wrong {kind} {phase} Linux session at {count}")
                action = re.sub(r"[\s_.-]", "", row["action"].casefold())
                require(action and action not in ("noop", "nop", "idle", "none", "null"),
                        f"empty {kind} {phase} action at {count}")
                token = bytes.fromhex(canonical([row["action"], row["args"]]))
                inputs.update(token)
                if count == 1:
                    first_input, first_state = token, row["state_sha256"]
                different_input |= token != first_input
                different_state |= row["state_sha256"] != first_state
            events.update(bytes.fromhex(canonical(row)))
    require(count == record["steps"] and raw.hexdigest() == record[phase + "_sha256"]
            and events.hexdigest() == record["digest"], f"invalid native {kind} {phase} trace")
    if scope == "linux":
        require(different_input and different_state, f"constant Linux {kind} {phase} actions or state")
    return inputs.digest()


def check_native_sessions(root, base, data, scope, candidate):
    check_details("sdk.native", data, scope)
    files, actions = set(), set()
    for backend, session, formats in native_sessions(scope, data):
        for kind in EDITORS:
            record = formats[kind]
            for phase in ("walk", "replay"):
                if scope == "linux":
                    stat = file_at(root, base / backend / f"{kind}-{phase}.jsonl").stat()
                    identity = (stat.st_dev, stat.st_ino)
                    require(identity not in files, "reused Linux native trace file")
                    files.add(identity)
                inputs = check_native_trace(root, base, kind, record, phase, scope, candidate, session)
                if scope == "linux" and phase == "walk":
                    require((kind, inputs) not in actions, f"reused Linux {kind} action stream")
                    actions.add((kind, inputs))


def check_formal(root, files, report):
    # Compare declared models, controls and unit inventory against the protected
    # source snapshot. A statement that the proof gate passed is insufficient.
    from gate_formal import TLC_CONTROLS, check_desktop_proof
    formal, unit = report["formal"], report["unit"]
    require(formal["gate"] == "formal" and formal["ok"] is True and unit["gate"] == "unit"
            and unit["ok"] is True, "invalid formal or unit report")
    check_desktop_proof(formal.get("builtin"), files)
    smt = formal["smt"]
    require(smt["lock_sha256"] == files["verification/policy.lock"] and
            smt["policy_sha256"] == files["packages/koffice_policy/policy.k"] and
            smt["cert_verified"] is True and smt["freeze_ok"] is True and
            type(smt["z3_replayed"]) is int and type(smt["obligations_verified"]) is int and
            smt["obligations_verified"] == smt["z3_replayed"] >= 119, "invalid policy verification")
    locked = parse(file_at(root, "verification/models.lock").read_bytes())
    actual = {name.rsplit("/", 1)[-1]: value for name, value in files.items()
              if name.startswith("verification/tla/") and name.endswith((".cfg", ".tla"))}
    matched = {}
    for entry in formal["tla"]:
        model = entry["model"]
        require(type(entry["distinct_states"]) is int and entry["distinct_states"] > 0 and
                entry.get("negative_controls", []) == [c[2] for c in TLC_CONTROLS.get(model, [])],
                f"unchecked model or missing negative control {model}")
        for suffix in ("cfg", "tla"):
            matched[f"{model}.{suffix}"] = entry[suffix + "_sha256"]
    require(matched == actual == locked and len(matched) == 2 * len(formal["tla"]) > 0, "model set mismatch")
    names = [f"{path}::{name}" for path in sorted(files) if path.startswith("tests/") and path.endswith(".k")
             for name in re.findall(r"^fn\s+(test_[a-zA-Z0-9_]+)\s*\(",
                                    file_at(root, path).read_text(encoding="utf-8"), re.M)]
    require(names and names == unit["declared"] and type(unit["passed"]) is int and unit["passed"] == len(names)
            and type(unit["failed"]) is int and unit["failed"] == 0
            and unit["k_lock_sha256"] == files["k.lock"], "unit inventory mismatch")


def check_case(root, scope, row, record, source, candidate, files, *, base=None):
    key = row["id"]
    binding = row["binding"]
    require(binding, f"no reviewed test and oracle for {key}")
    if base is None:
        base = OUT / "evidence" / scope
    raw = file_at(root, base / "traces" / (key + ".json")).read_bytes()
    require(digest(raw) == record, "trace digest mismatch")
    trace = parse(raw)
    require(trace["id"] == key and trace["scope"] == scope and trace["source"] == source
            and trace["candidate"] == candidate["id"] and trace["artifact"] == candidate["builds"][scope]["artifact"]
            and trace["status"] == "passed", "wrong trace identity")
    test = binding["test"]
    require(trace["test"] == test and trace["test_sha256"] == files[test] and
            trace["binding_sha256"] == canonical(binding), "untracked or stale test or oracle")
    steps = trace["steps"]
    require(type(steps) is list and steps and all(isinstance(s, str) and s.strip() for s in steps),
            "missing executed steps")
    if key == "wps.interchange":
        require(steps == ["onsite-verify", "independent-reopen", "aggregate"]
                and set(trace) == {"id", "scope", "source", "candidate", "artifact", "status", "test",
                                   "test_sha256", "binding_sha256", "steps", "assertions"}
                and len(binding["assertions"]) == 1, "unexpected onsite trace fields or steps")
    if key.startswith("scenario."):
        require(steps == row["acl_steps"] and trace.get("driver") == "native" and
                trace.get("real_window") is True, f"incomplete or non-native scenario {key}")
    assertions = trace["assertions"]
    require(type(assertions) is list and len(assertions) == len(binding["assertions"]),
            "assertions differ from reviewed inventory")
    for i, (item, oracle) in enumerate(zip(assertions, binding["assertions"]), 1):
        name = oracle["name"]
        observed = file_at(root, base / "observations" / key / str(i)).read_bytes()
        require(item == {"name": name, "observed_sha256": digest(observed)}, f"observation mismatch {name}")
        data = parse(observed)
        if "expected" in oracle:
            require(canonical(data) == canonical(oracle["expected"]), f"independent oracle mismatch {name}")
        elif key in LIMITS:
            check_metrics(key, data)
        elif key == "sdk.native":
            check_native_sessions(root, base / "observations" / key, data, scope, candidate)
        elif key == "wps.interchange":
            from onsite_corpus import verify_summary, encode_summary
            require(verify_summary(data, scope, candidate, source) and observed == encode_summary(data),
                    "invalid onsite attestation")
        elif key in DETAILS:
            check_details(key, data)
        elif key == "sdk.formal":
            check_formal(root, files, data)
        else:
            raise ValueError(f"unrecognized oracle for {key}")
    return {"scope": scope, "trace": record, "test": test, "assertions": len(assertions)}


def assess_scope(root, scope, pin, rows, source, files, candidate):
    expected = {key for key, row in rows.items() if scope in row["required"]}
    result = {"required": len(expected), "verified": 0, "errors": []}
    base = OUT / "evidence" / scope
    try:
        require(pin is not None, "no reviewed signing authority")
        require(candidate, "missing or invalid enterprise candidate")
        raw = file_at(root, base / "index.json").read_bytes()
        verify_signature(root, scope, pin, raw, file_at(root, base / "index.sig"))
        manifest = parse(raw)
        require(manifest["gate"] == "ga-platform-v2" and manifest["scope"] == scope and
                manifest["source"] == source and manifest["candidate"] == candidate["id"] and manifest["mode"] ==
                ("private" if scope == "enterprise" else "native"), "wrong build, candidate, platform or mode")
        cases = manifest["cases"]
        require(type(cases) is dict and set(cases) <= expected, "unknown or out-of-scope requirement")
        build = candidate["builds"][scope]["artifact"]
        require(manifest["artifact"] == build, "wrong release artifact")
        result.update(index=digest(raw), artifact=build)
        if expected - cases.keys():
            result["errors"].append(f"missing {len(expected - cases.keys())} case receipts")
        for key, record in cases.items():
            try:
                info = check_case(root, scope, rows[key], record, source, candidate, files)
                rows[key]["verified"].append(info)
                rows[key]["stage"][scope] = "verified"
                result["verified"] += 1
            except ERRORS as exc:
                result["errors"].append(f"{key}: {exc}")
    except ERRORS as exc:
        result["errors"].append(str(exc))
    return result


def assess(root=ROOT, *, diagnostics=False):
    from enterprise_candidate import checked_candidate
    files = sources(root)
    rows = inventory(root)
    source = canonical(files)
    pins = parse(file_at(root, "verification/ga/authorities.json").read_bytes())
    require(set(pins) == set(SCOPES), "missing authority scope")
    active = [v for v in pins.values() if v is not None]
    require(len(set(active)) == len(active), "duplicate authority pin")
    candidate, candidate_error = None, None
    try:
        candidate = checked_candidate(root, files)
    except ERRORS as exc:
        candidate_error = str(exc)
    scopes = {s: assess_scope(root, s, pins[s], rows, source, files, candidate) for s in SCOPES}
    progress = {s: Counter() for s in SCOPES}
    if diagnostics and (root / LEDGER_REPORT).is_file():
        persistence = rows["enterprise.persistence"]
        try:
            persistence["local_postgres"] = postgres_diagnostic(root, files)
        except ERRORS as exc:
            persistence["local_postgres_error"] = str(exc)
    for key, row in rows.items():
        completed = {v["scope"] for v in row["verified"]}
        row["missing"] = [s for s in row["required"] if s not in completed]
        # Unsigned observations are informative only. They never reach verified
        # or affect the strict decision or the number of missing receipts.
        if diagnostics and candidate and row["binding"]:
            for scope in row["missing"]:
                trace = OUT / "evidence" / scope / "traces" / (key + ".json")
                if (root / trace).is_file():
                    try:
                        record = hash_file(file_at(root, trace))
                        check_case(root, scope, row, record, source, candidate, files)
                        row["stage"][scope] = "observed"
                    except ERRORS as exc:
                        row.setdefault("observation_errors", {})[scope] = str(exc)
        for scope, stage in row["stage"].items():
            progress[scope][stage] += 1
    missing = sum(len(row["missing"]) for row in rows.values())
    ready = candidate is not None and not missing and all(not data["errors"] for data in scopes.values())
    if ready:
        require(candidate == checked_candidate(root, files), "candidate changed during verification")
        require(source == canonical(sources(root)), "source changed during verification")
    return {"gate": "ga", "ok": ready, "source": source, "scopes": scopes, "progress": progress,
            "candidate": candidate, "candidate_error": candidate_error,
            "inventory": dict(Counter(row["group"] for row in rows.values())),
            "requirements": len(rows), "missing_receipts": missing, "matrix": list(rows.values())}


def dashboard(result, root=ROOT):
    folder = root / OUT
    require(folder.resolve() == folder, "unsafe dashboard location")
    folder.mkdir(parents=True, exist_ok=True)
    report = dict(result, gate="ga-readiness", ok=False, diagnostic_only=True)
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=folder, delete=False) as f:
        json.dump(report, f, ensure_ascii=False, indent=2)
        f.write("\n")
    Path(f.name).replace(folder / "report.json")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report-only", action="store_true")
    args = parser.parse_args()
    try:
        result = assess(diagnostics=args.report_only)
        if args.report_only:
            dashboard(result)
            print("Diagnostic dashboard only:", OUT / "report.json")
            stages = Counter(next(iter(row["stage"].values())) if len(set(row["stage"].values())) == 1
                             else "mixed" for row in result["matrix"])
            print("Requirement progress:", dict(stages))
        if result["candidate_error"]:
            print("Candidate unavailable:", result["candidate_error"])
        for scope, data in result["scopes"].items():
            print(f"{scope} {data['verified']}/{data['required']}", *data["errors"][:3])
        if args.report_only:
            return 0
        if not result["ok"]:
            print("GA BLOCKED", result["missing_receipts"], "missing receipts", file=sys.stderr)
            return 1
        print("GA verified", result["source"])
        return 0
    except ERRORS as exc:
        print("Invalid GA inventory or evidence:", exc, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
