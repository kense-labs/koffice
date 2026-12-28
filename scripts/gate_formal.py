"""Gate 2: Formal verification — k verify (Z3 cross-check + proof cert + freeze) + independent Z3 replay + TLC TLA+."""
import argparse
import json
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

from toolchain import ROOT, dump_json, java_binary, k_compiler, sha256_file, tla_jar, tool_env, z3_binary

POLICY = Path("packages/koffice_policy/policy.k")
LOCK = Path("verification/policy.lock")
TLA_DIR = ROOT / "verification" / "tla"

# Each mutant starts from the original model and must fail on its own invariant.
TLC_CONTROLS = {
    "CompatInstall": [
        ('stage = "current"', 'TRUE', 'ExactImage', 'compat-image-mutant.log'),
        ('policy = "allow"', 'TRUE', 'PolicyEnforced', 'compat-policy-mutant.log'),
        ('IF ok THEN stage ELSE disk', 'IF ok THEN stage ELSE "missing"', 'FailureRollback', 'compat-rollback-mutant.log'),
    ],
    "SdkAsyncSave": [
        ('/\\ ~job.cancelled', '/\\ TRUE', 'Cancellation', 'tasks-cancel-mutant.log'),
        ('/\\ doc = 0 /\\ epoch = 0\n', '/\\ TRUE /\\ epoch = 0\n', 'StaleRejected', 'tasks-base-mutant.log'),
        ('/\\ doc = 0 /\\ epoch = 0\n', '/\\ doc = 0 /\\ TRUE\n', 'RevocationFinal', 'tasks-rights-mutant.log'),
        ('IF ok THEN @ + 1 ELSE @', 'IF ok THEN @ + 2 ELSE @', 'AtomicPublish', 'tasks-double-mutant.log'),
        ('IF ok THEN save.base ELSE saved', 'IF ok THEN doc ELSE saved', 'HonestSave', 'tasks-save-mutant.log'),
        ('/\\ remote = bound', '/\\ TRUE', 'ConflictProtected', 'tasks-conflict-mutant.log'),
        ('IF ok THEN save.base ELSE saved', 'IF ok THEN save.base ELSE doc', 'RejectedUnchanged', 'tasks-rejected-mutant.log'),
    ],
    "SdkRoomBatch": [
        ('Append(disk, Batch(Preview))', 'Append(disk, Batch(Prefix))', 'AtomicBatch', 'batch-prefix-mutant.log'),
        ('IF Mine(live) = {}', 'IF TRUE', 'OnceOnly', 'batch-retry-mutant.log'),
        ('Len(live) = 0', 'TRUE', 'CurrentBase', 'batch-stale-mutant.log'),
        ('allowed == /\\ writable = TRUE', 'allowed == /\\ TRUE', 'CurrentGrant', 'batch-revoked-mutant.log'),
        ('durable = TRUE', 'TRUE', 'DurableOnly', 'batch-persistence-mutant.log'),
        ('input /= "unguarded"', 'TRUE', 'GuardRequired', 'batch-guard-mutant.log'),
        ('input /= "invalidTail"', 'TRUE', 'NoFailedPrefix', 'batch-invalid-mutant.log'),
        ('input /= "wrongBytes"', 'TRUE', 'ExactOutput', 'batch-bytes-mutant.log'),
        ('IF valid THEN disk ELSE <<>>', '<<>>', 'HistoryPreserved', 'batch-boot-mutant.log'),
        ('IF valid THEN disk ELSE <<>>', 'disk', 'NoRejectedHistory', 'batch-corrupt-mutant.log'),
        ('1 \\in Mine(live) THEN 1 ELSE 0', '1 \\in Mine(live) THEN Len(live) ELSE 0', 'OriginalReceipt', 'batch-receipt-mutant.log'),
        ('bytes |-> At(disk,n)', 'bytes |-> At(disk,Len(disk))', 'WholeRestore', 'batch-restore-mutant.log'),
    ],
    "SdkRoomDrafts": [
        ('IF Mine(journal) = {} THEN Append', 'IF TRUE THEN Append', 'OnceOnly', 'drafts-retry-mutant.log'),
        ('binding \\notin {"wrongActor","wrongRoom","wrongBase"}\n                         /\\', 'TRUE\n                         /\\', 'IdentityBound', 'drafts-identity-mutant.log'),
        ('/\\ binding /= "reviewEnvelope"', '/\\ TRUE', 'NoReviewBypass', 'drafts-review-mutant.log'),
        ('valid == writable = TRUE', 'valid == TRUE', 'GrantRequired', 'drafts-revoked-mutant.log'),
        ('Len(journal) = checked', 'TRUE', 'NoStaleWrite', 'drafts-stale-mutant.log'),
        ('ELSE IF Disjoint(journal) THEN', 'ELSE IF TRUE THEN', 'SafeMerge', 'drafts-overlap-mutant.log'),
        ('IF result = "conflict" THEN TRUE', 'IF result = "conflict" THEN FALSE', 'DraftRetained', 'drafts-conflict-mutant.log'),
        ('IF valid THEN Append(journal,"mine") ELSE journal', 'IF valid THEN Append(journal,"mine") ELSE <<>>', 'PeerHistory', 'drafts-history-mutant.log'),
        ('IF writable THEN rev ELSE 0', 'IF writable THEN Len(journal) ELSE 0', 'ReceiptExact', 'drafts-receipt-mutant.log'),
    ],
    "SdkRoomReceipt": [
        ("sends' = sends\n", """sends' = IF phase = "unknown" THEN sends + 1 ELSE sends
""", "LookupOnly", "receipt-send-mutant.log"),
        ("journal' = journal", """journal' = IF phase = "unknown" /\\ journal = <<Mine>>
                  THEN Append(journal, Mine) ELSE journal""", "AtMostOnce", "receipt-append-mutant.log"),
        ("pending' = ~available", "pending' = FALSE", "UncertainRetained", "receipt-lost-mutant.log"),
        ('IF ~available THEN "unknown"', 'IF ~available THEN "cancelled"',
         "UncertainRetained", "receipt-denial-mutant.log"),
        ("journal[i].author = Mine.author", "TRUE", "ExactReceipt", "receipt-author-mutant.log"),
        ("journal[i].operation = Mine.operation", "TRUE", "ExactReceipt", "receipt-key-mutant.log"),
        ("revision == Base + 1", "revision == Base + Len(journal)", "OriginalRevision", "receipt-head-mutant.log"),
        ('IF found THEN "confirmed"', 'IF FALSE THEN "confirmed"', "AbsenceRequired", "receipt-absent-mutant.log"),
    ],
    "NativeWindowLifecycle": [
        ('PresentFrame ==\n    /\\ winState = "open"', 'PresentFrame ==\n    /\\ winState /= "uninit"',
         "NeverPresentAfterClose", "window-mutant.log"),
    ],
    "SdkAssignedReview": [
        ("IF msg.legacy THEN FALSE", "IF msg.legacy THEN TRUE", "LegacyBlocked", "review-legacy-mutant.log"),
        ("msg.reviewer = Binding.reviewer", "TRUE", "AssignedReviewer", "review-assignee-mutant.log"),
        ("msg.digest = Expected", "TRUE", "BoundDigest", "review-binding-mutant.log"),
        (r'permitted == /\ phase = "approved"', r"permitted == /\ TRUE",
         "ExplicitDecision", "review-unapproved-mutant.log"),
        ("destination = Scope", "TRUE", "SameScope", "review-scope-mutant.log"),
        (r"/\ changes.assignments = 0", r"/\ (changes.assignments % 2) = 0",
         "AssignmentFinal", "review-reassign-mutant.log"),
        (r"/\ changes.permission = 0", r"/\ changes.permission /= 1",
         "NoRevivedGrant", "review-restore-mutant.log"),
        ("changes.expired = FALSE", "TRUE", "Unexpired", "review-expired-mutant.log"),
        ("Binding.base = changes.rev", "TRUE", "LocalBase", "review-base-mutant.log"),
        ("Binding.submitter = server.login", "TRUE", "AuthenticatedSubmitter", "review-login-mutant.log"),
        ("Binding.roomBase = server.revision", "TRUE", "RoomBase", "review-room-base-mutant.log"),
        ("actual = Expected[2]", "TRUE", "VerifiedPreview", "review-preview-mutant.log"),
    ],
    "SdkLifecycle": [
        ('current.mode /= "closed"', "TRUE", "ClosedInvalid", "sdk-closed-mutant.log"),
        ("current.generation = h.generation", "TRUE", "StaleInvalid", "sdk-handle-mutant.log"),
        ('current.mode = "writer"', "TRUE", "ReadOnly", "sdk-reader-mutant.log"),
        ("New(@.generation + 1, mode)", "New(1, mode)", "NoGenerationReuse", "sdk-reuse-mutant.log"),
        (r'\A i \in Slots : slots[i].mode = "closed"', "TRUE",
         "RuntimeRequired", "sdk-shutdown-mutant.log"),
        (r"h.slot \notin bound", "TRUE", "EditorKeepsSession", "sdk-editor-mutant.log"),
    ],
    "SdkProposal": [
        ("doc' = doc", "doc' = [doc EXCEPT !.content = proposal.id]", "PreviewPure", "sdk-preview-mutant.log"),
        (r'ok == /\ proposal.status = "approved"', r'ok == /\ proposal.status \in {"approved", "pending"}',
         "ExplicitApproval", "sdk-approval-mutant.log"),
        (r"/\ id = proposal.id", r"/\ TRUE", "CorrectProposal", "sdk-proposal-id-mutant.log"),
        (r"writable /\ proposal.issued = grant", "proposal.issued = grant",
         "WritePermission", "sdk-readonly-apply-mutant.log"),
        ("proposal.issued = grant", "TRUE", "RevocationFinal", "sdk-restore-grant-mutant.log"),
        ("proposal.base = doc.rev", "TRUE", "CurrentBase", "sdk-proposal-base-mutant.log"),
        (r"proposal.base = doc.rev /\ ~proposal.expired", "proposal.base = doc.rev",
         "WithinTTL", "sdk-expiry-mutant.log"),
    ],
    "SdkTransactions": [
        (r"r = exported /\ r = doc.rev", "r = exported", "StaleAckRejected", "sdk-stale-ack-mutant.log"),
        (r"r = exported /\ r = doc.rev", "r = doc.rev", "ExportRequired", "sdk-export-mutant.log"),
        (r"valid /\ staged = doc.rev + 1", "valid", "StaleBatchRejected", "sdk-stale-batch-mutant.log"),
        ("ELSE doc\n          /\\ last'", "ELSE [doc EXCEPT !.cells[1] = staged]\n          /\\ last'",
         "AtomicBatch", "sdk-partial-write-mutant.log"),
        ("!.rev = @ + 1, !.pos = pos", "!.rev = @, !.pos = pos",
         "MonotoneRevision", "sdk-undo-revision-mutant.log"),
        ("id /= doc.saved", "pos - 1 /= doc.saved", "DirtyByIdentity", "sdk-branch-mutant.log"),
    ],
    "WorkspaceHistory": [
        (r"/\ seen[tab] = revision", r"/\ TRUE", "NoStaleSave", "history-mutant.log"),
    ],
    "WorkspaceRoom": [
        (r"/\ i <= durable", r"/\ TRUE", "DurableAcknowledgments", "room-mutant.log"),
        (r"/\ Can(actor, kind)", r"/\ TRUE", "Permissions", "room-permissions-mutant.log"),
        (r"/\ Fresh(actor, id)", r"/\ TRUE", "Idempotent", "room-idempotent-mutant.log"),
        (r"/\ i = revision + 1", r"/\ TRUE", "OrderedPulls", "room-pulls-mutant.log"),
        ("THEN HeadAt(target) ELSE durable + 1", "THEN durable + 1 ELSE durable + 1",
         "RestoreAppends", "room-restore-mutant.log"),
    ],
    "WorkspaceRoomAccess": [
        ("IF file.ok THEN file.member ELSE cache", "cache", "FreshDirectory", "room-cache-mutant.log"),
        ("CASE ~file.ok", "CASE FALSE", "FailClosed", "room-invalid-acl-mutant.log"),
        ("packet.key /= loaded.key", "FALSE", "TokenRequired", "room-token-mutant.log"),
        ("IF Can(loaded.role, packet.op)", "IF TRUE", "RoleRequired", "room-role-mutant.log"),
        ('THEN "pass" ELSE "permission_denied"', 'THEN "permission_denied" ELSE "permission_denied"',
         "CurrentRightsGranted", "room-grant-mutant.log"),
    ],
    "WorkspaceRoomRanges": [
        ("IF base' > Len(log)", "IF FALSE", "FutureRejected", "room-future-mutant.log"),
        ("IF prior = Restore THEN TRUE", "IF prior = Restore THEN FALSE",
         "RestoreBarrier", "room-barrier-mutant.log"),
        ("prior.sheet = edit.sheet", "FALSE", "OverlapRejected", "room-overlap-mutant.log"),
        ("prior.sheet = edit.sheet", "TRUE", "DisjointAllowed", "room-sheet-mutant.log"),
        ("Bottom(prior) > edit.row", "Bottom(prior) >= edit.row",
         "DisjointAllowed", "room-adjacent-mutant.log"),
    ],
}


