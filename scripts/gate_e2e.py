"""Fixture validation, corrupt rejection and five-format desktop workflows."""
import json
import re
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from zipfile import ZipFile
from pathlib import Path

from toolchain import require_current_build, ROOT, dump_json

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


def check_pdf_revision(original: bytes, saved: bytes, text: str) -> None:
    """Follow the active xref in this fixture, independently of the K reader."""
    if not saved.startswith(original):
        raise RuntimeError("PDF edit replaced source bytes")
    xref = int(saved.rsplit(b"startxref", 1)[1].split()[0])
    lines = saved[xref:].splitlines()
    if xref < len(original) or lines[0] != b"xref" or lines[1] != b"0 7":
        raise RuntimeError("Expected a complete updated xref for the one-page fixture")

    def obj(index: int) -> bytes:
        offset = int(lines[index + 2].split()[0])
        body = saved[offset:].split(b"endobj", 1)[0]
        if not body.startswith(f"{index} 0 obj".encode()):
            raise RuntimeError(f"PDF xref points to the wrong object for {index}")
        return body

    page = obj(3)
    for token in (b"/Rotate 90", b"/Contents 4 0 R", b"/F1 5 0 R"):
        if token not in page:
            raise RuntimeError(f"PDF active page missing {token!r}")
    if not re.search(rb"/Annots\s*\[\s*6 0 R\s*\]", page):
        raise RuntimeError("Missing FreeText reference on active page")
    for index in (4, 5):
        if obj(index) + b"endobj" not in original:
            raise RuntimeError(f"Original PDF content/font object {index} changed")
    annotation = obj(6)
    encoded = b"<FEFF" + text.encode("utf-16-be").hex().upper().encode() + b">"
    if b"/Subtype /FreeText" not in annotation or b"/Contents " + encoded not in annotation:
        raise RuntimeError("Persisted PDF annotation text differs")


def exercise_same_format(gui: Path, items: list, fmt: str, work: Path) -> dict:
    """Interleave two unsaved edits, branch after undo, then reopen both files."""
    paths = [work / f"paired-{i}.{fmt}" for i in range(2)]
    for path, item in zip(paths, items):
        shutil.copy2(ROOT / item["path"], path)
    left, right, discarded = [f"session-{fmt}-{s}" for s in ("left", "right", "discarded")]

    def edit(text):
        if fmt == "xlsx":
            return dict(action="set_cell", row=2, col=0, text=text)
        return dict(action="add_slide" if fmt == "pptx" else "ime_commit", text=text)

    state, _ = run_desktop_journey(gui, paths, [
        edit(right), dict(action="switch_tab", index=0), edit(discarded),
        dict(action="switch_tab", index=1), dict(action="save"),
        dict(action="switch_tab", index=0), dict(action="shortcut", key="z"),
        edit(left), dict(action="save"), dict(action="save"),
    ], work, f"paired-{fmt}")
    if (state["activeTab"] != 0 or state["dirty"] or state["undoDepth"] != 1
            or state["redoDepth"] != 0 or state["saveCount"] != 2):
        raise RuntimeError(f"Invalid history after switching {fmt} sessions: {state}")
    for i, path in enumerate(paths):
        local, other = (left, right) if i == 0 else (right, left)
        if fmt == "pdf":
            payload = path.read_bytes()
            def count(value):
                return payload.count(value.encode("utf-16-be").hex().upper().encode())
        elif fmt == "md":
            count = path.read_text("utf-8").count
        else:
            with ZipFile(path) as package:
                text = []
                for name in package.namelist():
                    if name.endswith(".xml"):
                        text.extend(ET.fromstring(package.read(name)).itertext())
                count = text.count
        if count(local) != 1 or count(other) or count(discarded):
            raise RuntimeError(f"Incorrect serialized edit, duplicate or session leak in {path.name}")
        loaded, _ = run_desktop_journey(gui, [path], [], work, f"paired-{fmt}-reopen-{i}")
        if loaded["dirty"] or loaded["undoDepth"] or loaded["redoDepth"]:
            raise RuntimeError(f"History leaked into fresh process for {path.name}")
    return {"format": fmt, "branches": 1, "files_reopened": 2, "disk_isolation": True}


