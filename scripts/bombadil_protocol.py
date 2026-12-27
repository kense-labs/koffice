"""Replayable Bombadil actions against the local CLI and its stdio MCP server."""
import json
import os
import shutil
import subprocess
import xml.etree.ElementTree as ET
from pathlib import Path
from zipfile import ZipFile

from gate_ab_cli_mcp import REQUIRED_M1_MCP_TOOLS, run_cli
from generate_fixtures import make_minimal_pdf
from toolchain import ROOT, sha256_file


CLI = ROOT / "target/bin" / ("koffice-cli.exe" if os.name == "nt" else "koffice-cli")
SESSION = "bombadil"
WRITES_SOURCE = {"cli.replace", "cli.collab", "mcp.edit", "mcp.sheet", "mcp.slides"}
ACTOR = dict(artifactId="trial", actorId="alice", kind="markdown", mode="edit")


def _check(condition, message):
    if not condition:
        raise AssertionError(message)


def _cli(*args, error=None):
    rc, data, stderr = run_cli(CLI, [*map(str, args), "--json"])
    ok = error is None
    _check(data and data.get("schemaVersion") == 1 and data.get("ok") is ok
           and rc == (0 if ok else 1), f"CLI {args[0]} rc={rc}: {data} {stderr}")
    if not ok:
        _check(data["error"]["code"] == error, f"CLI expected {error}: {data}")
        return data["error"]
    return data["data"]


def _mcp(*calls):
    """One bounded stdio session. Validate every response, including expected errors."""
    init = {"protocolVersion": "2024-11-05", "capabilities": {},
            "clientInfo": {"name": "koffice-bombadil", "version": "1"}}
    requests = [{"id": 1, "method": "initialize", "params": init},
                {"method": "notifications/initialized"}, {"id": 2, "method": "tools/list", "params": {}}]
    for i, (name, args, *_) in enumerate(calls, 3):
        requests.append({"id": i, "method": "tools/call",
                         "params": {"name": "office_" + name, "arguments": args}})
    wire = "".join(json.dumps(dict(r, jsonrpc="2.0"), ensure_ascii=False) + "\n" for r in requests)
    proc = subprocess.run([str(CLI), "mcp"], input=wire, encoding="utf-8",
                          capture_output=True, timeout=30, check=True)
    messages = [json.loads(line) for line in proc.stdout.splitlines() if line.strip()]
    _check(len(messages) == len(calls) + 2, f"MCP response count mismatch: {proc.stderr}")
    for i, msg in enumerate(messages, 1):
        _check(msg.get("jsonrpc") == "2.0" and msg.get("id") == i and "result" in msg
               and "error" not in msg, f"Invalid MCP response #{i}: {msg}")
    hello = messages[0]["result"]
    _check(hello["protocolVersion"] == init["protocolVersion"] and "tools" in hello["capabilities"],
           f"Unexpected MCP handshake: {hello}")
    tools = {tool["name"] for tool in messages[1]["result"]["tools"]}
    _check(REQUIRED_M1_MCP_TOOLS <= tools, f"Missing tools: {REQUIRED_M1_MCP_TOOLS - tools}")
    results = []
    for (name, _, *errors), msg in zip(calls, messages[2:]):
        result = msg["result"]
        _check("office_" + name in tools and result["content"][0]["type"] == "text",
               f"Unexpected tool or response type for {name}")
        data = json.loads(result["content"][0]["text"])
        _check(result.get("isError", False) is bool(errors) and (not errors or data["code"] == errors[0]),
               f"MCP {name} expected {errors or 'success'}: {data}")
        results.append(data)
    return results


def _open(path, **kwargs):
    return "open", dict(session=SESSION, file=str(path), **kwargs)


def _batch(*ops):
    return "apply_batch", dict(session=SESSION, mutations=ops)


def _view():
    return "view", dict(session=SESSION, view="text")


def _close(discard=False):
    return "close", dict(session=SESSION, discard=discard)


def _xml(path, part):
    with ZipFile(path) as package:
        return ET.fromstring(package.read(part))


def _paragraphs(path):
    return ["".join(t.text or "" for t in p.iterfind(".//{*}t"))
            for p in _xml(path, "word/document.xml").iterfind(".//{*}p")]