def run_k_json(cmd: list, timeout: int = 300) -> dict:
    res = subprocess.run(cmd, cwd=ROOT, env=tool_env(), text=True, capture_output=True, timeout=timeout)
    try:
        data = json.loads(res.stdout)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"Non-JSON k verify output (rc={res.returncode}): {res.stderr[-1500:] or res.stdout[-1500:]}") from exc
    if res.returncode != 0 or data.get("ok") is not True:
        raise RuntimeError(f"k verify failed (rc={res.returncode}): {json.dumps(data.get('summary'), ensure_ascii=False)} {res.stderr[-800:]}")
    return data


DESKTOP_ENTRY = "packages/koffice_surface/workspace.k"
DESKTOP_CONTRACTS = {
    "koffice_surface::pdf_save_feedback": ("koffice_surface/pdf_surface.k",
                                         "bounded unavailable current clean rejected failure_visible success_visible"),
    "koffice_workspace::pdf_step_caret": ("koffice_surface/workspace.k", "bounded move left right"),
    "xlsx_ops::derived_delivery_count": ("koffice_xlsx/recalculate.k", "nonnegative suppressed complete"),
    "markdown::session_save_ready": ("koffice_markdown/markdown.k", "mode_valid no_preedit no_reentry available"),
    "markdown::history_retained": ("koffice_markdown/markdown.k", "room keep_all evict_oldest"),
    "koffice_workspace::cell_replace_fits": ("koffice_surface/workspace_cell.k", "ordered bounded capacity caret_fits accepts"),
    "docx_format::change_latin": ("koffice_docx/format_runs.k", "inspect_only clear_override same_tag new_tag"),
    "docx_format::uniform_family": ("koffice_docx/format_runs.k", "complete direct same_face"),
    "word_fonts::popup_left": ("koffice_surface/word_fonts.k", "visible aligned right_edge"),
    "word_fonts::move_row": ("koffice_surface/word_fonts.k", "bounded available empty next previous"),
    "word_proofing::close_hit": ("koffice_surface/proofing.k", "horizontal vertical reachable"),
    "word_proofing::next_focus": ("koffice_surface/proofing.k", "in_range tab_from_field forward reverse wrap back_wrap"),
    "koffice_surface::pdf_step_page": ("koffice_surface/pdf_surface.k", "in_range advance retreat stop_first stop_last"),
    "koffice_surface::prompt_replacement": ("koffice_surface/md_prompt.k", "rejected count capacity cursor"),
    "koffice_surface::prompt_scroll": ("koffice_surface/md_prompt.k", "nonnegative fits no_scroll right_edge"),
    "sheet_format::columns": ("koffice_surface/sheet_format.k", "readable inside wide"),
    "dialog_motion::duration": ("koffice_surface/dialog_motion.k", "reduced_immediate isolated enter leave known"),
    "dialog_motion::elapsed": ("koffice_surface/dialog_motion.k", "bounded finished active rollback"),
    "koffice_surface::word_status_space": ("koffice_surface/document_surface.k", "readable zoom_clear language_clear uses_space"),
    "koffice_surface::word_tab_step": ("koffice_surface/word_tabs.k", "bounded next previous at_end at_start"),
    "koffice_surface::word_tool_width": ("koffice_surface/word_tabs.k", "inside usable compact"),
    "koffice_surface::word_font_origin": ("koffice_surface/office_ribbon.k", "compact accessible full"),
    "pdf::pdf_byte_channel": ("koffice_pdf/vector_render.k", "byte_range unchanged saturates"),
    "word_proofing::has_selection": ("koffice_surface/proofing.k", "valid_paragraph nonempty selected"),
    "koffice_surface::word_ribbon_limit": ("koffice_surface/office_ribbon.k", "bounded fits reaches_end"),
    "koffice_surface::word_ribbon_page": ("koffice_surface/office_ribbon.k", "in_range moves_right moves_left overlap"),
    "koffice_surface::zoom_button_at": ("koffice_surface/office_ribbon.k", "known_action zoom_out zoom_in"),
    "raster::emoji_components_fit": ("koffice_raster/text_raster.k", "bounded longer accepts"),
    "raster::outline_span_ok": ("koffice_raster/outline_raster.k", "in_canvas bounded accepts_visible"),
    "desktop_script::range_area_ok": ("koffice_session/desktop_script.k", "bounded_area legal_area"),
}
DESKTOP_FILES = sorted({DESKTOP_ENTRY, "k.lock", *("packages/" + f for f, _ in DESKTOP_CONTRACTS.values())})


