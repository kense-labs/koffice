"""Exercise the loopback preview against a real, independently edited Office file."""
from hashlib import sha256
from http.client import HTTPConnection
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from urllib.parse import urlsplit

CLI = Path(__file__).resolve().parents[1] / "target/bin/koffice-cli"


class LivePreview(unittest.TestCase):
    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.file = Path(home.name) / "工作 表.xlsx"
        self.invoke("create", self.file)

    def invoke(self, *args, error=None):
        result = subprocess.run([CLI, *args, "--json"], capture_output=True, timeout=10,
                                encoding="utf-8", stdin=subprocess.DEVNULL)
        envelope = json.loads(result.stdout)
        self.assertEqual(result.returncode, int(error is not None), envelope)
        if error:
            self.assertEqual(envelope["error"]["code"], error)
        else:
            return envelope["data"]

    def test_watch_bounds_and_finite_lifetime(self):
        for flag, value in (("--port", 65536), ("--timeout-ms", 0), ("--timeout-ms", 86400001),
                            ("--poll-ms", 49), ("--poll-ms", 10001)):
            with self.subTest(flag=flag, value=value):
                self.invoke("watch", self.file, flag, str(value), error="use.cli.invalid_usage")
        self.invoke("watch", self.file, "--timeout-ms", "20", "--json", error="use.cli.invalid_usage")
        for name, kind in (("report.docx", "word"), ("deck.pptx", "presentation")):
            path = self.file.with_name(name)
            self.invoke("create", path)
            data = self.invoke("watch", path, "--timeout-ms", "20")
            self.assertEqual(data["timeoutMs"], 20)
            self.assertEqual(data["server"]["kind"], kind)
            self.assertEqual(data["server"]["pollIntervalMs"], 250)
        wrong = self.file.with_suffix(".docx")
        wrong.write_bytes(self.file.read_bytes())
        self.invoke("watch", wrong, "--timeout-ms", "20", error="use.office.package_kind_mismatch")
        self.file.unlink()
        self.invoke("watch", self.file, "--timeout-ms", "20", error="use.office.package_open_failed")

    def test_live_updates_and_recovery(self):
        proc = subprocess.Popen([CLI, "watch", self.file, "--port", "0", "--poll-ms", "50",
                                 "--timeout-ms", "10000", "--json"], stdout=subprocess.PIPE,
                                stdin=subprocess.DEVNULL, encoding="utf-8")
        with proc:
            try:
                data = json.loads(proc.stdout.readline())["data"]
                self.assertIs(data["ready"], True)
                server = data["server"]
                url = urlsplit(server["url"])
                self.assertEqual(url.hostname, "127.0.0.1")
                self.assertEqual(url.netloc, server["address"])
                self.assertEqual(server["documentName"], self.file.name)
                self.assertEqual(server["kind"], "spreadsheet")
                self.assertEqual(server["pollIntervalMs"], 50)
                original = self.file.read_bytes()
                self.assertEqual(server["revision"], {
                    "archiveBytes": len(original), "sha256": sha256(original).hexdigest()})

                def request(path, **headers):
                    conn = HTTPConnection(url.hostname, url.port, timeout=3)
                    self.addCleanup(conn.close)
                    conn.request("GET", path, headers=headers)
                    res = conn.getresponse()
                    self.addCleanup(res.close)
                    return res

                self.assertEqual(request("/").status, 404)
                self.assertEqual(request("/?" + url.query, Host="example.invalid").status, 404)
                page = request("/?" + url.query)
                self.assertEqual(page.status, 200)
                self.assertIn("frame-ancestors 'none'", page.headers["Content-Security-Policy"])
                self.assertNotIn(self.file.name.encode(), page.read())
                cookie = page.headers["Set-Cookie"].split(";")[0]
                preview = request("/preview", Cookie=cookie)
                self.assertEqual(preview.headers["Cache-Control"], "no-store")
                html = preview.read()
                self.assertEqual(sha256(html).hexdigest(), server["renderSha256"])
                self.assertIn(b"EventSource", request("/watch.js", Cookie=cookie).read())
                stream = request("/events?" + url.query)
                self.assertEqual(stream.headers.get_content_type(), "text/event-stream")

                def event(expected, version):
                    fields = {}
                    while True:
                        line = stream.readline()
                        self.assertTrue(line, "Event stream ended early")
                        if not line.strip():
                            break
                        name, value = line.decode().strip().split(": ", 1)
                        fields[name] = value
                    self.assertEqual(fields["event"], expected)
                    state = json.loads(fields["data"])
                    self.assertEqual(state["version"], version)
                    self.assertEqual(state, json.load(request("/status", Cookie=cookie)))
                    return state

                self.assertTrue(event("snapshot", 1)["healthy"])
                self.file.write_bytes(b"invalid")
                self.assertFalse(event("render-error", 1)["healthy"])
                self.assertEqual(request("/preview", Cookie=cookie).read(), html)
                self.file.write_bytes(original)
                self.assertTrue(event("snapshot", 1)["healthy"])
                self.invoke("set", self.file, "/Sheet1/A1", "--text", "live <update>")
                updated = event("snapshot", 2)
                self.assertNotEqual(updated["renderSha256"], server["renderSha256"])
                self.assertIn(b"live &lt;update&gt;", request("/preview", Cookie=cookie).read())
            finally:
                if proc.poll() is None:
                    proc.terminate()
        self.assertEqual(proc.returncode, 0)

    def test_screenshot_options(self):
        self.invoke("view", self.file, "text", "--timeout-ms", "100", error="use.cli.invalid_usage")
        self.invoke("view", self.file, "screenshot", "--timeout-ms", "100", error="use.cli.invalid_usage")
        target = self.file.with_suffix(".png")
        for timeout in ("0", "120001"):
            self.invoke("view", self.file, "png", "--output", target, "--timeout-ms", timeout,
                        error="use.office.screenshot_timeout_invalid")
        self.invoke("view", self.file, "png", "--output", self.file, error="use.office.screenshot_output_invalid")
        self.invoke("view", self.file, "png", "--output", target, "--timeout-ms", "1",
                    error="use.browser.timeout")
        self.assertFalse(target.exists())
        target.write_bytes(b"keep")
        self.invoke("view", self.file, "png", "--output", target, error="use.office.screenshot_output_exists")
        self.assertEqual(target.read_bytes(), b"keep")


if __name__ == "__main__":
    unittest.main()
