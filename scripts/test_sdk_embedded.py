"""Exercise the SDK AppKit templates and external documents with independent XML verification."""
import argparse
from decimal import Decimal
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
from xml.etree import ElementTree as ET
from zipfile import ZipFile

from generate_fixtures import make_docx, make_xlsx
from sdk_build import ROOT, SDK, check

EXPECTED_FILES = dict(docx=2, xlsx=3, reopened=True, approval=True, dirtyProtected=True,
                      originals_preserved=True, independent_xml=True)
EXPECTED_EMBEDDED = dict(ok=True, docx=1, xlsx=3, markedText=True, staleRejected=True,
                         reopened=True, independent_xml=True, existing_preserved=True, external_files=EXPECTED_FILES)
WORD = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
SHEET = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"


def read_xml(path, part):
    with ZipFile(path) as archive:
        names = archive.namelist()
        check(len(set(names)) == len(names) and archive.testzip() is None, f"Invalid package {path}")
        return ET.fromstring(archive.read(part))


def check_copies(directory):
    check(sorted(p.name for p in directory.iterdir()) == ["contract.docx", "report.xlsx"],
          "Expected exactly two new document copies")
    doc = read_xml(directory / "contract.docx", "word/document.xml")
    paragraphs = ["".join(t.text or "" for t in p.iter(WORD + "t")) for p in doc.iter(WORD + "p")]
    check(paragraphs == ["验收完成后 45 日付款 <甲 & 乙>。"], "Cancelled, composed or stale text reached DOCX")

    sheet = read_xml(directory / "report.xlsx", "xl/worksheets/sheet1.xml")
    rows = list(sheet.iter(SHEET + "c"))
    cells = {cell.attrib["r"]: cell for cell in rows}
    check(len(rows) == 6 and set(cells) == {"A1", "B1", "C1", "A2", "B2", "C2"}
          and [cells[key].findtext(".//" + SHEET + "t") for key in ("A1", "B1", "C1", "A2")]
          == ["项目", "单价", "合计", "服务费"], "Report template changed outside edited cells")
    amount, total = cells["B2"], cells["C2"]
    check(amount.get("t") == total.get("t") == "n" and amount.find(SHEET + "f") is None
          and Decimal(amount.findtext(SHEET + "v")) == Decimal("125.5")
          and total.findtext(SHEET + "f") == "B2*4"
          and Decimal(total.findtext(SHEET + "v")) == Decimal("125.5") * 4,
          "Unexpected report amount, approved formula or cached total")