def check_desktop_proof(data, files):
    expected = {fn: clauses.split() for fn, (_, clauses) in DESKTOP_CONTRACTS.items()}
    if (not isinstance(data, dict) or data.get("solver") != "builtin" or not data.get("compiler")
            or data.get("entry") != DESKTOP_ENTRY or data.get("verified") != expected
            or data.get("sources") != {path: files[path] for path in DESKTOP_FILES}
            or type(data.get("total")) is not int or data["total"] < 119 + sum(map(len, expected.values()))):
        raise ValueError("Missing, incomplete or stale desktop contract verification")


def desktop_clauses(result):
    summary = result["summary"]
    stats = summary["stats"]
    if (result.get("ok") is not True or result["solver"] != "builtin" or stats["solver"] != "builtin"
            or result["escape_hatches"] or result["assumed_ffi"]
            or any(type(summary[k]) is not int or summary[k] != 0 for k in
                   ("counterexamples", "unknown", "failed", "weak_spec", "vacuous", "assumed_ffi",
                    "cached_hits", "bounded_checked"))
            or stats["total_obligations"] != summary["smt_verified"]
            or stats["total_obligations"] != sum(len(f["obligations"]) for f in result["functions"])):
        raise ValueError("Desktop verification failed or returned incomplete statistics")
    verified = {}
    for f in result["functions"]:
        name = f["name"]
        if name not in DESKTOP_CONTRACTS:
            continue
        path, clauses = DESKTOP_CONTRACTS[name]
        if name in verified or (ROOT / f["file"]).resolve() != ROOT / "packages" / path:
            raise ValueError(f"Duplicate or misplaced contract: {name}")
        verified[name] = []
        for item in f["obligations"]:
            if (item["kind"] != "ensures" or item["tier"] != "SMT-Verified" or item["solver"] != "builtin"
                    or item["cached"] is not False or not item["expr"]
                    or item["detail"] != "proved overflow-free and postcondition valid, witness sat, mutant caught"):
                raise ValueError(f"Incomplete proof: {name}")
            verified[name].append(item["clause"])
        if verified[name] != clauses.split():
            raise ValueError(f"Incorrect contract coverage: {name}")
    if verified.keys() != DESKTOP_CONTRACTS.keys():
        raise ValueError("Missing desktop function")
    return verified


