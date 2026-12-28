#!/usr/bin/env python3
"""Signed desktop and SDK preview release packager.
Packages compiled native binaries (`koffice`, `koffice-cli`), bundled Noto fonts + OFL licenses,
frozen formal verification lock (`verification/policy.lock`) & dependency lock (`k.lock`),
emits deterministic sorted `SHA256SUMS.txt`, signs it with pure-K RFC 8032 Ed25519
(`koffice-cli sign`), and verifies the signature with `koffice-cli verify-sig`.
"""
import re
import json
import os
import shutil
import subprocess

from toolchain import ROOT, binary_hashes, copy_skills, require_current_build, sha256_file
from gate_bombadil import check_report as check_bombadil_report
from gate_perf import check_report as check_perf_report
from gate_sdk import check_report as check_sdk_report
from gate_bombadil_formats import check_report as check_format_walk
from gate_bombadil_sdk import check_report as check_sdk_walk
from gate_bombadil_markdown import check_report as check_markdown_walk
from sdk_build import SDK, BASE as SDK_BASE, VERSION as SDK_VERSION
from gate_formal import TLA_DIR, TLC_CONTROLS, DESKTOP_FILES, check_desktop_proof
from gate_bombadil_drafts import check_report as check_draft_walk
from gate_room_drafts import check_report as check_drafts
from test_aster_pilot import check_report as check_pilot


def check_collaboration_reports(collaboration: dict, native: dict) -> None:
    rows = collaboration.get("formats", [])
    formats = {item.get("format"): item for item in rows}
    if (len(rows) != 5 or set(formats) != {"docx", "xlsx", "pptx", "md", "pdf"}
            or any(row.get("writers") != 2 or any(row.get(key) is not True for key in
                   ("idempotent", "replay", "rejected_truncation", "protected_seed", "single_host", "tls_seed_and_replay"))
                   for row in rows)
            or collaboration.get("lost_reply", {}).get("converged") is not True
            or formats["xlsx"].get("stale_cell_rejected") is not True
            or formats["pptx"].get("stale_notes_rejected") is not True
            or any(collaboration.get("word_replacement", {}).get(key) is not True for key in
                   ("replay", "cli_cross_run", "disjoint_merged", "stale_paragraph_rejected", "stale_branch_rejected"))
            or native.get("docx_review", {}).get("production_reopened") is not True
            or native.get("live_pptx_notes", {}).get("viewer_disk_unchanged") is not True):
        raise SystemExit("Missing five-format collaboration and native co-editing evidence")


    tls = collaboration.get("tls", {})
    required = ("identity_replacement_rejected", "wrong_ca_rejected", "wrong_host_rejected",
                "plaintext_bind_rejected", "plaintext_fetch_rejected", "download_new_path_only",
                "invalid_token_rejected", "live_downgrade", "live_revocation", "invalid_acl_rejected", "acl_restored")
    if os.name == "posix":
        required += ("unsafe_directory_rejected", "unsafe_private_key_rejected")
    if tls.get("seed_bytes", 0) <= 16384 or any(tls.get(key) is not True for key in required):
        raise SystemExit("Missing TLS room and live authorization evidence")

    edits = collaboration.get("format_ranges", {})
    for fmt, kinds in (("docx", {13}), ("xlsx", {14, 15})):
        row = edits.get(fmt, {})
        if (not kinds.issubset(row.get("edits", [])) or row.get("replay") is not True
                or row.get("denied", 0) < 1 or len(row.get("restored", [])) < 2):
            raise SystemExit(f"Missing {fmt} collaborative editing and restore evidence")
    if (native.get("native_format", {}).get("styles") != 4
            or native.get("native_format", {}).get("reopened") is not True
            or native.get("native_fill", {}).get("cells", 0) < 2
            or native.get("native_history", {}).get("reader_synced") is not True):
        raise SystemExit("Missing native formatting, fill or restore evidence")


def check_pdf_text(native):
    sample = native.get("native_pdf_text")
    if (not isinstance(sample, dict) or type(sample.get("window")) is not int or sample["window"] <= 0
            or type(sample.get("saves")) is not int or sample["saves"] != 2 or sample.get("reopened") is not True
            or type(sample.get("caret")) is not int or sample["caret"] != 3 or sample.get("text") != "acbd"
            or not isinstance(sample.get("sha256"), str) or not re.fullmatch("[0-9a-f]{64}", sample["sha256"])):
        raise SystemExit("Missing native PDF text replacement, caret or reopen evidence")


