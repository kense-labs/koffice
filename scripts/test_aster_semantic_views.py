"""Exercise semantic reads with native CLI, terminal output and open MCP sessions."""
import argparse
from collections import Counter
from hashlib import sha256
import json
import os
from pathlib import Path
import subprocess
import tempfile

from aster_mcp import server
from test_aster_cell_styles import invoke
from test_aster_word_query import fill_stories
from toolchain import ROOT, aster_office_baseline, sha256_file


def populate(exe, file):
    def run(action, *args):
        invoke(exe, action, file, *args)

    run("create")
    if file.suffix == ".docx":
        run("add", "/body", "--type", "paragraph", "--text", 'é "标题" 😀')
        run("add", "/body", "--type", "table", "--columns", "2")
        run("set", "/body/tbl[1]/tr[1]/tc[1]", "--text", "A & B")
        run("add", "/body/p[1]", "--type", "hyperlink", "--url", "https://example.org", "--text", "More")
        run("add", "/body/p[1]", "--type", "comment", "--text", "Check", "--author", "李")
        run("add-part", "/", "--type", "header")
        run("add-part", "/", "--type", "footer")
        fill_stories(file)
    elif file.suffix == ".xlsx":
        run("add", "/Sheet1", "--type", "table", "--name", "Sales", "--range", "A1:B4",
            "--table-column", "Title", "--table-column", "Rate")
        run("set", "/Sheet1/A2", "--text", "First item")
        run("set", "/Sheet1/B2", "--number", "0.125", "--number-format", "0.0%")
        run("set", "/Sheet1/C2", "--formula", "B2+1")
        run("add", "/Sheet1/A2", "--type", "comment", "--text", "Check", "--author", "李")
        run("add", "/", "--type", "worksheet", "--name", "季度 2")
        run("set", "/季度 2/F9", "--number", "46327", "--number-format", "yyyy-mm-dd")
    else:
        run("add", "/", "--type", "slide", "--text", "标题")
        run("add", "/slide[1]", "--type", "shape", "--text", "Body")
        run("add", "/slide[1]", "--type", "table", "--columns", "2")
        run("set", "/slide[1]/table[1]/tr[1]/tc[1]/paragraph[1]", "--text", "A & B")
        run("add", "/", "--type", "slide", "--text", "第二页")


def rendered_metadata(data):
    content = data["content"].encode("utf-8")
    if data["byteLength"] != len(content) or data["sha256"] != sha256(content).hexdigest():
        raise ValueError("Rendered content does not match its receipt")
    return {key: data[key] for key in ("kind", "format", "mediaType", "unitCount")}


def cli_error(exe, file, mode, args):
    proc = subprocess.run([exe, "view", file, mode, *args, "--json"], capture_output=True, timeout=30)
    payload = json.loads(proc.stdout or proc.stderr)
    if proc.returncode != 1 or payload["ok"] or not payload["error"]["message"]:
        raise ValueError(("Unexpected view error", mode, args, payload))
    error = payload["error"]
    return error["code"], error.get("details", {})