class Protocol:
    """Each step uses an untouched copy, including repeated identical inputs."""

    def __init__(self, work: Path):
        self.root = work.resolve() / "cli-mcp"
        self.root.mkdir(parents=True, exist_ok=False)
        self._handlers = {
            "cli.validate": self._validate, "cli.replace": self._replace, "cli.collab": self._collab,
            "mcp.edit": self._edit, "mcp.rollback": self._rollback, "mcp.readonly": self._readonly,
            "mcp.merge": self._merge, "mcp.sheet": self._sheet, "mcp.slides": self._slides,
        }
        self._closed = False
        self._index = 0
        try:
            for ext in ("docx", "xlsx", "pptx"):
                _cli("create", self.root / f"seed.{ext}")
            _cli("add", self.root / "seed.docx", "/body", "--type", "paragraph", "--text", "草稿 {{name}}")
            seed = (ROOT / "verification/baseline/markdown-bootstrap.base64").read_text().strip()
            _mcp(("collaboration_create", dict(ACTOR, store=str(self.root / "seed.json"),
                                                initialUpdateBase64=seed, operationId="init", clientId=90)))
        except BaseException:
            self.close()
            raise

    def actions(self) -> list[str]:
        return list(self._handlers)

    def step(self, name: str, value: int) -> dict:
        if self._closed or name not in self._handlers or type(value) is not int or not 0 <= value <= 9:
            raise ValueError(f"Invalid protocol action {name!r} ({value!r}) or closed workspace")
        self._index += 1
        folder = self.root / f"{self._index}-{name}"
        folder.mkdir()
        ext = {"mcp.sheet": "xlsx", "mcp.slides": "pptx", "cli.collab": "json"}.get(name, "docx")
        path = folder / f"样本 {value}.{ext}"
        shutil.copyfile(self.root / f"seed.{ext}", path)
        before = sha256_file(path)
        observed = self._handlers[name](path, value)
        after = sha256_file(path)
        should_change = name in WRITES_SOURCE
        _check((before != after) == should_change, f"{name}: unexpected source file change status")
        return dict(observed, before_sha256=before, after_sha256=after, should_change=should_change)

    def close(self):
        if not self._closed:
            shutil.rmtree(self.root)
            self._closed = True

    def _validate(self, doc, n):
        md, pdf, bad = doc.with_suffix(".md"), doc.with_suffix(".pdf"), doc.with_name("bad.docx")
        md.write_text(f"# 记录 {n}\n\n- [ ] 审核 {n}\n", encoding="utf-8")
        make_minimal_pdf(pdf, f"Page {n}")
        bad.write_bytes(doc.read_bytes()[:n + 1])
        hashes = {p: sha256_file(p) for p in (doc, md, pdf, bad)}
        for path, kind in [(doc, "word"), (md, "markdown"), (pdf, "pdf")]:
            result = _cli("validate", path)
            _check(result["valid"] and result["kind"] == kind and result["contentSha256"] == hashes[path],
                   f"Invalid {kind} validation result: {result}")
            if path == md:
                _check(result["headings"] == result["tasks"] == 1, f"Markdown stats: {result}")
            if path == pdf:
                _check(result["pages"] == 1, f"PDF stats: {result}")
        error = "use.office.package_invalid"
        _cli("validate", bad, error=error)
        valid, _ = _mcp(("validate", {"file": str(doc)}), ("validate", {"file": str(bad)}, error))
        _check(valid["valid"] and valid["contentSha256"] == hashes[doc], "MCP validation hash mismatch")
        _check(all(sha256_file(p) == h for p, h in hashes.items()), "Validation changed input bytes")
        return {"valid": len(hashes) - 1, "rejected": error, "truncatedBytes": bad.stat().st_size}

    def _replace(self, doc, n):
        new = f"通过 {n}"
        changed = _cli("set", doc, "/body", "--find", "草稿", "--replace", new)
        expected = new + " {{name}}"
        _check(changed["matches"] == 1 and _paragraphs(doc) == [expected], "Wrong CLI replacement")
        before = sha256_file(doc)
        _, viewed, found, _ = _mcp(_open(doc), _view(), ("query", dict(session=SESSION, selector="paragraph")),
                                   _close())
        _check(viewed["result"]["text"] == expected and found["matches"] == 1 and sha256_file(doc) == before,
               f"MCP did not read the CLI replacement: {viewed}")
        return {"text": expected, "matches": found["matches"]}

    def _edit(self, doc, n):
        first, second = f"甲 & <乙> {n}", f"页 {n + 1}"
        batch = _batch({"operation": "set-text", "path": "/body/p[1]", "text": first},
                       {"operation": "add-paragraph", "parent": "/body", "text": second})
        _, staged, denied, saved, closed = _mcp(_open(doc), batch, (*_close(), "use.office.unsaved_changes"),
                                                ("save", dict(session=SESSION)), _close())
        _check(staged["applied"] == 2 and staged["atomic"] and not staged["persisted"]
               and staged["document"]["dirty"], f"Bad staged receipt: {staged}")
        _check(saved["saved"] and not saved["document"]["dirty"] and closed["closed"], "Save failed")
        blocks = _cli("view", doc, "text")["result"]["blocks"]
        _check([b["text"] for b in blocks] == _paragraphs(doc) == [first, second], f"Saved body: {blocks}")
        return {"paragraphs": len(blocks), "first": blocks[0]["text"], "rejected": denied["code"]}

    def _rollback(self, doc, n):
        add = {"operation": "add-paragraph", "parent": "/body", "text": f"待撤销 {n}"}
        bad = _batch(add, {"operation": "remove", "path": f"/body/p[{n + 10}]"})
        _, denied, view, _, staged, closed, listing = _mcp(
            _open(doc), (*bad, "use.office.batch_failed"), _view(), _batch(add), _view(),
            _close(discard=True), ("list", {}))
        _check(view["result"]["text"] == "草稿 {{name}}" and len(staged["result"]["blocks"]) == 2,
               f"Batch rollback leaked a paragraph: {view}")
        _check(closed["discarded"] and listing["count"] == 0, "Discard did not close the session")
        return {"discarded": closed["discarded"], "sessions": listing["count"], "rejected": denied["code"]}

    def _readonly(self, doc, n):
        batch = _batch({"operation": "add-paragraph", "text": f"禁止 {n}"})
        immutable = "use.office.session_immutable"
        opened, _, denied, _, viewed, _, _ = _mcp(
            _open(doc, readOnly=True), (*_open(doc), "use.office.session_exists"),
            (*batch, immutable), ("save", dict(session=SESSION), immutable), _view(),
            _close(), (*_view(), "use.office.session_not_found"))
        _check(opened["readOnly"] and viewed["result"]["text"] == "草稿 {{name}}",
               "Read-only session allowed a write")
        return {"readOnly": opened["readOnly"], "rejected": denied["code"]}

    def _merge(self, doc, n):
        output = doc.with_name("合并 结果.docx")
        before = sha256_file(doc)
        name = f"甲 & <乙> {n}"
        args = dict(session=SESSION, output=str(output), data={"name": name})
        _, receipt, _, denied, _ = _mcp(
            _open(doc), ("merge_template", args),
            ("merge_template", dict(args, data={"name": "覆盖"}), "use.office.package_exists"),
            ("merge_template", dict(args, output=str(doc), overwrite=True), "use.office.template_output_same_file"),
            _close())
        _check(sha256_file(doc) == before and receipt["revision"]["sha256"] == sha256_file(output),
               "Template or merged output changed after rejected overwrite")
        text = _cli("view", output, "text")["result"]["text"]
        _check(text == "草稿 " + name and _paragraphs(output) == [text], f"Unexpected merged text: {text}")
        return {"merged": text, "rejected": denied["code"]}

    def _sheet(self, book, n):
        label, cell = f"销量 {n}", f"B{n + 1}"
        _cli("set", book, "/Sheet1/A1", "--text", label)
        _, read, _, _, _ = _mcp(
            _open(book), ("get", dict(session=SESSION, path="/Sheet1/A1")),
            _batch({"operation": "set-number", "path": "/Sheet1/" + cell, "value": n * 10}),
            ("save", dict(session=SESSION)), _close())
        shown = _cli("get", book, "/Sheet1/" + cell)["node"]["text"]
        sheet = _xml(book, "xl/worksheets/sheet1.xml")
        number = sheet.findtext(f".//{{*}}c[@r='{cell}']/{{*}}v")
        _check(read["node"]["text"] == label and shown == number == str(n * 10), "Cell round-trip failed")
        return {"cell": cell, "value": number}

    def _slides(self, deck, n):
        _cli("add", deck, "/", "--type", "slide")
        count = n % 3 + 1
        _, read, batch, _, _ = _mcp(_open(deck), ("get", dict(session=SESSION, path="/", depth=1)),
                                     _batch(*[{"operation": "add-slide"}] * count),
                                     ("save", dict(session=SESSION)), _close())
        total = _cli("get", deck, "/", "--depth", "1")["node"]["childCount"]
        slides = _xml(deck, "ppt/presentation.xml").findall(".//{*}sldId")
        _check(read["node"]["childCount"] == 1 and batch["applied"] == count
               and total == count + 1 == len(slides) == len({s.attrib["id"] for s in slides}),
               f"Inconsistent slide count or duplicate slide IDs: {total}")
        return {"slides": total}

    def _collab(self, store, n):
        mutation = dict(type="markdown-replace", expectedMarkdown="Hello", markdown=f"你好 {n}")
        changed = _cli("collab", "mutate", store, "--actor-id", "alice", "--operation-id", "change",
                       "--mutation", json.dumps(mutation, ensure_ascii=False))
        before = sha256_file(store)
        replay, read = _mcp(("collaboration_mutate", dict(ACTOR, store=str(store), operationId="change", mutation=mutation)),
                            ("collaboration_read", {"store": str(store)}))
        _check(not changed["replayed"] and replay["replayed"] and changed["sequence"] == replay["sequence"]
               and sha256_file(store) == before, "Replayed collaboration edit changed the store")
        _check(read["content"] == mutation["markdown"] == _cli("collab", "read", store)["content"],
               f"Collaboration projection mismatch: {read}")
        return {"content": read["content"], "replayed": replay["replayed"], "sequence": replay["sequence"]}