def prove_desktop(compiler, out):
    files = {path: sha256_file(ROOT / path) for path in DESKTOP_FILES}
    version = subprocess.check_output([str(compiler), "--version"], cwd=ROOT, env=tool_env(),
                                      text=True, timeout=30).strip()
    result = run_k_json([str(compiler), "verify", DESKTOP_ENTRY, "--solver", "builtin",
                         "--stats", "--no-cache", "--json"])
    verified = desktop_clauses(result)
    data = dict(entry=DESKTOP_ENTRY, compiler=version, solver="builtin", sources=files,
                total=result["summary"]["smt_verified"], verified=verified)
    check_desktop_proof(data, {path: sha256_file(ROOT / path) for path in DESKTOP_FILES})
    dump_json(out / "desktop-proof.json", result)
    print(f"Desktop contracts: {version}, {sum(map(len, verified.values()))} named, {data['total']} total")
    return data


def prove_policy(compiler: Path, out: Path, freeze: bool) -> dict:
    z3 = z3_binary()
    smt_dir = out / "smt"
    if smt_dir.exists():
        shutil.rmtree(smt_dir)
    smt_dir.mkdir(parents=True, exist_ok=True)
    cert = out / "proof.cert"

    if freeze:
        subprocess.run([str(compiler), "verify", str(POLICY), "--freeze", str(LOCK), "--no-cache"],
                       cwd=ROOT, env=tool_env(), check=True)
        print(f"Froze {LOCK} ({sha256_file(ROOT / LOCK)[:12]})")

    if not (ROOT / LOCK).is_file():
        raise SystemExit(f"Missing {LOCK}; run `just formal-freeze` first.")

    result = run_k_json([
        str(compiler), "verify", str(POLICY),
        "--json", "--no-cache", "--cross-check",
        "--check-freeze", str(LOCK),
        "--emit-smt2", str(smt_dir),
        "--proof-cert", str(cert),
    ])
    dump_json(out / "k-proof.json", result)

    summary = result["summary"]
    for bad in ("counterexamples", "unknown", "failed", "weak_spec", "vacuous",
                "assumed_ffi", "cached_hits", "cross_disagreements"):
        if summary.get(bad, 0) != 0:
            raise RuntimeError(f"Non-zero formal failure metric '{bad}': {summary[bad]}")
    if result.get("escape_hatches") or not summary.get("freeze_ok"):
        raise RuntimeError("Unexpected escape hatches or freeze mismatch")

    count = summary["cross_checked"]
    if count < 119:
        raise RuntimeError("Missing policy obligations")
    if not count or count != summary["smt_verified"] or count != summary["smt2_emitted"]:
        raise RuntimeError(f"Count mismatch in proof summary: {summary}")

    verified = run_k_json([str(compiler), "verify", str(POLICY), "--json", "--verify-cert", str(cert)])
    if not verified.get("cert_verified"):
        raise RuntimeError("Proof certificate verification failed")
    dump_json(out / "certificate.json", verified)

    replayed = []
    for smt in sorted(smt_dir.glob("*.smt2")):
        text = smt.read_text("utf-8")
        if text.count("(check-sat)") != 3:
            raise RuntimeError(f"Unexpected SMT script shape in {smt.name}")
        audit = "\n".join(line for line in text.splitlines() if not line.startswith("(get-value "))
        ans = subprocess.run([str(z3), "-in", "-smt2"], input=audit, text=True, capture_output=True, check=True, timeout=30)
        lines = [ln.strip() for ln in ans.stdout.splitlines() if ln.strip()]
        if lines != ["K_WITNESS", "sat", "K_MUTANT", "sat", "K_PROOF", "unsat"]:
            raise RuntimeError(f"Independent Z3 replay failed for {smt.name}: {lines}")
        replayed.append({"file": smt.name, "sha256": sha256_file(smt), "result": lines})

    if len(replayed) != count:
        raise RuntimeError(f"SMT replay count mismatch: {len(replayed)} != {count}")
    dump_json(out / "z3-replay.json", replayed)
    return {
        "obligations_verified": count,
        "z3_replayed": len(replayed),
        "cert_verified": True,
        "freeze_ok": True,
        "z3_version": subprocess.check_output([str(z3), "--version"], text=True).strip(),
        "policy_sha256": sha256_file(ROOT / POLICY),
        "lock_sha256": sha256_file(ROOT / LOCK),
    }


