"""Independent persistence checks shared by the distribution and Bombadil gates."""
import json
import re
import subprocess
import tempfile
from pathlib import Path
from zipfile import ZipFile
from xml.etree import ElementTree as ET

from toolchain import ROOT, sha256_file

KINDS = ("docx", "xlsx", "pptx", "md", "pdf")
MANIFEST = ROOT / "verification/fixtures/manifest.json"


def cases():
    baseline = json.loads(MANIFEST.read_bytes())
    rows = []
    for kind in KINDS:
        for item in baseline[kind]:
            rows.append((kind, ROOT / item["path"], item["valid"]))
        for p in sorted((ROOT / "tests/fixtures" / kind).glob("*." + kind)):
            rows.append((kind, p, True))
    if len(rows) < 102 or sum(not row[2] for row in rows) < 8:
        raise RuntimeError("Incomplete SDK file corpus")
    return rows


def command(kind, text, value):
    if kind == "xlsx":
        return dict(action="set_cell", row=value + 8, col=1, sheet=0, text=text)
    if kind == "pdf":
        return dict(action="rotate_pdf", delta=90 * (value % 3 + 1))
    return dict(action="add_slide" if kind == "pptx" else "type_text", text=text)


def persisted(kind, path, text, cmd, original, info):
    if kind == "pdf":
        data = path.read_bytes()
        tail = data[len(original):]
        if (not data.startswith(original) or not re.search(rb'/Rotate\s+' + str(cmd["delta"]).encode() + rb'\b', tail)
                or info["rotation"] != cmd["delta"]):
            raise RuntimeError("Missing incremental page rotation")
    elif kind == "md":
        if not path.read_bytes().startswith(original) or not path.read_text().endswith(text + "\n"):
            raise RuntimeError("Markdown append failed")
    else:
        with ZipFile(path) as output:
            if kind == "xlsx":
                sheet = ET.fromstring(output.read("xl/worksheets/sheet1.xml"))
                node = sheet.find(f".//{{*}}c[@r='B{cmd['row']+1}']")
                if node is None or node.get("t") != "inlineStr" or "".join(node.itertext()) != text:
                    raise RuntimeError("Wrong XLSX cell or cell type")
            else:
                part = "word/document.xml" if kind == "docx" else f"ppt/slides/slide{info['slides']}.xml"
                if text not in "".join(ET.fromstring(output.read(part)).itertext()):
                    raise RuntimeError(f"Missing text in {part}")


def exercise(consumer, fonts, kind, path, value, mode, work):
    source = path.read_bytes()
    marker = f"SDK-{value} 审核 <&>"
    cmd = command(kind, marker, value)
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        output = Path(tmp) / f"out.{kind}"
        data = subprocess.check_output(
            [consumer, kind, path, output, json.dumps(cmd, ensure_ascii=False), marker, fonts, mode],
            cwd=tmp, text=True, timeout=60)
        observed = json.loads(data)
        if source != path.read_bytes():
            raise RuntimeError("Host input was modified")
        if mode == "invalid":
            if observed != {"rejected": True} or output.exists():
                raise RuntimeError("Expected a parse failure without output")
            return observed
        info, state = observed["inspect"], observed["snapshot"]
        if not (info["kind"] == state["kind"] == kind and state["readOnly"] and state["dirty"] is False
                and state["proposal"] == state["revision"] == observed["revision"] == 0
                and observed["rendered"] == (mode == "embed") and info["bytes"] == output.stat().st_size
                and info["ok"] and (kind == "pdf" or observed["query"]["matches"] == 1)):
            raise RuntimeError(f"Invalid SDK observation for {path}: {observed}")
        persisted(kind, output, marker, cmd, source, info)
        return {"kind": kind, "mode": mode, "value": value, "rendered": observed["rendered"],
                "dirty": state["dirty"], "revision": state["revision"], "readOnly": state["readOnly"],
                "matches": observed["query"]["matches"], "rotation": info.get("rotation", 0),
                "before_sha256": sha256_file(path), "after_sha256": sha256_file(output)}
