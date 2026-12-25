"""Gate 5: End-to-end 60-fixture validation, corrupt rejection, and 5-format scripted desktop UI E2E journeys."""
import json
import shutil
import subprocess
import tempfile
from pathlib import Path

from toolchain import ROOT, dump_json

FIXTURES = ROOT / "verification/fixtures/manifest.json"


def run_desktop_journey(gui: Path, open_files: list, actions: list, work: Path, tag: str) -> tuple:
    script_f = work / f"{tag}_script.json"
    state_f = work / f"{tag}_state.json"
    png_f = work / f"{tag}_capture.png"
    script_f.write_text(json.dumps(actions, ensure_ascii=False), encoding="utf-8")
    cmd = [str(gui)]
    for f in open_files:
        cmd.extend(["--open", str(f)])
    cmd.extend([
        "--script", str(script_f),
        "--output-state", str(state_f),
        "--headless-capture", str(png_f),
        "--width", "1280", "--height", "800",
    ])
    proc = subprocess.run(cmd, text=True, capture_output=True, timeout=60)
    if proc.returncode != 0:
        raise RuntimeError(f"Desktop journey '{tag}' failed (rc={proc.returncode}): {proc.stdout} {proc.stderr}")
    if not state_f.is_file() or not png_f.is_file() or png_f.read_bytes()[:8] != b"\x89PNG\r\n\x1a\n":
        raise RuntimeError(f"Desktop journey '{tag}' missing state/PNG output")
    state = json.loads(state_f.read_text("utf-8"))
    if not state.get("ok"):
        raise RuntimeError(f"Desktop journey '{tag}' state not ok: {state}")
    return state, png_f