def check_markdown_focus(native):
    from hashlib import sha256
    rows = native.get("native_markdown_focus")
    if not isinstance(rows, dict) or set(rows) != {"md-selection", "md-cell"}:
        raise SystemExit("Missing native Markdown focus cases")
    for name, key, text in (("md-selection", "Z", "**Z**"),
                            ("md-cell", "X", "| X |  |  |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |")):
        row = rows[name]
        if (not isinstance(row, dict) or type(row.get("window")) is not int or row["window"] <= 0
                or type(row.get("responder")) is not int or row["responder"] != row["window"]
                or row.get("key") != key or row.get("reopened") is not True
                or any(type(row.get(k)) is not int or row[k] != n
                       for k, n in (("generation", 6), ("caret", 3), ("saves", 1)))
                or row.get("sha256") != sha256(text.encode()).hexdigest()):
            raise SystemExit(f"Invalid native Markdown focus evidence for {name}")
    return rows


def check_markdown_link(native):
    from hashlib import sha256
    link = native.get("native_markdown_link")
    if (not isinstance(link, dict) or type(link.get("window")) is not int or link["window"] <= 0
            or type(link.get("saves")) is not int or link["saves"] != 1 or link.get("reopened") is not True
            or json.dumps(link.get("utf16_selection")) != "[1, 7]"
            or link.get("sha256") != sha256("[合同📋审阅](acb)".encode()).hexdigest()):
        raise SystemExit("Missing native Markdown link edit, focus return or reopen evidence")


def check_sheet_format(native):
    samples = native.get("sheet_format_dialog")
    if not isinstance(samples, list) or len(samples) != 3:
        raise SystemExit("Missing sheet dialog evidence")
    for row, (phase, dialog) in zip(samples, (("open", 5), ("close", 0), ("return", 5))):
        if (not isinstance(row, dict) or row.get("phase") != phase or type(row.get("dialog")) is not int
                or row["dialog"] != dialog or type(row.get("reduced")) is not bool):
            raise SystemExit("Invalid sheet dialog focus or preference evidence")


def check_native_word(native):
    zoom, find = native.get("word_narrow_zoom"), native.get("word_narrow_find")
    widths = (320, 375, 420)
    expected = [dict(width=w, action=action, zoomPct=pct) for w in widths
                for action, pct in (("word-minus", 80), ("word-plus", 100), ("word-view", 110))]
    fonts = [dict(width=w, family="Noto Sans S Chinese", generation=3, saves=1, reopened=True,
                  rangeMatched=True) for w in widths]
    if json.dumps(native.get("word_font_search"), sort_keys=True) != json.dumps(fonts, sort_keys=True):
        raise SystemExit("Missing native narrow Word font search, history or exact run evidence")
    dialogs = [dict(width=w, dialog=1) for w in widths]
    proofing = [dict(width=w, locale="en-US" if w == 375 else "zh-CN", phase=phase, dialog=dialog)
                for w in widths for phase, dialog in (("open", 7), ("close", 0), ("return", 7))]
    if json.dumps(native.get("word_narrow_proofing"), sort_keys=True) != json.dumps(proofing, sort_keys=True):
        raise SystemExit("Missing native narrow Word proofing open, close or focus return")
    # JSON equality also distinguishes booleans from dialog 1 and integer widths.
    if json.dumps([zoom, find], sort_keys=True) != json.dumps([expected, dialogs], sort_keys=True):
        raise SystemExit("Missing native narrow Word zoom or Find evidence")


def check_model_reports(formal: dict) -> None:
    locked = json.loads((ROOT / "verification/models.lock").read_text(encoding="utf-8"))
    current = {p.name: sha256_file(p) for p in TLA_DIR.iterdir() if p.suffix in (".tla", ".cfg")}
    rows = formal.get("tla", [])
    replayed = {}
    for row in rows:
        name = row["model"]
        required = [item[2] for item in TLC_CONTROLS.get(name, [])]
        if row.get("negative_controls", []) != required or row.get("distinct_states", 0) < 1:
            raise SystemExit(f"Incomplete model verification for {name}")
        for suffix in ("cfg", "tla"):
            replayed[f"{name}.{suffix}"] = row.get(f"{suffix}_sha256")
    if current != locked or replayed != locked or 2 * len(rows) != len(locked):
        raise SystemExit("Formal verification does not match the current locked model set")


