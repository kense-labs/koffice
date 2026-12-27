"""Check standalone PDF extraction and splitting via the public desktop script."""
import argparse
import json
from hashlib import sha256
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

import aster_journeys as journeys
from aster_journeys import SAVE, desktop, reopen, require
from test_pdf_desktop import click, fixture, text


def exercise(folder):
    source = folder / "PDF 提取.pdf"
    out, left, right = [source.with_stem(source.stem + suffix)
                        for suffix in ("-extracted", "-part-1", "-part-2")]
    extract = {"action": "extract_pdf_page"}
    split = {"action": "split_pdf_after_page"}
    page2 = click(1040)
    cases = []
    raw = fixture()
    schema = subprocess.run([journeys.APP, "schema", "--json"], capture_output=True, timeout=30, check=True)
    variants = json.loads(schema.stdout)["data"]["desktop"]["scriptSchema"]["items"]["oneOf"]
    for action in (extract, split):
        match = [v for v in variants if v["properties"]["action"]["const"] == action["action"]]
        require(len(match) == 1 and match[0]["required"] == ["action"] and not match[0]["additionalProperties"]
                and set(match[0]["properties"]) == {"action"}, f"Unexpected schema {action}")
    cases.append("discovery")

    def check(name, steps, files):
        source.write_bytes(raw)
        state = desktop([source], steps)
        require(source.read_bytes() == raw, f"{name} changed source")
        for path, selections in files.items():
            data = path.read_bytes()
            require(data.count(b"startxref") == 1 and b"/Prev" not in data and raw not in data, "Leaked revision")
            opened = reopen(path)
            require(opened["pdfPages"] == len(selections) and opened["pdfRotation0"] == (selections[0]-1)*90,
                    f"{name} page selection")
            for n in (1, 2, 3):
                for token in (f"(Alpha page {n})", f"(Page {n})", f"/NM (note-{n})", f"0 0 {419+n} 595"):
                    require((token.encode() in data) == (n in selections), f"{name} content {token}")
            for index, n in enumerate(selections):
                note = data.split(f"/NM (note-{n})".encode())[0].rsplit(b" obj\n", 1)[-1]
                require(f"/P {index+3} 0 R".encode() in note, f"{name} detached annotation")
        require(state["lastPdfExportBytes"] == sum(p.stat().st_size for p in files), "Unexpected output bytes")
        require(state["lastPdfExports"] == [
            {"path": str(path), "bytes": path.stat().st_size, "sha256": sha256(path.read_bytes()).hexdigest()}
            for path in files], f"{name} incorrect export receipt")
        for path in files:
            path.unlink()
        cases.append(name)
        return state

    check("first", [extract], {out: [1]})
    check("second", [page2, extract], {out: [2]})
    check("split", [split], {left: [1], right: [2, 3]})
    check("split-after-second", [page2, split], {left: [1, 2], right: [3]})
    edited = check("unsaved", [click(434), click(610, 260), text("Draft"), extract], {out: [1]})
    require(edited["dirty"] and edited["undoDepth"] and edited["saveCount"] == 0, "Consumed source edits")
    check("delete", [click(234), click(742, 100), click(744, 142),
                     {"action": "shortcut", "key": "Enter"}, extract], {out: [3]})
    check("reorder", [click(234), click(641, 141), split], {left: [2, 1], right: [3]})

    def reject(name, steps, reason, *args, script=None):
        script = script or folder / "test.json"
        script.write_text(json.dumps(steps), encoding="utf-8")
        before = {p: p.read_bytes() for p in (source, out, left, right, script) if p.exists()}
        result = subprocess.run([journeys.APP, "--open", source, "--script", script, "--json", *args],
                                cwd=folder, capture_output=True, timeout=30)
        require(result.returncode == 1 and json.loads(result.stdout)["error"]["details"]["reason"] == reason,
                f"{name} unexpected failure {result.stdout[:300]!r}")
        require(before == {p: p.read_bytes() for p in (source, out, left, right, script) if p.exists()},
                f"{name} changed files")
        cases.append(name)

    for path, step in ((out, extract), (left, split), (right, split)):
        path.write_bytes(b"keep")
        reject(path.stem, [step], "export_destination_exists")
        path.unlink()
    reject("script", [extract], "conflicting_script_output", script=out)
    out.unlink()
    right.write_bytes(raw)
    reject("open", [dict(action="switch_tab", index=0), split], "export_destination_exists", "--open", right)
    right.unlink()
    reject("state", [extract], "conflicting_script_output", "--output-state", out)
    reject("capture", [split], "conflicting_script_output", "--headless-capture", right)
    nested = folder / "子目录"
    nested.mkdir()
    for path, step in ((out, extract), (left, split), (right, split)):
        for op, key in (("export_pdf", "output"), ("recover_copy", "path")):
            reject(f"{op}-{path.stem}", [step, {"action": op, key: f"子目录/../{path.name}"}],
                   "conflicting_script_output")
    reject("last", [page2, page2, split], "invalid_page_range")
    reject("arguments", [dict(split, index=1), SAVE], "invalid_script_action")
    source.write_bytes(fixture("/AP << /N 13 0 R >>"))
    reject("appearance", [extract], "unsupported_pdf_export")
    return cases


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    journeys.APP = parser.parse_args().app.resolve(strict=True)
    with TemporaryDirectory(prefix="koffice-pdf-") as directory:
        cases = exercise(Path(directory))
    print(json.dumps(dict(ok=True, count=len(cases), cases=cases)))
