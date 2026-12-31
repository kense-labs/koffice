"""Gate 4: Symmetric ABBA CLI & MCP contract comparison against read-only aster-office baseline (M1 full)."""
import json
import os
import threading
import xml.etree.ElementTree as ET
from zipfile import ZipFile
import subprocess
import tempfile
from pathlib import Path

from toolchain import require_current_build, ROOT, aster_office_baseline, dump_json, sha256_file

REQUIRED_M1_MCP_TOOLS = {
    "office_validate", "office_create", "office_open", "office_list",
    "office_get", "office_query", "office_find", "office_view",
    "office_raw_xml", "office_apply_batch", "office_merge_template",
    "office_save", "office_close",
}


def run_cli(exe: Path, args: list) -> tuple:
    proc = subprocess.run([str(exe), *args], text=True, capture_output=True, timeout=60)
    data = json.loads(proc.stdout) if proc.stdout.strip() else None
    return proc.returncode, data, proc.stderr


def run_mcp_session_suite(exe: Path, work: Path, *, responses=None) -> dict:
    # The native compatibility tool installs a real executable on first use.
    # Keep both arms' environment and managed state out of the developer home.
    home = work / "mcp-home"
    home.mkdir(mode=0o700)
    env = {k: v for k, v in os.environ.items() if k.upper() in ("PATH", "SYSTEMROOT", "WINDIR")}
    env.update(HOME=str(home), USERPROFILE=str(home), TMPDIR=str(home), TEMP=str(home), TMP=str(home))
    proc = subprocess.Popen(
        [str(exe), "mcp"], env=env,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    assert proc.stdin is not None and proc.stdout is not None

    watchdog = threading.Timer(120, proc.kill)
    watchdog.start()
    called = set()

    def send(obj: dict) -> None:
        proc.stdin.write(json.dumps(obj) + "\n")
        proc.stdin.flush()

    def recv_id(expected_id: int) -> dict:
        while True:
            line = proc.stdout.readline()
            if not line:
                err = proc.stderr.read() if proc.stderr else ""
                raise RuntimeError(f"MCP EOF waiting for id={expected_id} on {exe}; stderr={err}")
            line = line.strip()
            if not line:
                continue
            msg = json.loads(line)
            if msg.get("id") == expected_id:
                return msg

    def call_tool(req_id: int, name: str, arguments: dict) -> tuple:
        send({"jsonrpc": "2.0", "id": req_id, "method": "tools/call", "params": {"name": name, "arguments": arguments}})
        response = recv_id(req_id)
        if "result" not in response:
            raise RuntimeError(f"{name} on {exe}: {response}")
        called.add(name)
        res = response["result"]
        is_err = bool(res.get("isError", False))
        parsed = json.loads(res["content"][0]["text"])
        if responses is not None:
            responses.setdefault(name, []).append(parsed)
        return is_err, parsed

    doc_path = work / "mcp_doc.docx"
    try:
        send({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
            "protocolVersion": "2024-11-05", "capabilities": {}, "clientInfo": {"name": "koffice-ab", "version": "1"}
        }})
        init_res = recv_id(1)["result"]
        send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        send({"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}})
        tools = {t["name"] for t in recv_id(2)["result"]["tools"]}

        err_c, _ = call_tool(3, "office_create", {"session": "s1", "file": str(doc_path)})
        err_l, listed = call_tool(4, "office_list", {})
        err_g, got = call_tool(5, "office_get", {"session": "s1", "path": "/", "depth": 2})
        err_v, vstats = call_tool(6, "office_view", {"session": "s1", "view": "stats"})
        err_r, raw_res = call_tool(7, "office_raw_xml", {"session": "s1", "part": "word/document.xml"})
        err_s, saved = call_tool(8, "office_save", {"session": "s1"})
        err_cl, closed = call_tool(9, "office_close", {"session": "s1", "discard": False})
        err_val, val_res = call_tool(10, "office_validate", {"file": str(doc_path)})
        if any([err_c, err_l, err_g, err_v, err_r, err_s, err_cl, err_val]):
            raise RuntimeError(f"Basic MCP workflow failed on {exe}")

        def check(n, key, params, expected_error=None):
            error, data = call_tool(n, "office_" + key, params)
            if error != (expected_error is not None) or (error and data["code"] != expected_error):
                raise RuntimeError(f"{key} on {exe} returned unexpected {data}")
            return data

        session = {"session": "s2"}
        check(11, "open", dict(session, file=str(doc_path)))
        template = "Hello {{name}} {{missing}}"
        batch = check(12, "apply_batch", dict(session, mutations=[
            {"operation": "add-paragraph", "parent": "/body", "text": template}]))
        if batch["persisted"] or not batch["atomic"] or not batch["document"]["dirty"]:
            raise RuntimeError("Batch must be staged in the open session")
        check(13, "query", dict(session, selector="paragraph"))
        check(14, "find", dict(session, find="Hello", mode="literal"))
        target = work / "合并 output.docx"
        before = sha256_file(doc_path)
        args = dict(session, output=str(target), data={"name": "甲 & <乙>"})
        merged = check(15, "merge_template", args)
        if merged["revision"]["sha256"] != sha256_file(target):
            raise RuntimeError("Merge receipt hash does not match the file")
        check(16, "merge_template", args, "use.office.package_exists")
        check(17, "merge_template", dict(args, output=str(doc_path), overwrite=True),
              "use.office.template_output_same_file")
        if sha256_file(doc_path) != before or check(18, "view", dict(session, view="text"))["result"]["text"] != template:
            raise RuntimeError("Template session or its source file was mutated")
        with ZipFile(target) as doc:
            body = "".join(n.text or "" for n in ET.fromstring(doc.read("word/document.xml")).iter()
                           if n.tag.endswith("}t"))
        if body != "Hello 甲 & <乙> {{missing}}":
            raise RuntimeError(f"Invalid template merge output: {body!r}")
        check(19, "close", dict(session, discard=True))
        seed = (ROOT / "verification/baseline/markdown-bootstrap.base64").read_text().strip()
        store = {"store": str(work / "collab")}
        actor = dict(store, artifactId="trial", actorId="alice", kind="markdown", mode="edit")
        check(20, "collaboration_create", dict(actor, initialUpdateBase64=seed, operationId="init", clientId=90))
        check(21, "collaboration_inspect", store)
        check(22, "collaboration_mutate", dict(actor, operationId="change", mutation={
            "type": "markdown-replace", "expectedMarkdown": "Hello", "markdown": "你好 World"}))
        read = check(23, "collaboration_read", store)["content"]
        content = read["source"] if isinstance(read, dict) else read
        found = check(24, "collaboration_find", dict(store, find="World"))
        diff = check(25, "collaboration_diff", store)
        check(26, "collaboration_apply", dict(actor, operationId="apply", updateBase64="AAA="))
        check(27, "collaboration_events", store)
        check(28, "collaboration_checkpoint", dict(actor, operationId="checkpoint", leave=True))
        if content != "你好 World" or found.get("matches", found.get("matchCount")) != 1:
            raise RuntimeError(f"Invalid collab projection: {read}, {found}")
        # KOffice has a native provider. Do not invoke the reference installer:
        # it can fetch and run an external binary on first use.
        if exe.name == "koffice-cli":
            compat = check(29, "install_compat", {})
            provider = home.resolve() / ".koffice-compat" / compat["version"] / "koffice-cli"
            if (not compat["compatible"] or compat["runtime"] != "koffice-pure-k"
                    or compat["path"] != str(provider) or provider.is_symlink()
                    or not os.access(provider, os.X_OK)
                    or not (sha256_file(provider) == sha256_file(exe) == compat["artifactSha256"])):
                raise RuntimeError(f"Expected built-in K provider: {compat}")
        inventory = set(json.loads((ROOT / "verification/baseline/office.json").read_text())["mcp"])
        expected = inventory if exe.name == "koffice-cli" else inventory - {"office_install_compat"}
        if tools != inventory or called != expected:
            raise RuntimeError(f"Missing or unexpected MCP tools: {tools ^ inventory}, {called ^ expected}")
    finally:
        watchdog.cancel()
        try:
            proc.stdin.close()
            proc.wait(timeout=15)
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
            proc.stdout.close()
            proc.stderr.close()

    return {
        "has_tools_capability": "tools" in init_res.get("capabilities", {}),
        "has_all_13_m1_tools": REQUIRED_M1_MCP_TOOLS.issubset(tools),
        "mcp_tool_count": len(tools),
        "mcp_tool_names": sorted(tools),
        "template_merge": merged["result"],
        "collaboration_text": content,
        "collaboration_update": diff["updateBase64"],
        "create_ok": not err_c,
        "list_count": listed.get("count"),
        "get_root_type": got.get("node", {}).get("type"),
        "view_stats_kind": vstats.get("result", {}).get("kind"),
        "raw_xml_ok": not err_r and "xml" in raw_res.get("result", {}),
        "save_ok": not err_s and saved.get("saved") is True,
        "close_ok": not err_cl and closed.get("closed") is True,
        "validate_ok": not err_val and val_res.get("valid") is True and val_res.get("kind") == "word",
    }


def probe_arm(exe: Path, work: Path) -> dict:
    res = {}
    rc, data, err = run_cli(exe, ["--version", "--json"])
    if rc != 0 or not data or data.get("schemaVersion") != 1 or data.get("ok") is not True:
        raise RuntimeError(f"version failed for {exe}: rc={rc} err={err}")
    res["version_ok"] = True

    # DOCX full M1 pipeline: create -> add x2 -> get -> query -> find -> set replace -> view -> raw -> merge -> swap -> remove
    doc = work / "doc.docx"
    merged = work / "merged.docx"
    for step, args in [
        ("create_docx", ["create", str(doc), "--json"]),
        ("add_p1", ["add", str(doc), "/body", "--type", "paragraph", "--text", "Hello {{who}} draft", "--json"]),
        ("add_p2", ["add", str(doc), "/body", "--type", "paragraph", "--text", "Second draft", "--json"]),
    ]:
        rc, d, err = run_cli(exe, args)
        if rc != 0 or not d or d.get("ok") is not True:
            raise RuntimeError(f"{step} failed on {exe}: rc={rc} d={d} err={err}")
        if step == "add_p1":
            res["add_p1_path"] = d["data"]["path"]
        elif step == "add_p2":
            res["add_p2_path"] = d["data"]["path"]

    rc, d_q, _ = run_cli(exe, ["query", str(doc), "paragraph", "--json"])
    res["query_p_matches"] = d_q["data"]["matches"]

    rc, d_f, _ = run_cli(exe, ["find", str(doc), "/body", "--find", "draft", "--json"])
    res["find_matches"] = d_f["data"]["matches"]

    rc, d_r, _ = run_cli(exe, ["set", str(doc), "/body", "--find", "draft", "--replace", "final", "--json"])
    res["replace_matches"] = d_r["data"]["matches"]

    rc, d_vt, _ = run_cli(exe, ["view", str(doc), "text", "--json"])
    res["view_text"] = d_vt["data"]["result"]["text"]

    rc, d_vo, _ = run_cli(exe, ["view", str(doc), "outline", "--json"])
    res["view_outline_len"] = len(d_vo["data"]["result"])

    rc, d_vs, _ = run_cli(exe, ["view", str(doc), "stats", "--json"])
    res["view_stats_paragraphs"] = d_vs["data"]["result"]["paragraphCount"]

    rc, d_vi, _ = run_cli(exe, ["view", str(doc), "issues", "--json"])
    res["view_issues_count"] = d_vi["data"]["result"]["count"]

    rc, d_raw, _ = run_cli(exe, ["raw", str(doc), "word/document.xml", "--json"])
    res["raw_ok"] = rc == 0 and d_raw["ok"] is True and "Hello {{who}} final" in d_raw["data"]["xml"]

    rc, d_m, _ = run_cli(exe, ["merge", str(doc), str(merged), "--data", '{"who":"KOffice"}', "--json"])
    rc_mt, d_mt, _ = run_cli(exe, ["view", str(merged), "text", "--json"])
    res["merge_text"] = d_mt["data"]["result"]["text"]

    rc, d_sw, _ = run_cli(exe, ["swap", str(doc), "/body/p[1]", "/body/p[2]", "--json"])
    rc_g1, d_g1, _ = run_cli(exe, ["get", str(doc), "/body/p[1]", "--json"])
    res["after_swap_p1"] = d_g1["data"]["node"]["text"]

    rc, d_rm, _ = run_cli(exe, ["remove", str(doc), "/body/p[2]", "--json"])
    rc_q2, d_q2, _ = run_cli(exe, ["query", str(doc), "paragraph", "--json"])
    res["after_remove_count"] = d_q2["data"]["matches"]

    # XLSX create + set cell + get
    xls = work / "sheet.xlsx"
    run_cli(exe, ["create", str(xls), "--json"])
    rc, d_xs, _ = run_cli(exe, ["set", str(xls), "/Sheet1/A1", "--text", "Revenue", "--json"])
    rc, d_xg, _ = run_cli(exe, ["get", str(xls), "/Sheet1/A1", "--json"])
    res["xlsx_a1_text"] = d_xg["data"]["node"]["text"]

    # PPTX create + add slide + get
    ppt = work / "deck.pptx"
    run_cli(exe, ["create", str(ppt), "--json"])
    rc, d_pa, _ = run_cli(exe, ["add", str(ppt), "/", "--type", "slide", "--json"])
    rc, d_pg, _ = run_cli(exe, ["get", str(ppt), "/", "--depth", "1", "--json"])
    res["pptx_slide_count"] = d_pg["data"]["node"]["childCount"]

    # Corrupt file rejection
    corrupt = work / "corrupt.docx"
    corrupt.write_bytes(b"corrupt-not-ooxml")
    rc_bad, _, _ = run_cli(exe, ["validate", str(corrupt), "--json"])
    res["corrupt_rejected"] = rc_bad != 0

    # M8 Collab Yjs v1 wire parity: create -> diff -> sync-step1 -> checkpoint -> leave + skills list
    store = work / "collab_store.json"
    rc_cc, d_cc, err_cc = run_cli(exe, ["collab", "create", str(store), "--artifact-id", "art-ab", "--kind", "markdown", "--actor-id", "u1", "--operation-id", "op-1", "--mode", "edit", "--client-id", "42", "--json"])
    if rc_cc != 0 or not d_cc or d_cc.get("ok") is not True:
        raise RuntimeError(f"collab create failed on {exe}: rc={rc_cc} d={d_cc} err={err_cc}")
    rc_cd, d_cd, _ = run_cli(exe, ["collab", "diff", str(store), "--json"])
    rc_cs, d_cs, _ = run_cli(exe, ["collab", "sync-step1", str(store), "--json"])
    rc_sk, d_sk, _ = run_cli(exe, ["skills", "list", "--json"])
    res["collab_empty_update_b64"] = d_cd["data"]["updateBase64"]
    res["collab_empty_sv_b64"] = d_cd["data"]["stateVectorBase64"]
    res["collab_empty_step1_b64"] = d_cs["data"]["messageBase64"]
    res["collab_empty_step1_sha256"] = d_cs["data"]["messageSha256"]
    res["skills_list_ok"] = rc_sk == 0 and bool(d_sk and d_sk.get("ok"))

    # MCP 23-tool session suite
    res["mcp"] = run_mcp_session_suite(exe, work)
    return res


def main() -> None:
    require_current_build()
    arm_a = aster_office_baseline()
    arm_b = ROOT / "target/bin/koffice-cli"
    if not arm_b.is_file():
        raise SystemExit(f"Missing Arm B binary: {arm_b}. Run `just build` first.")
    if sha256_file(arm_a) == sha256_file(arm_b):
        raise RuntimeError("Arm A and Arm B cannot be the same binary")

    out = ROOT / "target/verification/ab-cli-mcp"
    out.mkdir(parents=True, exist_ok=True)
    (out / "report.json").unlink(missing_ok=True)

    schedule = [("A", arm_a), ("B", arm_b), ("B", arm_b), ("A", arm_a)]
    observations = {"A": [], "B": []}
    for idx, (label, exe) in enumerate(schedule):
        with tempfile.TemporaryDirectory(dir=out, prefix=f"round-{idx}-{label}-") as tmp:
            observations[label].append(probe_arm(exe, Path(tmp)))

    # Bidirectional cross-validation after real mutations
    with tempfile.TemporaryDirectory(dir=out, prefix="cross-") as tmp:
        td = Path(tmp)
        doc_b = td / "mutated_by_b.docx"
        run_cli(arm_b, ["create", str(doc_b), "--json"])
        run_cli(arm_b, ["add", str(doc_b), "/body", "--type", "paragraph", "--text", "Cross-engine text", "--json"])
        run_cli(arm_b, ["add", str(doc_b), "/body", "--type", "table", "--rows", "2", "--columns", "2", "--json"])
        run_cli(arm_b, ["add", str(doc_b), "/body", "--type", "hyperlink", "--url", "https://koffice.dev", "--display", "Site", "--json"])
        rc_a, d_a, _ = run_cli(arm_a, ["validate", str(doc_b), "--json"])
        if rc_a != 0 or not d_a.get("ok"):
            raise RuntimeError(f"Arm A rejected Arm B rich DOCX (table+hyperlink): rc={rc_a} d={d_a}")
        rc_at, d_at, _ = run_cli(arm_a, ["view", str(doc_b), "text", "--json"])
        if rc_at != 0 or "Cross-engine text" not in d_at["data"]["result"]["text"]:
            raise RuntimeError(f"Arm A misread Arm B mutated DOCX: rc={rc_at} d={d_at}")

        xls_b = td / "mutated_by_b.xlsx"
        run_cli(arm_b, ["create", str(xls_b), "--json"])
        run_cli(arm_b, ["set", str(xls_b), "/Sheet1/A1", "--text", "Quarterly", "--json"])
        run_cli(arm_b, ["set", str(xls_b), "/Sheet1/B1", "--number", "10", "--json"])
        run_cli(arm_b, ["set", str(xls_b), "/Sheet1/B2", "--number", "32", "--json"])
        run_cli(arm_b, ["set", str(xls_b), "/Sheet1/B3", "--formula", "SUM(B1:B2)", "--json"])
        run_cli(arm_b, ["set", str(xls_b), "/Sheet1/B4", "--formula", "SUMIF(B1:B2,\">15\")", "--json"])
        run_cli(arm_b, ["set", str(xls_b), "/Sheet1/B5", "--formula", "SQRT(81)+POWER(2,3)+MOD(17,5)", "--json"])
        run_cli(arm_b, ["set", str(xls_b), "/Sheet1/B6", "--formula", "SUBTOTAL(9,B1:B2)", "--json"])
        run_cli(arm_b, ["recalculate", str(xls_b), "--json"])
        rc_xa, d_xa, _ = run_cli(arm_a, ["get", str(xls_b), "/Sheet1/A1", "--json"])
        if rc_xa != 0 or d_xa["data"]["node"]["text"] != "Quarterly":
            raise RuntimeError(f"Arm A misread Arm B mutated XLSX: rc={rc_xa} d={d_xa}")
        for cell_p, exp_v in [("/Sheet1/B3", "42"), ("/Sheet1/B4", "32"), ("/Sheet1/B5", "19"), ("/Sheet1/B6", "42")]:
            rc_xc, d_xc, _ = run_cli(arm_a, ["get", str(xls_b), cell_p, "--json"])
            got_v = str(d_xc["data"]["node"].get("value", d_xc["data"]["node"].get("text", "")))
            if rc_xc != 0 or got_v not in (exp_v, f"{exp_v}.0"):
                raise RuntimeError(f"Arm A misread Arm B formula {cell_p}: expected {exp_v}, got {got_v} (d={d_xc})")
        run_cli(arm_b, ["rename-sheet", str(xls_b), "/Sheet1", "Revenue", "--json"])
        run_cli(arm_b, ["copy-sheet", str(xls_b), "/Revenue", "RevenueBackup", "--json"])
        rc_xsh, d_xsh, _ = run_cli(arm_a, ["validate", str(xls_b), "--json"])
        if rc_xsh != 0 or not d_xsh.get("ok"):
            raise RuntimeError(f"Arm A rejected Arm B rename/copy-sheet XLSX: rc={rc_xsh} d={d_xsh}")

        ppt_b = td / "mutated_by_b.pptx"
        run_cli(arm_b, ["create", str(ppt_b), "--json"])
        run_cli(arm_b, ["add", str(ppt_b), "/", "--type", "slide", "--json"])
        rc_pa, d_pa, _ = run_cli(arm_a, ["get", str(ppt_b), "/", "--depth", "1", "--json"])
        if rc_pa != 0 or d_pa["data"]["node"]["childCount"] != 1:
            raise RuntimeError(f"Arm A misread Arm B mutated PPTX: rc={rc_pa} d={d_pa}")

        # P4 Bidirectional Yjs v1 Cross-Engine Interop: Pure K (Arm B) <-> Rust Yrs (Arm A)
        st_b = td / "koffice_replica.json"
        upd_bin = td / "koffice_yjs_v1.bin"
        st_a = td / "yrs_joined_replica.json"
        yrs_delta = td / "yrs_mutated_delta.bin"
        step1_a = td / "yrs_step1.bin"
        step2_b = td / "koffice_step2.bin"
        rc1, _, e1 = run_cli(arm_b, ["collab", "create", str(st_b), "--artifact-id", "interop-1", "--kind", "markdown", "--actor-id", "k-peer", "--operation-id", "op-k0", "--mode", "edit", "--client-id", "77", "--json"])
        rc2, d2, e2 = run_cli(arm_b, ["collab", "mutate", str(st_b), "--mutation", json.dumps({"type": "markdown-replace", "expectedMarkdown": "", "markdown": "Hello Yrs from pure K"}), "--actor-id", "k-peer", "--operation-id", "op-k1", "--artifact-id", "interop-1", "--kind", "markdown", "--mode", "edit", "--json"])
        rc3, d3, e3 = run_cli(arm_b, ["collab", "diff", str(st_b), "-o", str(upd_bin), "--json"])
        if rc1 != 0 or rc2 != 0 or rc3 != 0 or not upd_bin.is_file():
            raise RuntimeError(f"Arm B Yjs v1 binary export failed: rc={(rc1, rc2, rc3)} err={(e1, e2, e3)}")
        # Rust Yrs (Arm A) joins using pure K's canonical bootstrapped Yjs v1 update!
        rc4, d4, e4 = run_cli(arm_a, ["collab", "join", str(st_a), "--artifact-id", "interop-1", "--kind", "markdown", "--actor-id", "yrs-peer", "--operation-id", "op-a1", "--input", str(upd_bin), "--json"])
        if rc4 != 0 or not d4 or d4.get("ok") is not True:
            raise RuntimeError(f"Rust Yrs (Arm A) rejected KOffice canonical Yjs v1 update: rc={rc4} d={d4} err={e4}")
        rc5, d5, _ = run_cli(arm_a, ["collab", "diff", str(st_a), "--json"])
        if rc5 != 0 or d5["data"]["stateVectorBase64"] != d3["data"]["stateVectorBase64"]:
            raise RuntimeError(f"Yjs v1 StateVector mismatch after Rust Yrs decoded KOffice update: yrs={d5} vs k={d3}")
        # Rust Yrs reads KOffice's canonical markdown text & runs a real typed markdown-replace-text mutation!
        rc_ar, d_ar, _ = run_cli(arm_a, ["collab", "read", str(st_a), "--json"])
        if rc_ar != 0 or "Hello Yrs from pure K" not in json.dumps(d_ar):
            raise RuntimeError(f"Rust Yrs failed reading KOffice canonical markdown: rc={rc_ar} d={d_ar}")
        rc_am, d_am, e_am = run_cli(arm_a, ["collab", "mutate", str(st_a), "--mutation", json.dumps({"type": "markdown-replace-text", "search": "Yrs", "replacement": "Bidirectional", "expectedMatches": 1}), "--actor-id", "yrs-peer", "--operation-id", "op-a2", "--artifact-id", "interop-1", "--kind", "markdown", "--mode", "edit", "--json"])
        if rc_am != 0 or not d_am or d_am.get("ok") is not True:
            raise RuntimeError(f"Rust Yrs typed mutation on KOffice bootstrap failed: rc={rc_am} d={d_am} err={e_am}")
        rc_ad, d_ad, e_ad = run_cli(arm_a, ["collab", "diff", str(st_a), "--output", str(yrs_delta), "--json"])
        if rc_ad != 0 or not yrs_delta.is_file():
            raise RuntimeError(f"Rust Yrs diff export failed: rc={rc_ad} d={d_ad} err={e_ad}")
        # Pure K (Arm B) applies Rust Yrs's real binary DeleteSet + TAG_STRING update and converges!
        rc_ba, d_ba, e_ba = run_cli(arm_b, ["collab", "apply", str(st_b), "--input", str(yrs_delta), "--actor-id", "yrs-peer", "--operation-id", "op-a2", "--artifact-id", "interop-1", "--kind", "markdown", "--mode", "edit", "--json"])
        rc_br, d_br, _ = run_cli(arm_b, ["collab", "read", str(st_b), "--json"])
        if rc_ba != 0 or rc_br != 0 or d_br["data"]["content"] != "Hello Bidirectional from pure K":
            raise RuntimeError(f"KOffice failed converging on Rust Yrs DeleteSet+String delta: rc={(rc_ba, rc_br)} d_ba={d_ba} d_br={d_br} err={e_ba}")
        # Rust Yrs emits SyncStep1 binary message -> KOffice handles & replies with SyncStep2!
        rc6, _, _ = run_cli(arm_a, ["collab", "sync-step1", str(st_a), "--output", str(step1_a), "--json"])
        rc7, d7, e7 = run_cli(arm_b, ["collab", "handle-message", str(st_b), "--input", str(step1_a), "--output", str(step2_b), "--json"])
        if rc6 != 0 or rc7 != 0 or not step2_b.is_file() or step2_b.read_bytes()[:2] != b"\x00\x01":
            raise RuntimeError(f"KOffice failed handling Rust Yrs SyncStep1: rc={(rc6, rc7)} d7={d7} err={e7}")

    ref = observations["A"][0]
    for arm, runs in observations.items():
        for run in runs:
            if run != ref:
                raise RuntimeError(f"ABBA M8 contract mismatch on arm {arm}:\nexpected={json.dumps(ref, indent=2)}\ngot={json.dumps(run, indent=2)}")

    report = {
        "gate": "ab-cli-mcp",
        "milestone": "M8",
        "ok": True,
        "schedule": "ABBA",
        "arm_a": {"path": str(arm_a), "sha256": sha256_file(arm_a)},
        "arm_b": {"path": str(arm_b), "sha256": sha256_file(arm_b)},
        "contract": ref,
        "native_only_checks": ["office_install_compat"],
        "cross_interop_mutated_docx_xlsx_pptx": True,
        "cross_interop_yjs_v1_koffice_yrs": True,
    }
    dump_json(out / "report.json", report)
    print(f"A-B CLI-MCP GATE PASSED (selected ABBA observations: DOCX/XLSX/PPTX + {ref['mcp']['mcp_tool_count']}/23 MCP tools + Yjs v1 KOffice<->Rust Yrs binary interop)")


if __name__ == "__main__":
    main()