def exercise(cli, reference):
    binaries = (reference.resolve(strict=True), cli.resolve(strict=True))
    hashes = [sha256_file(binary) for binary in binaries]
    if hashes[0] == hashes[1]:
        raise ValueError("The two programs must be distinct")
    totals = Counter()

    def compare(label, values):
        a, b = values
        if a != b:
            left, right = (json.dumps(item, ensure_ascii=False, sort_keys=True) for item in values)
            start = next((i for i, pair in enumerate(zip(left, right)) if pair[0] != pair[1]), 0)
            raise ValueError((ext, mode, label, left[max(0, start-100):start+280], right[max(0, start-100):start+280]))
        totals[label] += 1

    with tempfile.TemporaryDirectory(prefix="Office 视图 ") as root:
        folder = Path(root).resolve()
        with server(binaries[0], folder, accept_rpc_errors=True) as aster, \
                server(binaries[1], folder, accept_rpc_errors=True) as local:
            clients = (aster, local)
            for ext in ("docx", "xlsx", "pptx"):
                file = folder / ("视 图." + ext)
                populate(binaries[0], file)
                original = file.read_bytes()
                for client in clients:
                    if "code" in client("open", session=ext, file=str(file), readOnly=True):
                        raise ValueError(("Could not open", ext))
                for mode in ("text", "outline", "stats", "annotated", "issues", "html", "svg"):
                    args = ("--limit", "2") if mode in ("annotated", "issues") else ()
                    kwargs = dict(limit=2) if args else {}
                    results = [invoke(exe, "view", file, mode, *args) for exe in binaries]
                    sessions = [client("view", session=ext, view=mode, **kwargs) for client in clients]
                    for session, result in zip(sessions, results):
                        compare("mcp", [result, dict(view=session["view"], result=session["result"])])
                    if mode in ("html", "svg"):
                        compare("rendered", [rendered_metadata(result["result"]) for result in results])
                        continue
                    compare("cli", results)
                    compare("terminal", [subprocess.run([exe, "view", file, mode, *args], check=True, timeout=30,
                                                        capture_output=True).stdout.decode("utf-8") for exe in binaries])
                    compare("alias", [results[0], invoke(binaries[1], "view", file, mode[0], *args)])
                for mode, args, options in (("annotated", (), {}), ("issues", ("--type", "content"), dict(issueType="content"))):
                    results = [invoke(exe, "view", file, mode, *args)["result"] for exe in binaries]
                    compare("complete", results)
                    for client in clients:
                        compare("mcp", [results[0], client("view", session=ext, view=mode, **options)["result"]])
                for mode, args in (("markdown", ()), ("text", ("--limit", "2")), ("issues", ("--limit", "0")),
                                   ("issues", ("--type", "unknown")),
                                   ("screenshot", ("--output", "bad.png", "--timeout-ms", "0")),
                                   ("annotated", ("--limit", "1001")), ("outline", ("--type", "structure")),
                                   ("stats", ("--timeout-ms", "10")), ("text", ("--page", "1"))):
                    compare("cli_error", [cli_error(exe, file, mode, args) for exe in binaries])
                for mode, kwargs in (("markdown", {}), ("text", {"limit": 1}), ("issues", {"limit": 0}),
                                     ("annotated", {"limit": 1001}), ("outline", {"issueType": "structure"}),
                                     ("screenshot", {}), ("screenshot", {"output": "bad.png", "timeoutMs": 120001}),
                                     ("html", {"output": "preview.html"}), ("text", {"offset": 2})):
                    errors = [client("view", session=ext, view=mode, **kwargs) for client in clients]
                    if any("code" not in error or not error.get("message") for error in errors):
                        raise ValueError(("Unexpected accepted view", mode, kwargs))
                    compare("mcp_error", [(error["code"], error.get("details")) for error in errors])
                if file.read_bytes() != original:
                    raise ValueError(("View modified input", file))
            ext, mode = "docx", "annotated"
            long_file = folder / "截断.docx"
            invoke(binaries[0], "create", long_file)
            invoke(binaries[0], "add", long_file, "/body", "--type", "paragraph", "--text", "甲" * 1365 + "😀X")
            records = [invoke(exe, "view", long_file, mode, "--limit", "1")["result"] for exe in binaries]
            compare("unicode", records)
            if not records[1]["truncated"] or not records[1]["entries"][0]["textTruncated"]:
                raise AssertionError("Expected a complete Unicode prefix and a truncated entry list")
            # Flat KOffice actions affect only their session, and only after a successful transaction.
            ext, mode = "xlsx", "text"
            legacy = dict(command="set-number", path="/Sheet1/A1", value=12)
            standard = dict(operation="set-cell-value", path="/Sheet1/A1", value=dict(type="number", value="34"))
            scratch = str(folder / "兼容.xlsx")
            local("create", session="flat", file=scratch)
            local("apply_batch", session="flat", mutations=[legacy])
            compare("legacy", [local("view", session="flat", view="text")["result"]["text"], "12"])
            invalid = local("apply_batch", session="flat", mutations=[dict(standard, path="/Missing/A1")])
            if "code" not in invalid:
                raise AssertionError("Invalid target unexpectedly changed the session")
            compare("legacy", [local("view", session="flat", view="text")["result"]["text"], "12"])
            compare("legacy", [client("view", session="xlsx", view="text")["result"] for client in clients])
            local("apply_batch", session="flat", mutations=[standard])
            compare("legacy", [local("view", session="flat", view="text")["result"]["text"], "/Sheet1/A1=34"])
            local("apply_batch", session="flat", mutations=[legacy])
            local("save", session="flat")
            local("close", session="flat")
            local("open", session="reopened", file=scratch, readOnly=True)
            compare("legacy", [local("view", session="reopened", view="text")["result"]["text"], "/Sheet1/A1=12"])
            mode = "text"
            compare("mcp_error", [client("view", session="missing", view="text", limit=3)["code"] for client in clients])
    return dict(hashes=hashes, **totals)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