def check_release_reports() -> None:
    require_current_build()
    binaries = binary_hashes()
    reports = {}
    for gate in ("sdk", "bombadil-sdk", "bombadil-formats", "bombadil", "bombadil-markdown", "aster-pilot", "room-drafts", "bombadil-drafts", "native-e2e", "baseline", "boundaries", "pure-k",
                 "unit", "formal", "ab-cli-mcp", "e2e", "collaboration", "perf"):
        path = ROOT / "target/verification" / gate / "report.json"
        if not path.is_file():
            raise SystemExit(f"Missing {gate} report")
        data = json.loads(path.read_text("utf-8"))
        if data.get("gate") != gate or data.get("ok") is not True:
            raise SystemExit(f"Release blocked by {gate}")
        reports[gate] = data

    check_collaboration_reports(reports["collaboration"], reports["native-e2e"])
    check_model_reports(reports["formal"])
    check_desktop_proof(reports["formal"].get("builtin"), {path: sha256_file(ROOT / path) for path in DESKTOP_FILES})
    check_bombadil_report(reports["bombadil"])
    check_sdk_report(reports["sdk"])
    check_perf_report(reports["perf"])
    check_markdown_walk(reports["bombadil-markdown"])
    check_pilot(reports["aster-pilot"])
    check_drafts(reports["room-drafts"])
    check_draft_walk(reports["bombadil-drafts"])
    check_sdk_walk(reports["bombadil-sdk"])
    check_format_walk(reports["bombadil-formats"])
    declared = [f"{path.relative_to(ROOT).as_posix()}::{name}"
                for path in sorted((ROOT / "tests").rglob("*.k"))
                for name in re.findall(r"^fn\s+(test_[a-zA-Z0-9_]+)\s*\(", path.read_text("utf-8"), re.M)]
    if not declared or reports["unit"]["declared"] != declared or reports["unit"]["passed"] != len(declared):
        raise SystemExit("Unit suite differs from verified inventory")
    build = sha256_file(ROOT / "target/bin/build.json")
    if any(reports[name].get("build_manifest") != build for name in ("native-e2e", "perf")):
        raise SystemExit("Native or performance evidence refers to a different build")

    native = reports["native-e2e"]
    check_native_word(native)
    check_sheet_format(native)
    check_markdown_link(native)
    check_markdown_focus(native)
    check_pdf_text(native)
    formatting = native.get("native_markdown", {})
    modal = native.get("native_markdown_modal", {})
    if (native.get("driver_builder") != sha256_file(ROOT / "scripts/gate_native_e2e.py")
            or formatting.get("reopened") is not True or formatting.get("saves") != 1
            or formatting.get("utf16_selection") != [4, 10] or modal.get("saves") != 0
            or not all(modal.get(key) is True for key in ("escaped", "disk_unchanged", "dirty"))):
        raise SystemExit("Missing native Markdown keyboard, reopen or modal checks")

    if reports["native-e2e"].get("driver_source_sha256") != sha256_file(ROOT / "scripts/native/workspace_events.m"):
        raise SystemExit("Native UI verification refers to a different driver")
    if (reports["native-e2e"].get("production_sha256") != binaries["koffice"]
            or reports["collaboration"].get("binary_sha256") != binaries["koffice"]
            or reports["collaboration"].get("cli_sha256") != binaries["koffice-cli"]
            or reports["ab-cli-mcp"]["arm_b"]["sha256"] != binaries["koffice-cli"]
            or reports["unit"].get("k_lock_sha256") != sha256_file(ROOT / "k.lock")
            or reports["formal"]["smt"]["lock_sha256"] != sha256_file(ROOT / "verification/policy.lock")
            or any(reports["pure-k"]["binaries"][k]["sha256"] != v for k, v in binaries.items())):
        raise SystemExit("Verification refers to an earlier build or lock")


