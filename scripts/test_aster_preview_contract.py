"""Compare headless native preview failures and live reloads with the reference CLI."""
import argparse
from collections import Counter
from hashlib import sha256
from http.client import HTTPConnection
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
from urllib.parse import urlsplit
from zipfile import ZipFile

from test_aster_cell_styles import invoke
from toolchain import ROOT, aster_office_baseline, sha256_file


def rewrite(source, dest, changes):
    with ZipFile(source) as archive:
        parts = {key: archive.read(key) for key in archive.namelist()}
    parts.update(changes)
    with ZipFile(dest, "w") as archive:
        for key, data in parts.items():
            if data is not None:
                archive.writestr(key, data)


def live_reload(exe, source, broken):
    initial = source.read_bytes()
    args = [exe, "watch", source, "--port", "0", "--poll-ms", "50", "--timeout-ms", "12000", "--json"]
    with subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, encoding="utf-8") as proc:
        try:
            ready = json.loads(proc.stdout.readline())["data"]
            server = ready["server"]
            url = urlsplit(server["url"])
            if not ready["ready"] or url.hostname != "127.0.0.1" or server["pollIntervalMs"] != 50:
                raise AssertionError("Invalid watch startup receipt")

            def request(route):
                client = HTTPConnection(url.hostname, url.port, timeout=3)
                try:
                    client.request("GET", route + "?" + url.query)
                    response = client.getresponse()
                    if response.status != 200:
                        raise AssertionError((route, response.status))
                    return response.read()
                finally:
                    client.close()

            def wait(healthy):
                until = time.monotonic() + 3
                while time.monotonic() < until:
                    state = json.loads(request("/status"))
                    if state["healthy"] is healthy:
                        return state
                    time.sleep(.04)
                raise AssertionError("No watch status transition")

            def replace(content):
                other = source.with_suffix(".tmp")
                other.write_bytes(content)
                other.replace(source)

            first = wait(True)
            content = request("/preview")
            if sha256(content).hexdigest() != server["renderSha256"]:
                raise AssertionError("Watch receipt did not identify the loaded HTML")
            replace(broken.read_bytes())
            failed = wait(False)
            if failed["error"]["code"] != "use.office.xml_invalid" or not failed["error"]["message"]:
                raise AssertionError(failed["error"])
            if request("/preview") != content or failed["revision"] != first["revision"]:
                raise AssertionError("Invalid XML replaced the last valid preview")
            replace(initial)
            if wait(True) != first:
                raise AssertionError("Restoring the previous revision changed its version or status")
        finally:
            proc.terminate()
            proc.wait(timeout=5)
    if proc.returncode:
        raise AssertionError(("watch exit", proc.returncode))


def exercise(cli, aster):
    binaries = (aster.resolve(), cli.resolve())
    counts = Counter()
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        doc = folder / "预算 表.docx"
        invoke(aster, "create", doc)
        invoke(aster, "add", doc, "/body", "--type", "paragraph", "--text", "预算 <&> 1")
        wrong = folder / "renamed.xlsx"
        wrong.write_bytes(doc.read_bytes())
        missing = folder / "missing.docx"
        broken = folder / "broken.docx"
        rewrite(doc, broken, {"word/document.xml": b"<doc>"})
        ambiguous = folder / "ambiguous.docx"
        rewrite(doc, ambiguous, {"xl/workbook.xml": b"<workbook/>"})
        unknown = folder / "unknown.docx"
        rewrite(doc, unknown, {"word/document.xml": None})
        incomplete = folder / "incomplete.docx"
        rewrite(doc, incomplete, {"_rels/.rels": None})
        existing = folder / "已有.PNG"
        existing.write_bytes(b"preserve")
        target = folder / "预览.png"

        def reject(code, *args):
            for exe in binaries:
                observed = invoke(exe, *args, reject=True)
                if observed != "use." + code:
                    raise AssertionError((exe.name, args, observed, code))
                if target.exists() or existing.read_bytes() != b"preserve":
                    raise AssertionError("Failed preview changed the output")
            counts["paired_rejections"] += 1

        for path, code in ((missing, "package_open_failed"), (wrong, "package_kind_mismatch"),
                           (ambiguous, "package_kind_ambiguous"), (unknown, "package_kind_unknown"),
                           (incomplete, "package_part_missing"), (broken, "xml_invalid")):
            reject("office." + code, "view", path, "text")
            reject("office." + code, "view", path, "html", "--output", target)
            reject("office." + code, "watch", path, "--timeout-ms", "10")
        reject("office.package_open_failed", "view", missing, "text", "--timeout-ms", "10")
        reject("office.package_kind_mismatch", "view", wrong, "png", "--timeout-ms", "0", "--output", target)
        reject("cli.invalid_usage", "view", missing, "png", "--timeout-ms", "-1")
        reject("cli.invalid_usage", "view", doc, "annotated", "--limit", "-0")
        reject("cli.invalid_usage", "view", doc, "text", "--timeout-ms", "1")
        for mode in ("png", "screenshot"):
            reject("cli.invalid_usage", "view", doc, mode, "--output", "-")
            reject("cli.invalid_usage", "view", doc, mode, "--timeout-ms", "-0", "--output", target)
            reject("office.screenshot_output_invalid", "view", doc, mode, "--output", folder / "x.jpg")
            for value in ("0", "120001"):
                reject("office.screenshot_timeout_invalid", "view", doc, mode, "--timeout-ms", value, "--output", target)
            reject("office.screenshot_output_exists", "view", doc, mode, "--timeout-ms", "120000", "--output", existing)
        for option, value in (("--port", "-0"), ("--port", "65536"), ("--poll-ms", "49"),
                              ("--poll-ms", "10001"), ("--timeout-ms", "0"), ("--timeout-ms", "86400001")):
            timeout = [] if option == "--timeout-ms" else ["--timeout-ms", "10"]
            reject("cli.invalid_usage", "watch", doc, option, value, *timeout)
        for exe in binaries:
            finite = invoke(exe, "watch", doc, "--timeout-ms", "25")
            if finite["timeoutMs"] != 25 or finite["server"]["pollIntervalMs"] != 250:
                raise AssertionError("Invalid finite watch receipt")
            live_reload(exe, doc, broken)
            counts["watch_lifecycles"] += 1
        # A valid Aster screenshot would start a browser. Only the K renderer runs here.
        if invoke(cli, "view", doc, "png", "--output", target, "--timeout-ms", "1",
                  reject=True) != "use.browser.timeout" or target.exists():
            raise AssertionError("Timed out PNG preview left an artifact or reported an incorrect error")
        receipt = invoke(cli, "view", doc, "screenshot", "--output", target, "--timeout-ms", "120000")["result"]
        html = invoke(cli, "view", doc, "html")["result"]["content"].encode()
        if receipt["sourceHtmlSha256"] != sha256(html).hexdigest() or receipt["sha256"] != sha256_file(target):
            raise AssertionError("Invalid screenshot receipt")
        counts["native_png"] += 2
    return dict(hashes=[sha256_file(exe) for exe in binaries], **counts)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, default=ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli"))
    parser.add_argument("--aster", type=Path)
    args = parser.parse_args()
    print(json.dumps(exercise(args.cli, args.aster or aster_office_baseline()), sort_keys=True))
