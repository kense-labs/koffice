"""Exercise bounded semantic text searches and replacements via CLI and live MCP."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from threading import Timer

from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file


TEXT = "ÉTÉ σΣς kKsſ ßẞ ss Foo Foo Foo 你😀９ " + "0" * 210
CASES = (
    ("docx", ("add", "/body", "--type", "paragraph"), "/body/p[1]/r[1]"),
    ("pptx", ("add", "/", "--type", "slide"), "/slide[1]/shape[1]/paragraph[1]/run[1]"),
    ("xlsx", ("set", "/Sheet1/A1"), "/Sheet1/A1:B2"),
)


def mcp(binary, source, calls, counts):
    with TemporaryDirectory(dir=source.parent) as home:
        env = {k: v for k, v in os.environ.items() if k.upper() in ("PATH", "SYSTEMROOT", "WINDIR")}
        env.update(HOME=home, USERPROFILE=home, TMPDIR=home, TEMP=home, TMP=home)
        with subprocess.Popen([binary, "mcp"], env=env, cwd=source.parent, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, text=True, encoding="utf-8") as proc:
            def send(**request):
                proc.stdin.write(json.dumps(dict(jsonrpc="2.0", **request)) + "\n")
                proc.stdin.flush()
                if "id" in request:
                    result = json.loads(proc.stdout.readline())
                    if result["id"] != request["id"]:
                        raise ValueError(result)
                    return result

            timer = Timer(60, proc.kill)
            timer.start()
            try:
                send(id=0, method="initialize", params=dict(protocolVersion="2024-11-05", capabilities={},
                                                           clientInfo=dict(name="text", version="1")))
                send(method="notifications/initialized")
                results = []
                for i, (tool, arguments) in enumerate([("open", dict(file=source.name)), *calls], 1):
                    params = dict(name="office_" + tool, arguments=dict(session="text", **arguments))
                    response = send(id=i, method="tools/call", params=params)
                    counts["tools"] += 1
                    if "error" in response:
                        raise ValueError(response)
                    info = response["result"]
                    data = json.loads(info["content"][0]["text"])
                    if i == 1:
                        if info.get("isError") or data["dirty"]:
                            raise ValueError(data)
                    elif info.get("isError"):
                        results.append(data["code"])
                    elif tool == "apply_batch":
                        results.append(data["result"]["textReplacements"][0])
                    else:
                        results.append(data["result"])
                return results
            finally:
                proc.stdin.close()
                proc.wait()
                timer.cancel()
                if proc.returncode:
                    raise ValueError((binary, proc.returncode))


def exercise(cli, reference):
    binaries = [p.resolve(strict=True) for p in (reference, cli)]
    hashes = [sha256_file(b) for b in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    counts = Counter()

    def check(expected, actual, label):
        if expected != actual:
            raise ValueError((label, str(expected)[:400], str(actual)[:400]))
        counts["checks"] += 1

    def call(binary, *args, reject=False):
        counts["commands"] += 1
        return invoke(binary, *args, reject=reject)

    with TemporaryDirectory(prefix="KOffice 查找 ") as folder:
        for ext, (verb, *args), path in CASES:
            source = Path(folder) / ("查找 文本." + ext)
            call(reference, "create", source)
            call(reference, verb, source, *args, "--text", TEXT)
            if ext == "docx":
                call(reference, "add", source, "/body", "--type", "paragraph", "--text", "Foo σ")
            elif ext == "pptx":
                call(reference, "add", source, "/", "--type", "slide", "--text", "Foo σ")
            else:
                call(reference, "set", source, "/Sheet1/C1", "--text", "Foo σ")
            before = source.read_bytes()
            calls, expected = [], []
            cases = [("/", "Foo", "literal", 2), (path, "Foo", "literal", 3), (path, "foo", "literal", 200),
                     (path, "0", "literal", None), (path, "0", "literal", 200),
                     (path, "été", "literal", 1), (path, "Foo", "literal", 201),
                     (path, "Foo", "literal", 0)]
            for pattern in ("(?i)été", "(?i)σ", "(?i)ß", "(?i)k", "(?i)s", "(?i)[a-z]+",
                            "(?i)[^a-z]+", "(?i:foo)", "(?i)é(?-i:T)é", "(?i)\\xC9", "(?i)\\x4B",
                            r"(?i)[éΣ]+", r"(?i)[α-ω]+", r"(?i)[^σ]+", r"(?i)\x{03a3}",
                            r"(?i)\u03a3", r"(?i)\U000003a3", r"\u{4e00}", r"\U{1f600}",
                            r"[\x00-\xFF]+", r"[\x00-\x{10ffff}]+", r"[\u4e00-\u9fff]+",
                            r"[^\x00-\uFFFF]+", r"[\d你]+", r"\x{2e}", r"\uD800", r"\x{110000}", r"[é-A]"):
                cases.append((path, pattern, "regex", 4))
            for scope, needle, mode, limit in cases:
                invalid_limit = limit is not None and limit not in range(1, 201)
                reject = invalid_limit or needle in (r"\uD800", r"\x{110000}", r"[é-A]")
                flags = ["--regex"] if mode == "regex" else []
                if limit is not None:
                    flags += ["--limit", str(limit)]
                pair = [call(b, "find", source, scope, "--find", needle, *flags,
                             reject=reject) for b in binaries]
                answers = [r if reject else r["result"] for r in pair]
                check(*answers, (ext, scope, needle, limit))
                expected.append("use.office.text_find_limit_invalid" if invalid_limit else answers[0])
                if needle == "0":
                    result = answers[0]
                    check((210, True, limit or 50), (result["matchCount"], result["truncated"], len(result["matches"])), ext)
                params = dict(find=needle, path=scope, mode=mode)
                if limit is not None:
                    params["limit"] = limit
                calls.append(("find", params))
            rx, replacement = "(?i)(?<sigma>σ)", "<$1>"
            outputs = []
            for i, binary in enumerate(binaries):
                dest = Path(folder) / (str(i) + "." + ext)
                edit = ["set", source, path, "--find", rx, "--replace", replacement, "--regex", "--occurrence"]
                for pos, error in ((0, "text_occurrence_invalid"), (4, "text_occurrence_missing")):
                    failure = call(binary, *edit, str(pos), "--output", dest, reject=True)
                    check("use.office." + error, failure, (ext, pos))
                    check(False, dest.exists(), (ext, pos, "no output"))
                changed = call(binary, *edit, "2", "--output", dest)
                found = call(binary, "find", dest, "/", "--find", "<Σ>")["result"]
                check(1, found["matchCount"], (ext, "capture preserved"))
                outputs.append((changed["result"], found))
            check(*outputs, (ext, "persisted replacement"))
            action = dict(operation="replace-text", path=path,
                          replacement=dict(find=rx, replace=replacement, mode="regex", occurrence=2))
            calls.extend([("apply_batch", dict(mutations=[action])), ("find", dict(find="<Σ>", mode="literal"))])
            expected.extend(outputs[0])
            for b in binaries:
                replies = mcp(b, source, calls, counts)
                for case, left, right in zip(calls, expected, replies):
                    check(left, right, (ext, b.name, case))
            # K deliberately rejects assertions and properties it cannot represent.
            for expr in (r"\bFoo\b", r"\Boo", r"\p{L}+", r"\P{L}+"):
                valid = call(reference, "find", source, path, "--find", expr, "--regex")
                check(True, valid["matches"] > 0, ("reference supports", expr))
                dest = Path(folder) / ("unsupported." + ext)
                issue = call(cli, "set", source, path, "--find", expr, "--regex",
                             "--replace", "bad", "--output", dest, reject=True)
                check("use.office.text_regex_invalid", issue, (ext, expr))
                check(False, dest.exists(), (ext, "unsupported regex"))
            check(before, source.read_bytes(), (ext, "source unchanged"))
    return dict(hashes=hashes, **counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