def main() -> None:
    check_release_reports()
    seed_hex = os.environ.pop("KOFFICE_RELEASE_SEED_HEX", "")
    if (not re.fullmatch(r"[a-fA-F0-9]{64}", seed_hex)
            or seed_hex.lower() == "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"):
        raise SystemExit("Provide a private KOFFICE_RELEASE_SEED_HEX for release signing.")
    cli = ROOT / "target/bin/koffice-cli"
    gui = ROOT / "target/bin/koffice"
    if not cli.is_file() or not gui.is_file():
        raise SystemExit("Build binaries first via `python3 scripts/toolchain.py build`.")

    bundle = ROOT / "target/release" / f"koffice-{SDK_VERSION}"
    if bundle.exists():
        shutil.rmtree(bundle)
    (bundle / "bin").mkdir(parents=True)
    (bundle / "assets/fonts").mkdir(parents=True)
    (bundle / "verification").mkdir(parents=True)

    shutil.copytree(SDK, bundle / "sdk")
    shutil.copy2(SDK_BASE / "build.json", bundle / "verification/sdk-build.json")
    for gate in ("sdk", "bombadil-sdk", "bombadil-formats", "bombadil", "bombadil-markdown", "aster-pilot", "room-drafts", "bombadil-drafts"):
        shutil.copy2(ROOT / "target/verification" / gate / "report.json", bundle / "verification" / f"{gate}.json")
    shutil.copy2(ROOT / "assets/templates/LICENSE", bundle / "templates.LICENSE.txt")
    shutil.copy2(ROOT / "assets/kcli/LICENSE", bundle / "kcli.LICENSE.txt")
    shutil.copy2(ROOT / "assets/regex-syntax/LICENSE", bundle / "regex-syntax.LICENSE.txt")
    shutil.copy2(gui, bundle / "bin/koffice")
    shutil.copy2(ROOT / "target/bin/koffice-server", bundle / "bin/koffice-server")
    shutil.copy2(ROOT / "target/bin/koffice-migrate", bundle / "bin/koffice-migrate")
    shutil.copy2(cli, bundle / "bin/koffice-cli")
    copy_skills(bundle / "bin/skills")
    shutil.copy2(ROOT / "verification/policy.lock", bundle / "verification/policy.lock")
    shutil.copy2(ROOT / "verification/models.lock", bundle / "verification/models.lock")
    shutil.copy2(ROOT / "target/bin/build.json", bundle / "verification/build.json")
    shutil.copy2(ROOT / "k.lock", bundle / "k.lock")
    for f in sorted((ROOT / "assets/fonts").iterdir()):
        if f.is_file():
            shutil.copy2(f, bundle / "assets/fonts" / f.name)

    # Emit deterministic sorted SHA256SUMS.txt
    lines = []
    for p in sorted(bundle.rglob("*")):
        if p.is_file():
            rel = p.relative_to(bundle).as_posix()
            lines.append(f"{sha256_file(p)}  {rel}")
    sums_path = bundle / "SHA256SUMS.txt"
    sums_path.write_text("\n".join(lines) + "\n", encoding="utf-8")

    # Sign SHA256SUMS.txt using pure-K RFC 8032 Ed25519
    sig_path = bundle / "release-manifest.sig.json"
    sign_proc = subprocess.run(
        [str(cli), "sign", sums_path.name, "--key-stdin", "--output", sig_path.name, "--json"],
        cwd=bundle, input=seed_hex+"\n", capture_output=True, text=True, check=True,
    )
    sig_data = json.loads(sign_proc.stdout)["data"]

    # Verify the signed manifest immediately using pure-K Ed25519 verify-sig
    verify_proc = subprocess.run(
        [str(cli), "verify-sig", str(sums_path),
         "--pub-hex", sig_data["publicKeyHex"],
         "--sig-hex", sig_data["signatureHex"], "--json"],
        cwd=ROOT, capture_output=True, text=True, check=True,
    )
    if json.loads(verify_proc.stdout)["data"]["valid"] is not True:
        raise SystemExit("Manifest signature verification failed")

    print(
        f"RELEASE BUNDLE PACKAGED & ED25519-SIGNED: {bundle} "
        f"({len(lines)} files, pub={sig_data['publicKeyHex'][:16]}..., sha256={sig_data['sha256'][:16]}...)"
    )


if __name__ == "__main__":
    main()
