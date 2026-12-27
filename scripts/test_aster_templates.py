"""Compare bundled templates with a fresh Aster export and re-read KOffice edits."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from aster_files import TEMPLATES, BLANK, _require
from toolchain import ASTER_ROOT, ROOT, require_current_build


def stable_part(book, part):
    raw = book.read(part)
    if part not in ("word/document.xml", "docProps/core.xml"):
        return raw
    xml = ET.fromstring(raw)
    # Aster generates timestamps and document paragraph IDs on every export.
    for tag in ("created", "modified"):
        for node in xml.findall("{http://purl.org/dc/terms/}" + tag):
            node.text = None
    for p in xml.iter("{http://schemas.openxmlformats.org/wordprocessingml/2006/main}p"):
        for attr in ("paraId", "textId"):
            p.attrib.pop("{http://schemas.microsoft.com/office/word/2010/wordml}" + attr, None)
    return ET.tostring(xml)


def main():
    require_current_build()
    subprocess.run([sys.executable, "-B", ROOT / "scripts/baseline.py"], check=True)
    with tempfile.TemporaryDirectory(prefix="Aster templates ") as tmp:
        folder = Path(tmp)
        subprocess.run(["bun", ROOT / "scripts/aster_template_reference.mjs", ASTER_ROOT, folder],
                       timeout=90, check=True)
        templates = ROOT / "assets/templates"
        _require((templates / "LICENSE").read_bytes() == (ASTER_ROOT / "packages/office/LICENSE").read_bytes(),
                 "template license mismatch")
        checked = 0
        for name, ext in TEMPLATES.items():
            if name in BLANK:
                continue
            filename = f"{name}.{ext}"
            with ZipFile(templates / filename) as actual, ZipFile(folder / filename) as expected:
                _require(sorted(actual.namelist()) == sorted(expected.namelist()), filename)
                for part in expected.namelist():
                    _require(stable_part(actual, part) == stable_part(expected, part), f"{filename}: {part}")
            checked += 1
        actions = folder / "actions.json"
        actions.write_text(json.dumps([dict(action="set_cell", row=1, col=1, text="苏州"),
                                       dict(action="set_cell", row=2, col=2, number="42.5"),
                                       dict(action="save")]), encoding="utf-8")
        for ext in ("xls", "ods"):
            path = folder / ("list." + ext)
            subprocess.run([ROOT / "target/bin/koffice", "--open", path, "--script", actions,
                            "--output-state", folder / "state.json"], check=True, timeout=30)
            script = """import * as XLSX from 'xlsx';
                const book = XLSX.read(await Bun.file(process.argv[1]).arrayBuffer());
                console.log(JSON.stringify(book.SheetNames.map(n =>
                    [n, XLSX.utils.sheet_to_json(book.Sheets[n], {header: 1})])));"""
            rows = json.loads(subprocess.check_output(["bun", "-e", script, path],
                              cwd=ASTER_ROOT / "packages/office", timeout=30))
            _require(rows == [["清单", [["名称", "城市", "数量"], ["样本", "苏州", 25],
                                     ["另一个", "南京", 42.5]]]], f"{ext} readback mismatch")
        print(f"{checked} Aster exports matched. XLS and ODS edits reopened with SheetJS.")


if __name__ == "__main__":
    main()
