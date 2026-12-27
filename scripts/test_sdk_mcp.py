"""Run the proposal-only MCP executable over live stdin/stdout pipes."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import threading
import time

from sdk_contract import CAPABILITIES, VERSION
from generate_fixtures import make_docx, make_minimal_pdf, make_pptx, make_xlsx


def check(condition, detail):
    if not condition:
        raise AssertionError(detail)


class Client:
    def __init__(self, binary, path):
        self.proc = subprocess.Popen([str(binary), "--kind", path.suffix[1:], "--file", str(path)],
                                     cwd=path.parent, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, encoding="utf-8")
        self.timer = threading.Timer(30, self.proc.kill)
        self.timer.start()
        self.count = 0

    def close(self):
        try:
            self.proc.stdin.close()
            rc = self.proc.wait(timeout=5)
            check(rc == 0, f"SDK MCP exit {rc}: {self.proc.stderr.read()}")
        finally:
            self.timer.cancel()
            if self.proc.poll() is None:
                self.proc.kill()
                self.proc.wait()
            self.proc.stdout.close()
            self.proc.stderr.close()

    def send(self, request):
        self.proc.stdin.write(json.dumps(request, ensure_ascii=False) + "\n")
        self.proc.stdin.flush()

    def malformed(self, line, code, response_id=None):
        self.proc.stdin.write(line + "\n")
        self.proc.stdin.flush()
        response = json.loads(self.proc.stdout.readline())
        check(response["id"] == response_id and response["error"]["code"] == code, response)
        self.count += 1

    def rpc(self, method, params, error=None):
        self.count += 1
        request_id = self.count if self.count % 2 else f'请求 "{self.count}"'
        self.send(dict(jsonrpc="2.0", id=request_id, method=method, params=params))
        response = json.loads(self.proc.stdout.readline())
        check(response["jsonrpc"] == "2.0" and response["id"] == request_id, response)
        if error is not None:
            check("result" not in response and response["error"]["code"] == error, response)
            return None
        check("error" not in response, response)
        return response["result"]

    def call(self, name, arguments=None, *, denied=False, error=None):
        result = self.rpc("tools/call", dict(name=name, arguments=arguments or {}), -32602 if denied else None)
        if denied:
            return None
        content, = result["content"]
        check(content["type"] == "text" and result["isError"] is (error is not None), result)
        data = json.loads(content["text"])
        if error is not None:
            check(data["code"] == error, data)
        return data


def handshake(client):
    hello = client.rpc("initialize", dict(protocolVersion="2024-11-05", capabilities={},
                                          clientInfo={"name": "koffice-sdk-test", "version": "1"}))
    check("tools" in hello["capabilities"] and hello["protocolVersion"] == "2024-11-05", hello)
    check(hello["serverInfo"]["version"] == VERSION, hello)
    client.send(dict(jsonrpc="2.0", method="notifications/initialized"))
    listed = client.rpc("tools/list", {})["tools"]
    schemas = {t["name"]: t["inputSchema"] for t in listed}
    check(len(listed) == 6 and set(schemas) == {"capabilities", "snapshot", "inspect", "query",
                                                "propose", "preview"}, listed)
    commands = schemas["propose"]["properties"]["commands"]["items"]["oneOf"]
    required = {item["properties"]["action"]["const"]: set(item["required"]) for item in commands}
    check(len(commands) == 8 and required == {
        "format_markdown": {"action", "command", "start", "end", "expected"},
        "type_text": {"action", "text"}, "add_slide": {"action", "text"},
        "set_cell": {"action", "row", "col", "text"}, "rotate_pdf": {"action", "delta"},
        "replace_text": {"action", "find", "text"},
        "set_number": {"action", "row", "col", "number"},
        "set_formula": {"action", "row", "col", "formula"},
    }, commands)
    check(all(s["type"] == "object" and s["additionalProperties"] is False
              for s in [*schemas.values(), *commands]), listed)
    capabilities = client.call("capabilities")
    check(capabilities == CAPABILITIES, capabilities)
    check(capabilities["ai"] == "host-approval" and capabilities["maxBatch"] == 32, capabilities)
    check("replace_text" in capabilities["commands"]["docx"] and
          {"set_number", "set_formula"} <= set(capabilities["commands"]["xlsx"]), capabilities)


def rejections(client, source, proposal):
    other = str(source.with_name("private.md"))
    client.malformed("{", -32700)
    client.malformed("x" * 1114113, -32600)
    client.malformed(r'{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"query",'
                     r'"arguments":{"term":"原件","\u0074erm":"secret"}}}', -32602, 5)
    check(client.rpc("ping", {}) == {}, "Server did not recover after bad frames")
    for name in ("inspect", "snapshot", "capabilities"):
        client.call(name, {"file": other}, denied=True)
    client.call("query", {"term": "secret", "path": other}, denied=True)
    client.call("query", {"term": ""}, error="invalid_argument")
    for key, value in (("actor", "host"), ("approved", True), ("output", other), ("session", 99)):
        client.call("propose", {**proposal, key: value}, denied=True)
    client.call("propose", {**proposal, "expectedRevision": 1}, error="stale_revision")
    client.call("propose", {**proposal, "ttlMs": 0}, error="invalid_argument")
    for forbidden in ({"action": "save", "file": other}, {"action": "approve"},
                      {"action": "type_text", "text": "bad", "path": other}):
        client.call("propose", dict(proposal, commands=proposal["commands"] + [forbidden]),
                    error="command_rejected")
    # A notification must not stage a proposal or leave a response queued.
    client.send(dict(jsonrpc="2.0", method="tools/call", params=dict(name="propose", arguments=proposal)))
    check(client.call("snapshot")["proposal"] == 0, "Rejected input staged a proposal")
    # The host can move the original after opening. Queries keep using the original bytes.
    moved = source.with_name("moved.md")
    source.rename(moved)
    try:
        check(client.call("query", {"term": "原件"})["matches"] == 1, "Re-read the document from disk")
        check(client.call("query", {"term": "secret"})["matches"] == 0, "Read another document")
    finally:
        moved.rename(source)
    expired = client.call("propose", dict(proposal, ttlMs=1))
    time.sleep(0.03)
    client.call("preview", {"proposalId": expired["proposalId"]}, error="proposal_expired")


def exercise(binary, path, command, metric, increment, rejected=()):
    client = Client(binary, path)
    try:
        handshake(client)
        before = client.call("inspect")
        state = client.call("snapshot")
        check(state["kind"] == path.suffix[1:] and not state["dirty"] and state["revision"] == 0, state)
        commands = command if isinstance(command, list) else [command]
        proposal = {"expectedRevision": state["revision"], "commands": commands}
        for invalid in rejected:
            batch = invalid if isinstance(invalid, list) else [invalid]
            client.call("propose", dict(proposal, commands=batch), error="command_rejected")
            check(client.call("snapshot") == state and client.call("inspect") == before,
                  "Rejected pilot command changed the current session")
        if path.suffix == ".md":
            rejections(client, path, proposal)
        receipt = client.call("propose", proposal)
        proposal_id = receipt["proposalId"]
        check(proposal_id > 0 and receipt["approved"] is False, receipt)
        handle = {"proposalId": proposal_id}
        preview = client.call("preview", handle)
        check(preview["operations"] == commands and preview["actor"] == "mcp"
              and preview["id"] == proposal_id and not preview["approved"] and preview["baseRevision"] == 0
              and preview["before"] == before and preview["after"][metric] == before[metric] + increment, preview)
        client.call("propose", proposal, error="busy")
        client.call("preview", {"proposalId": proposal_id + 1}, error="stale_revision")
        client.call("preview", dict(handle, approved=True), denied=True)
        for tool in ("approve", "decide", "apply_proposal", "commit", "save", "office_open", "office_save"):
            client.call(tool, dict(handle, file=str(path), approved=True), denied=True)
        client.rpc("approve", handle, -32601)
        check(client.call("preview", handle) == preview, "Approval or preview changed")
        check(client.call("snapshot") == dict(state, proposal=proposal_id), "Published a staged proposal")
        check(client.call("inspect") == before, "Document changed during review")
        return client.count
    finally:
        client.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("binary", type=Path)
    binary = parser.parse_args().binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="koffice-sdk-mcp-") as tmp:
        root = Path(tmp)
        (root / "private.md").write_text("secret", encoding="utf-8")
        (root / "原件.md").write_text("# 原件\n", encoding="utf-8")
        make_docx(root / "原件.docx", ["Hello"])
        make_xlsx(root / "原件.xlsx", [["Hello"]])
        make_pptx(root / "原件.pptx", ["Hello"])
        make_minimal_pdf(root / "原件.pdf", "Hello")
        inputs = {p: (p.read_bytes(), p.stat().st_mtime_ns) for p in root.iterdir()}
        count = 0
        for kind, command, metric, delta in [
            ("md", {"action": "type_text", "text": '# "commands" 预览'}, "headings", 1),
            ("docx", {"action": "type_text", "text": "甲 & <乙>"}, "paragraphs", 1),
            ("xlsx", {"action": "set_cell", "row": 0, "col": 1, "text": "17"}, "cells", 1),
            ("pptx", {"action": "add_slide", "text": "新页"}, "slides", 1),
            ("pdf", {"action": "rotate_pdf", "page": 0, "delta": 90}, "rotation", 90),
        ]:
            count += exercise(binary, root / f"原件.{kind}", command, metric, delta)
        md = dict(action="format_markdown", command="bold", start=2, end=4, expected="原件")
        count += exercise(binary, root / "原件.md", md, "headings", 0, [
            dict(md, expected="旧稿"), dict(md, start=-1), dict(md, end=5), dict(md, command="bogus"),
            dict(md, command="link", argument="javascript:alert(1)"), dict(md, extra=1), [md, md],
        ])
        replace = dict(action="replace_text", find="ell", text="甲方 & <乙方>")
        count += exercise(binary, root / "原件.docx", replace, "paragraphs", 0, [
            dict(replace, find="missing"), dict(replace, find="l"), dict(replace, find=""),
            dict(replace, text="ell"), dict(replace, scope="all"), [replace, replace],
        ])
        number = dict(action="set_number", sheet=0, row=0, col=1, number="123.45")
        formula = dict(action="set_formula", sheet=0, row=0, col=2, formula="=B1+1")
        count += exercise(binary, root / "原件.xlsx", [number, formula], "cells", 2, [
            dict(number, number=123), dict(number, number="NaN"), dict(number, text="also"),
            dict(formula, formula="B1+1"), dict(formula, formula="=1suffix"),
            [number, dict(formula, formula="=1/0")], [number, dict(formula, formula="=C1+1")],
        ])
        bad = subprocess.run([str(binary), "--kind", "xlsx", "--file", str(root / "原件.md")],
                             cwd=root, input=b"", capture_output=True, timeout=10)
        check(bad.returncode == 2 and not bad.stdout, "Accepted mismatched input")
        check({p: (p.read_bytes(), p.stat().st_mtime_ns) for p in root.iterdir()} == inputs,
              "SDK MCP wrote a host file")
        print(f"SDK MCP passed (5 formats, 6 tools, {count} RPCs, no filesystem changes)")


if __name__ == "__main__":
    main()