def main() -> None:
    cli = ROOT / "target/bin/koffice-cli"
    gui = ROOT / "target/bin/koffice"
    if not cli.is_file() or not gui.is_file():
        raise SystemExit("Build binaries first via `just build`")
    if not FIXTURES.is_file():
        raise SystemExit("Generate fixtures first via `just fixtures`")

    manifest = json.loads(FIXTURES.read_text("utf-8"))
    out = ROOT / "target/verification/e2e"
    out.mkdir(parents=True, exist_ok=True)

    counts = {}
    for fmt in ("docx", "xlsx", "pptx"):
        items = manifest[fmt]
        if len(items) < 12:
            raise RuntimeError(f"Expected >= 12 fixtures for {fmt}, got {len(items)}")
        valid_ok = 0
        invalid_rejected = 0
        for item in items:
            path = ROOT / item["path"]
            proc = subprocess.run([str(cli), "validate", str(path), "--json"], text=True, capture_output=True, timeout=30)
            if item["valid"]:
                if proc.returncode != 0:
                    raise RuntimeError(f"Valid fixture rejected: {item['path']} -> {proc.stdout} {proc.stderr}")
                valid_ok += 1
            else:
                if proc.returncode == 0:
                    raise RuntimeError(f"Corrupt/unsafe fixture accepted: {item['path']} -> {proc.stdout}")
                invalid_rejected += 1
        counts[fmt] = {"valid_ok": valid_ok, "invalid_rejected": invalid_rejected}

    # Markdown E2E validation + corrupt binary rejection
    md_valid = 0
    for item in manifest["md"]:
        path = ROOT / item["path"]
        proc = subprocess.run([str(cli), "validate", str(path), "--json"], text=True, capture_output=True, timeout=30)
        if proc.returncode != 0:
            raise RuntimeError(f"Valid markdown fixture rejected: {item['path']} -> {proc.stdout} {proc.stderr}")
        env = json.loads(proc.stdout)
        if not env.get("ok") or env["data"].get("kind") != "markdown":
            raise RuntimeError(f"Unexpected markdown validation envelope: {proc.stdout}")
        md_valid += 1
    bad_md = out / "corrupt_null.md"
    bad_md.write_bytes(b"# broken\x00\xff\xfe")
    proc_bad = subprocess.run([str(cli), "validate", str(bad_md), "--json"], text=True, capture_output=True, timeout=30)
    if proc_bad.returncode == 0:
        raise RuntimeError(f"Corrupt markdown accepted: {proc_bad.stdout}")
    counts["md"] = {"valid_ok": md_valid, "invalid_rejected": 1}

    # PDF E2E validation (10 valid + 2 corrupt rejected)
    pdf_valid = 0
    pdf_rejected = 0
    for item in manifest["pdf"]:
        path = ROOT / item["path"]
        proc = subprocess.run([str(cli), "validate", str(path), "--json"], text=True, capture_output=True, timeout=30)
        if item["valid"]:
            if proc.returncode != 0:
                raise RuntimeError(f"Valid PDF fixture rejected: {item['path']} -> {proc.stdout} {proc.stderr}")
            env = json.loads(proc.stdout)
            if not env.get("ok") or env["data"].get("kind") != "pdf" or env["data"].get("pages", 0) < 1:
                raise RuntimeError(f"Unexpected PDF validation envelope: {proc.stdout}")
            pdf_valid += 1
        else:
            if proc.returncode == 0:
                raise RuntimeError(f"Corrupt PDF fixture accepted: {item['path']} -> {proc.stdout}")
            pdf_rejected += 1
    counts["pdf"] = {"valid_ok": pdf_valid, "invalid_rejected": pdf_rejected}

    # Searchable PDF export from DOCX fixture via CLI
    sample_docx = ROOT / manifest["docx"][0]["path"]
    exported_pdf = out / "e2e-export.pdf"
    proc_pdf = subprocess.run([str(cli), "export-pdf", str(sample_docx), "-o", str(exported_pdf), "--json"],
                              text=True, capture_output=True, timeout=30, check=True)
    pdf_meta = json.loads(proc_pdf.stdout)
    pdf_raw = exported_pdf.read_bytes()
    if not pdf_meta.get("ok") or not pdf_raw.startswith(b"%PDF-1.4\n") or not pdf_raw.endswith(b"%%EOF\n"):
        raise RuntimeError(f"DOCX->PDF export check failed: {proc_pdf.stdout}")

    # Verify standalone desktop app shell modes (--home, --library) and headless probe
    for flag in ("--home", "--library"):
        p_mode = subprocess.run([str(gui), flag], text=True, capture_output=True, timeout=30, check=True)
        m_env = json.loads(p_mode.stdout)
        if not m_env.get("ok"):
            raise RuntimeError(f"Desktop app {flag} failed: {p_mode.stdout}")

    # P8: 5 Full Scripted Interactive Desktop UI Journeys + Multi-Tab Journey!
    journeys = {}
    with tempfile.TemporaryDirectory(dir=out, prefix="ui-journeys-") as tmp:
        td = Path(tmp)

        # 1. Document (.docx) Journey: open -> IME guard -> IME commit -> dialog -> escape -> save -> export PDF -> reload validate
        doc_copy = td / "journey.docx"
        doc_pdf = td / "journey_doc.pdf"
        shutil.copy2(ROOT / manifest["docx"][0]["path"], doc_copy)
        st_doc, _ = run_desktop_journey(gui, [doc_copy], [
            {"action": "ime_start"},
            {"action": "ime_update"},
            {"action": "shortcut", "key": "z", "mods": 1},
            {"action": "ime_commit", "text": "E2E桌面中文段落"},
            {"action": "open_dialog", "kind": 1},
            {"action": "dismiss_escape"},
            {"action": "save"},
            {"action": "export_pdf", "output": str(doc_pdf)},
        ], td, "docx")
        v_doc = subprocess.run([str(cli), "view", str(doc_copy), "text", "--json"], text=True, capture_output=True, check=True)
        if st_doc["dirty"] or st_doc["saveCount"] != 1 or "E2E桌面中文段落" not in v_doc.stdout or not doc_pdf.is_file():
            raise RuntimeError(f"DOCX UI journey mismatch: state={st_doc} view={v_doc.stdout}")
        journeys["docx"] = {"events": st_doc["eventsProcessed"], "saved": True, "pdf_bytes": st_doc["lastPdfExportBytes"]}

        # 2. Spreadsheet (.xlsx) Journey: open -> set A1/A2/A3=SUM(A1:A2) -> save -> CLI verifies cached 500
        xls_copy = td / "journey.xlsx"
        shutil.copy2(ROOT / manifest["xlsx"][0]["path"], xls_copy)
        root_x = json.loads(subprocess.run([str(cli), "get", str(xls_copy), "/", "--depth", "1", "--json"], text=True, capture_output=True, check=True).stdout)
        first_sheet = root_x["data"]["node"]["children"][0]["path"]
        st_xls, _ = run_desktop_journey(gui, [xls_copy], [
            {"action": "set_cell", "row": 0, "col": 0, "number": "120"},
            {"action": "set_cell", "row": 1, "col": 0, "number": "380"},
            {"action": "set_cell", "row": 2, "col": 0, "formula": "SUM(A1:A2)"},
            {"action": "save"},
        ], td, "xlsx")
        v_xls = subprocess.run([str(cli), "get", str(xls_copy), f"{first_sheet}/A3", "--json"], text=True, capture_output=True, check=True)
        if st_xls["dirty"] or "500" not in v_xls.stdout:
            raise RuntimeError(f"XLSX UI journey mismatch: state={st_xls} cell={v_xls.stdout}")
        journeys["xlsx"] = {"events": st_xls["eventsProcessed"], "saved": True, "sheet": first_sheet, "a3_verified": 500}

        # 3. Presentation (.pptx) Journey: open -> add slide -> context menu -> escape -> save -> CLI validates
        ppt_copy = td / "journey.pptx"
        shutil.copy2(ROOT / manifest["pptx"][0]["path"], ppt_copy)
        st_ppt, _ = run_desktop_journey(gui, [ppt_copy], [
            {"action": "add_slide", "text": "Q4 Architecture Review"},
            {"action": "open_context_menu", "x": 300, "y": 240},
            {"action": "dismiss_escape"},
            {"action": "save"},
        ], td, "pptx")
        v_ppt = subprocess.run([str(cli), "validate", str(ppt_copy), "--json"], text=True, capture_output=True, check=True)
        if st_ppt["dirty"] or st_ppt["deckSlides"] < 2 or not json.loads(v_ppt.stdout).get("ok"):
            raise RuntimeError(f"PPTX UI journey mismatch: state={st_ppt} val={v_ppt.stdout}")
        journeys["pptx"] = {"events": st_ppt["eventsProcessed"], "slides": st_ppt["deckSlides"], "saved": True}

        # 4. Markdown (.md) Journey: open -> IME commit -> split shortcut -> save -> disk verify
        md_copy = td / "journey.md"
        shutil.copy2(ROOT / manifest["md"][0]["path"], md_copy)
        st_md, _ = run_desktop_journey(gui, [md_copy], [
            {"action": "ime_commit", "text": "## Live Split Verification"},
            {"action": "shortcut", "key": "3", "mods": 1},
            {"action": "save"},
        ], td, "md")
        md_text = md_copy.read_text("utf-8")
        if st_md["dirty"] or "## Live Split Verification" not in md_text:
            raise RuntimeError(f"Markdown UI journey mismatch: state={st_md}")
        journeys["md"] = {"events": st_md["eventsProcessed"], "bytes": len(md_text), "saved": True}

        # 5. PDF (.pdf) Journey: open -> FreeText annotation -> rotate +90 -> save -> CLI validates & /Rotate 90 persisted
        pdf_copy = td / "journey.pdf"
        shutil.copy2(ROOT / manifest["pdf"][0]["path"], pdf_copy)
        st_pdf, _ = run_desktop_journey(gui, [pdf_copy], [
            {"action": "ime_commit", "text": "Reviewed OK"},
            {"action": "rotate_pdf", "delta": 90},
            {"action": "save"},
        ], td, "pdf")
        v_pdf = subprocess.run([str(cli), "validate", str(pdf_copy), "--json"], text=True, capture_output=True, check=True)
        if st_pdf["dirty"] or st_pdf["pdfAnnotations"] != 1 or st_pdf["pdfRotation0"] != 90 or b"/Rotate 90" not in pdf_copy.read_bytes():
            raise RuntimeError(f"PDF UI journey mismatch: state={st_pdf} val={v_pdf.stdout}")
        journeys["pdf"] = {"events": st_pdf["eventsProcessed"], "annotations": st_pdf["pdfAnnotations"], "rotation": st_pdf["pdfRotation0"]}

        # 6. Multi-Tab + Theme/Locale Switch Journey
        st_mt, _ = run_desktop_journey(gui, [doc_copy, md_copy], [
            {"action": "switch_tab", "index": 0},
            {"action": "toggle_theme"},
            {"action": "set_locale", "locale": "en-US"},
            {"action": "open_pane", "pane": 2},
        ], td, "multitab")
        if st_mt["tabCount"] != 2 or st_mt["activeTab"] != 0 or st_mt["theme"] != "dark" or st_mt["locale"] != "en-US":
            raise RuntimeError(f"Multi-tab UI journey mismatch: state={st_mt}")
        journeys["multitab"] = {"tabs": st_mt["tabCount"], "theme": st_mt["theme"], "locale": st_mt["locale"]}

    report = {"gate": "e2e", "ok": True, "fixtures": counts, "ui_journeys": journeys}
    dump_json(out / "report.json", report)
    print(f"E2E GATE PASSED (60 fixtures + 6 scripted interactive desktop UI journeys across all 5 formats: {counts})")


if __name__ == "__main__":
    main()