def run_tla_models(out: Path) -> list:
    java = java_binary()
    jar = tla_jar()
    manifest = json.loads((TLA_DIR.parent / "models.lock").read_text("utf-8"))
    actual = {p.name: sha256_file(p) for p in TLA_DIR.iterdir() if p.suffix in {".tla", ".cfg"}}
    if manifest != actual:
        raise RuntimeError("TLA+ model inventory, bounds or properties differ from verification/models.lock")
    models = []
    tla_files = sorted(TLA_DIR.glob("*.tla"))
    if not tla_files:
        raise RuntimeError(f"No TLA+ models found in {TLA_DIR}")
    missing = TLC_CONTROLS.keys() - {p.stem for p in tla_files}
    if missing:
        raise RuntimeError(f"Missing models with required negative controls: {sorted(missing)}")
    for tla in tla_files:
        name = tla.stem
        cfg = TLA_DIR / f"{name}.cfg"
        if not cfg.is_file():
            raise RuntimeError(f"Missing TLC config: {cfg}")
        work = out / "tla" / name
        if work.exists():
            shutil.rmtree(work)
        work.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(tla, work / tla.name)
        shutil.copyfile(cfg, work / cfg.name)
        # TLC extracts its standard modules into the JVM temp directory.
        # Keep each run isolated from concurrent checks on the same machine.
        cmd = [str(java), "-Djava.io.tmpdir=.", "-XX:+UseParallelGC", "-Xmx512m", "-cp", str(jar),
               "tlc2.TLC", "-workers", "2", "-config", cfg.name, tla.name]
        proc = subprocess.run(cmd, cwd=work, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=240)
        (out / "tla" / f"{name}.log").write_text(proc.stdout, encoding="utf-8")
        m = re.search(r"(\d+) states generated, (\d+) distinct states found, 0 states left on queue\.", proc.stdout)
        if proc.returncode != 0 or not m or "Model checking completed. No error has been found." not in proc.stdout:
            raise RuntimeError(f"TLC failed for {name}:\n{proc.stdout[-1500:]}")
        depth_m = re.search(r"depth of the complete state graph search is (\d+)", proc.stdout)
        models.append({
            "model": name,
            "generated_states": int(m.group(1)),
            "distinct_states": int(m.group(2)),
            "depth": int(depth_m.group(1)) if depth_m else 0,
            "tla_sha256": sha256_file(tla),
            "cfg_sha256": sha256_file(cfg),
        })
        for guard, replacement, invariant, log in TLC_CONTROLS.get(name, []):
            source = tla.read_text("utf-8")
            if source.count(guard) != 1:
                raise RuntimeError(f"Expected exactly one mutation site for {name}.{invariant}")
            with tempfile.TemporaryDirectory(dir=out) as tmp:
                (Path(tmp) / tla.name).write_text(source.replace(guard, replacement), encoding="utf-8")
                shutil.copyfile(cfg, Path(tmp) / cfg.name)
                run = subprocess.run(cmd, cwd=tmp, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                     text=True, timeout=60)
                (out / log).write_text(run.stdout, encoding="utf-8")
                if run.returncode == 0 or f"Invariant {invariant} is violated" not in run.stdout:
                    raise RuntimeError(f"Missing counterexample for {invariant}")
                models[-1].setdefault("negative_control", invariant)
                models[-1].setdefault("negative_controls", []).append(invariant)
    return models


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--freeze", action="store_true")
    args = parser.parse_args()

    compiler = k_compiler()
    out = ROOT / "target/verification/formal"
    out.mkdir(parents=True, exist_ok=True)

    (out / "report.json").unlink(missing_ok=True)
    subprocess.run([str(compiler), "lock", "--offline", "--locked"], cwd=ROOT, env=tool_env(), check=True)
    desktop = prove_desktop(compiler, out)
    smt_report = prove_policy(compiler, out, freeze=args.freeze)
    tla_report = run_tla_models(out)
    report = {
        "gate": "formal",
        "ok": True,
        "smt": smt_report,
        "builtin": desktop,
        "tla": tla_report,
    }
    dump_json(out / "report.json", report)
    total_distinct = sum(m["distinct_states"] for m in tla_report)
    print(f"FORMAL GATE PASSED ({smt_report['z3_replayed']} Z3 SMT obligations replayed, {total_distinct} TLA+ distinct states across {len(tla_report)} model(s))")


if __name__ == "__main__":
    main()