def check_external_files(app, fonts, env):
    with tempfile.TemporaryDirectory(prefix="koffice files ") as tmp:
        folder = Path(tmp)
        word, sheet = folder / "采购合同.docx", folder / "预算明细.xlsx"
        make_docx(word, ["采购合同", "甲方在验收后30日付款。", "逾期付款另议。"])
        make_xlsx(sheet, [["科目", "月份", "数量", "单价", "金额"],
                          ["原始记录", "三月", 2, 50, 100],
                          ["待复核", "四月", 3, 80, 240]], sheet_name="费用")
        (folder / "损坏.docx").write_bytes(b"not a document")
        originals = {path: path.read_bytes() for path in folder.iterdir()}
        result = json.loads(subprocess.check_output([app, fonts, "--files-smoke", folder],
                                                    cwd=app.parent, env=env, timeout=60))
        saved_word, saved_sheet = folder / "已审合同.docx", folder / "已审报表.xlsx"
        check(all(path.read_bytes() == data for path, data in originals.items())
              and set(folder.iterdir()) == set(originals) | {saved_word, saved_sheet}, "Originals changed")
        result["originals_preserved"] = True
        for source, saved, part in ((word, saved_word, "word/document.xml"),
                                    (sheet, saved_sheet, "xl/worksheets/sheet1.xml")):
            with ZipFile(source) as before, ZipFile(saved) as after:
                check(sorted(before.namelist()) == sorted(after.namelist())
                      and all(before.read(p) == after.read(p) for p in before.namelist() if p != part),
                      f"Unrelated OOXML parts changed outside {part}")
        doc = read_xml(saved_word, "word/document.xml")
        paragraphs = ["".join(t.text or "" for t in p.iter(WORD + "t")) for p in doc.iter(WORD + "p")]
        check(paragraphs == ["采购合同", "甲方在验收后45日付款。", "逾期付款按补充协议执行 <甲 & 乙>。"],
              "External contract changes do not match the requested edits")
        original = read_xml(sheet, "xl/worksheets/sheet1.xml")
        saved = read_xml(saved_sheet, "xl/worksheets/sheet1.xml")
        rows = list(saved.iter(SHEET + "c"))
        cells = {cell.get("r"): cell for cell in rows}
        check(len(cells) == len(rows) == 15 and all(
            ET.tostring(cells[c.get("r")]) == ET.tostring(c)
            for c in original.iter(SHEET + "c") if c.get("r") not in ("A3", "D3", "E3")),
            "Unrelated report cells changed")
        check(cells["A3"].findtext(".//" + SHEET + "t") == "已复核 <&>"
              and cells["D3"].find(SHEET + "f") is None
              and Decimal(cells["D3"].findtext(SHEET + "v")) == Decimal("88.5")
              and cells["E3"].findtext(SHEET + "f") == "C3*D3"
              and Decimal(cells["E3"].findtext(SHEET + "v")) == Decimal("88.5") * 3,
              "External report formula, values or text do not match")
        result["independent_xml"] = True
        check(result == EXPECTED_FILES, f"Unexpected file smoke output {result}")
        return result


def check_embedded(app, fonts, env):
    """Invoke a compiled, relocated host. Use real files in a private directory."""
    app, fonts = Path(app).resolve(), Path(fonts).resolve()
    with tempfile.TemporaryDirectory(prefix="koffice 合同与报表 ") as tmp:
        directory = Path(tmp)
        cmd = [app, fonts, "--edit-smoke", directory]
        observed = json.loads(subprocess.check_output(cmd, cwd=app.parent, env=env, timeout=60))
        check_copies(directory)
        observed["independent_xml"] = True
        # Verify non-overwrite against bytes that differ from the generated report.
        report = directory / "report.xlsx"
        sentinel = b"existing customer content"
        report.write_bytes(sentinel)
        result = subprocess.run(cmd, cwd=app.parent, env=env, capture_output=True, timeout=60)
        check(result.returncode == 1 and b"failed during smoke" in result.stderr and report.read_bytes() == sentinel,
              "The embedded host did not reject a pre-existing output")
        observed["existing_preserved"] = True
        observed["external_files"] = check_external_files(app, fonts, env)
        check(observed == EXPECTED_EMBEDDED, f"Unexpected embedded host results: {observed}")
        return observed


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--sdk", type=Path, default=SDK)
    parser.add_argument("--source", type=Path)
    opts = parser.parse_args()
    sdk = opts.sdk.resolve()
    source = opts.source.resolve() if opts.source else sdk / "examples/macos.m"
    from gate_sdk import SMOKE, compile_host, environment
    with tempfile.TemporaryDirectory(prefix="koffice embedded ") as tmp:
        root = Path(tmp) / "koffice"
        check(not root.resolve().is_relative_to(ROOT), "Use a temporary directory outside the checkout")
        shutil.copytree(sdk, root)
        if opts.source:
            shutil.copyfile(source, root / "examples/macos.m")
        app = compile_host(root, root / "examples/macos.m", "host-mac")
        env, fonts = environment(root), root / "assets/fonts"
        check(json.loads(subprocess.check_output([app, fonts, "--smoke"], env=env, cwd=root, timeout=60)) == SMOKE,
              "Legacy AppKit approval smoke failed")
        print(json.dumps(check_embedded(app, fonts, env)))


if __name__ == "__main__":
    main()