def main() -> None:
    require_current_build()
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
        with ZipFile(ppt_copy) as original:
            retained = {k: original.read(k) for k in original.namelist() if k not in {
                "[Content_Types].xml", "ppt/presentation.xml", "ppt/_rels/presentation.xml.rels"}}
        st_ppt, _ = run_desktop_journey(gui, [ppt_copy], [
            {"action": "add_slide", "text": "Q4 Architecture Review"},
            {"action": "open_context_menu", "x": 300, "y": 240},
            {"action": "dismiss_escape"},
            {"action": "save"},
        ], td, "pptx")
        v_ppt = subprocess.run([str(cli), "validate", str(ppt_copy), "--json"], text=True, capture_output=True, check=True)
        if st_ppt["dirty"] or st_ppt["deckSlides"] < 2 or not json.loads(v_ppt.stdout).get("ok"):
            raise RuntimeError(f"PPTX UI journey mismatch: state={st_ppt} val={v_ppt.stdout}")
        with ZipFile(ppt_copy) as edited:
            for name, payload in retained.items():
                if edited.read(name) != payload:
                    raise RuntimeError(f"Appending a slide changed {name}")
            additions = [name for name in edited.namelist() if re.fullmatch(r"ppt/slides/slide[0-9]+\.xml", name)
                         and name not in retained]
            if len(additions) != 1 or "Q4 Architecture Review" not in ET.fromstring(edited.read(additions[0])).itertext():
                raise RuntimeError(f"Missing slide text after append: {additions}")
        ppt_again, _ = run_desktop_journey(gui, [ppt_copy], [], td, "pptx_reopen")
        if ppt_again["deckSlides"] != st_ppt["deckSlides"]:
            raise RuntimeError("Appended slide missing on reopen")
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

        # Persist an annotation and rotation, then reopen in a fresh process.
        pdf_copy = td / "journey.pdf"
        original = (ROOT / manifest["pdf"][0]["path"]).read_bytes()
        pdf_copy.write_bytes(original)
        note = "Reviewed OK 中文 🌟"
        st_pdf, _ = run_desktop_journey(gui, [pdf_copy], [
            {"action": "ime_commit", "text": note},
            {"action": "rotate_pdf", "delta": 90},
            {"action": "save"},
        ], td, "pdf")
        check_pdf_revision(original, pdf_copy.read_bytes(), note)
        subprocess.run([str(cli), "validate", str(pdf_copy), "--json"], text=True, capture_output=True, check=True, timeout=30)
        reopened, _ = run_desktop_journey(gui, [pdf_copy], [], td, "pdf_reopened")
        for state in (st_pdf, reopened):
            if state["dirty"] or state["pdfPages"] != 1 or state["pdfAnnotations"] != 1 or state["pdfRotation0"] != 90:
                raise RuntimeError(f"PDF UI journey mismatch: state={state}")
        journeys["pdf"] = {"events": st_pdf["eventsProcessed"], "annotations": reopened["pdfAnnotations"],
                           "rotation": reopened["pdfRotation0"], "source_preserved": True, "reopened": True}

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

        journeys["same_format"] = [exercise_same_format(gui, manifest[fmt], fmt, td)
                                   for fmt in ("docx", "xlsx", "pptx", "md", "pdf")]

        # 7. Enterprise Corpus (42 fixtures: sharedStrings+styles XLSX, lossless DOCX, PPTX, FlateDecode PDF, GFM MD)
        ent_root = ROOT / "tests/fixtures"
        ent_counts = {"xlsx": 0, "docx": 0, "pptx": 0, "pdf": 0, "md": 0}
        for fmt_k in ("xlsx", "docx", "pptx", "pdf", "md"):
            fdir = ent_root / fmt_k
            if fdir.is_dir():
                for fp in sorted(fdir.iterdir()):
                    if not fp.is_file():
                        continue
                    v = subprocess.run([str(cli), "validate", str(fp), "--json"], text=True, capture_output=True, check=True)
                    if json.loads(v.stdout).get("ok") is not True:
                        raise RuntimeError(f"Enterprise fixture failed validation: {fp}")
                    ent_counts[fmt_k] += 1
        ent_total = sum(ent_counts.values())
        if ent_total < 40:
            raise RuntimeError(f"Expected >= 40 enterprise fixtures in tests/fixtures/, found {ent_total}")

        # 8. Live 2-Process RFC 6455 WebSocket Sync + Bearer 401 E2E
        import time as _time
        store_a = td / "e2e_ws_a.json"
        store_b = td / "e2e_ws_b.json"
        port_file = td / "e2e_ws.port"
        subprocess.run([str(cli), "collab", "create", str(store_a), "--artifact-id", "e2e-ws", "--kind", "markdown",
                        "--actor-id", "alice", "--operation-id", "a1", "--client-id", "101", "--json"], check=True, capture_output=True)
        subprocess.run([str(cli), "collab", "mutate", str(store_a), "--actor-id", "alice", "--operation-id", "a2",
                        "--mutation", "{\"type\":\"markdown.replace_all\",\"text\":\"GA-WS-PeerA\"}", "--json"], check=True, capture_output=True)
        subprocess.run([str(cli), "collab", "create", str(store_b), "--artifact-id", "e2e-ws", "--kind", "markdown",
                        "--actor-id", "bob", "--operation-id", "b1", "--client-id", "202", "--json"], check=True, capture_output=True)
        subprocess.run([str(cli), "collab", "mutate", str(store_b), "--actor-id", "bob", "--operation-id", "b2",
                        "--mutation", "{\"type\":\"markdown.replace_all\",\"text\":\"+GA-WS-PeerB\"}", "--json"], check=True, capture_output=True)
        srv = subprocess.Popen(
            [str(cli), "collab", "serve", str(store_a), "--host", "127.0.0.1", "--port", "0",
             "--auth-token", "e2e-tok-2026", "--max-sessions", "1", "--port-file", str(port_file), "--json"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        for _ in range(60):
            if port_file.is_file() and port_file.read_text().strip():
                break
            _time.sleep(0.05)
        ws_url = f"ws://127.0.0.1:{int(port_file.read_text().strip())}/collab"
        bad_ws = subprocess.run([str(cli), "collab", "sync-ws", str(store_b), "--url", ws_url, "--auth-token", "wrong", "--json"],
                                capture_output=True, text=True)
        if bad_ws.returncode == 0 or "unauthorized" not in bad_ws.stdout:
            srv.kill()
            raise RuntimeError(f"Expected 401 unauthorized on wrong WS token: {bad_ws.stdout}")
        subprocess.run([str(cli), "collab", "sync-ws", str(store_b), "--url", ws_url, "--auth-token", "e2e-tok-2026", "--json"],
                       capture_output=True, text=True, check=True)
        srv.communicate(timeout=10)
        if srv.returncode != 0:
            raise RuntimeError("WebSocket server exited non-zero")
        ra = json.loads(subprocess.run([str(cli), "collab", "read", str(store_a), "--json"], capture_output=True, text=True, check=True).stdout)["data"]["content"]
        rb = json.loads(subprocess.run([str(cli), "collab", "read", str(store_b), "--json"], capture_output=True, text=True, check=True).stdout)["data"]["content"]
        if ra != rb or "GA-WS-PeerA" not in ra or "GA-WS-PeerB" not in ra:
            raise RuntimeError(f"Live WS sync diverged: {ra!r} vs {rb!r}")
        journeys["live_ws_sync"] = {"converged": True, "auth_401_rejected": True, "content": ra}

        # 9. AES-256-GCM Vault Encrypt/Decrypt/Tamper & Ed25519 Sign/Verify E2E
        vlt = td / "e2e.kvlt"
        dec = td / "e2e.dec.docx"
        src_ent = ROOT / "tests/fixtures/docx/ent_lossless_01.docx"
        subprocess.run([str(cli), "encrypt", str(src_ent), "--output", str(vlt), "--password", "E2E-Secret-2026!", "--iterations", "2048", "--json"],
                       check=True, capture_output=True)
        subprocess.run([str(cli), "decrypt", str(vlt), "--output", str(dec), "--password", "E2E-Secret-2026!", "--json"],
                       check=True, capture_output=True)
        if dec.read_bytes() != src_ent.read_bytes():
            raise RuntimeError("AES-256-GCM decrypted DOCX bytes differ from original")
        tampered = bytearray(vlt.read_bytes())
        tampered[-1] ^= 0x01
        bad_vlt = td / "e2e_bad.kvlt"
        bad_vlt.write_bytes(bytes(tampered))
        t_res = subprocess.run([str(cli), "decrypt", str(bad_vlt), "--output", str(td / "no.docx"), "--password", "E2E-Secret-2026!", "--json"],
                               capture_output=True, text=True)
        if t_res.returncode == 0 or "auth_failed" not in t_res.stdout:
            raise RuntimeError("Tampered AES-256-GCM vault was not rejected!")
        seed_hex = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"
        sig_out = json.loads(subprocess.run([str(cli), "sign", str(src_ent), "--key-hex", seed_hex, "--json"],
                                            capture_output=True, text=True, check=True).stdout)["data"]
        stdin_sig = subprocess.run([str(cli), "sign", str(src_ent), "--key-stdin", "--json"],
                                   input=seed_hex + "\n", capture_output=True, text=True, check=True, timeout=20)
        if json.loads(stdin_sig.stdout)["data"]["signatureHex"] != sig_out["signatureHex"]:
            raise RuntimeError("Signing through stdin yielded a different signature")
        subprocess.run([str(cli), "verify-sig", str(src_ent), "--pub-hex", sig_out["publicKeyHex"], "--sig-hex", sig_out["signatureHex"], "--json"],
                       capture_output=True, text=True, check=True)
        journeys["enterprise_crypto"] = {"aes256_gcm_ok": True, "tamper_rejected": True, "ed25519_verified": True}

        # 10. Native GPU Hardware Probe E2E
        gpu_res = json.loads(subprocess.run([str(gui), "--probe-gpu"], capture_output=True, text=True, check=True).stdout)
        if gpu_res.get("ok") is not True or not gpu_res["data"].get("driver"):
            raise RuntimeError(f"Native GPU probe failed: {gpu_res}")
        journeys["native_gpu"] = gpu_res["data"]

    total_fixtures = sum(len(manifest[fmt]) for fmt in counts) + ent_total
    report = {"gate": "e2e", "ok": True, "fixtures": counts, "enterprise_fixtures": ent_counts, "total_fixtures": total_fixtures, "ui_journeys": journeys}
    dump_json(out / "report.json", report)
    print(f"E2E GATE PASSED ({total_fixtures} fixtures + 11 desktop UI journeys + live WS sync + AES-256-GCM/Ed25519 + native GPU '{journeys['native_gpu']['driver']}')")


if __name__ == "__main__":
    main()
