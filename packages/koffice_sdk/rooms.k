// One dedicated, pathless workspace per room. The host retains this root.
// Never alias the same editable document through an OfficeRuntime session.
namespace office;
import std;
import os;
import koffice_surface;
import koffice_collab;
import koffice_session;
import koffice_docx;
import koffice_xlsx;
import koffice_formula;
import koffice_pptx;
import koffice_markdown;
import koffice_pdf;
import kgpui;
import .runtime;
import .transactions;

fn room_kind(surface: i64) -> const u8[:] {
    if surface == kgpui_theme::SURFACE_DOCUMENT { return "docx"; }
    if surface == kgpui_theme::SURFACE_SPREADSHEET { return "xlsx"; }
    if surface == kgpui_theme::SURFACE_PRESENTATION { return "pptx"; }
    if surface == kgpui_theme::SURFACE_MARKDOWN { return "md"; }
    if surface == kgpui_theme::SURFACE_PDF { return "pdf"; }
    return "";
}

fn room_ready(ws: const koffice_workspace::DesktopWorkspace&) -> bool {
    return ws.session.port > 0 && ws.session.account.len > 0 && ws.session.id.len == 32 &&
        ws.active_tab == 0 && ws.tabs.len == 1 && ws.tabs[0].path_len == 0 && ws.paths.len == 0;
}

fn room_failure(ws: koffice_workspace::DesktopWorkspace&, reason: const u8[:]) -> i64 {
    koffice_workspace::fail(ws,reason);
    if reason == "permission_denied" || reason == "access_denied" { return READ_ONLY; }
    if reason == "revision_conflict" || reason == "stale_revision" { return STALE; }
    if reason == "approval_expired" { return EXPIRED; }
    if reason == "commit_unknown" { return COMMIT_UNKNOWN; }
    if reason == "room_limit" { return LIMIT; }
    return REJECTED;
}

fn room_reset(ws: koffice_workspace::DesktopWorkspace&) {
    secure_zero(ws.session.credential[..]);
    ws.session = room::Client { .. };
    ws.active_tab = -1;
    ws.history = version_history::Panel { .. };
    ws.tabs.clear();
    ws.sources.clear();
    ws.md_source.clear();
    ws.edits.clear();
    ws.payloads.clear();
    ws.room_document.clear();
    ws.room_timeline.clear();
    ws.room_heads.clear();
    ws.sheet_cursors.clear();
    ws.last_error.clear();
}

fn room_close(ws: koffice_workspace::DesktopWorkspace&) -> i64 {
    if !room_ready(ws) { return INVALID_HANDLE; }
    room_reset(ws);
    return OK;
}

// A malformed or incomplete response must never publish a partial revision.
fn room_copy(dst: koffice_workspace::DesktopWorkspace&, src: const koffice_workspace::DesktopWorkspace&) {
    room_reset(dst);
    dst.session = src.session;
    dst.active_tab = 0;
    dst.tabs.push(src.tabs[0]);
    dst.sources.append(src.sources[..]);
    dst.md_source.append(src.md_source[..]);
    dst.edits.append(src.edits[..]);
    dst.payloads.append(src.payloads[..]);
    dst.room_document.append(src.room_document[..]);
    dst.room_timeline.append(src.room_timeline[..]);
    dst.room_heads.append(src.room_heads[..]);
}

fn room_exchange(ws: koffice_workspace::DesktopWorkspace&, pending: koffice_workspace::DesktopWorkspace&,
        actor: const u8[:], op: koffice_workspace::Edit, payload: const u8[:]) -> i64 {
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var slides = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    if !koffice_workspace::project(pending,pending.tabs[0],doc,sheet,calc,slides,md,pdf_doc) {
        return room_failure(ws,"document_parse_failed");
    }
    if !koffice_workspace::exchange_edits(pending,doc,sheet,calc,slides,md,pdf_doc,op,payload) {
        ws.session.online = false;
        if pending.last_error[..] != "room_unavailable" { ws.session.draft_seconds = 0; }
        return room_failure(ws,pending.last_error[..]);
    }
    if pending.session.account[..] != actor {
        ws.session.online = false;
        ws.session.draft_seconds = 0;
        return room_failure(ws,"actor_mismatch");
    }
    pending.session.draft_write = false;
    pending.session.expected_output.clear();
    pending.session.approval_expires = 0;
    room_copy(ws,pending);
    return ws.session.revision;
}

// Use the server-authenticated actor and the original bytes, never a later
// export. Omit both TLS parameters only for the fixed loopback endpoint.
fn room_connect(ws: koffice_workspace::DesktopWorkspace&, kind: const u8[:], seed: const u8[:],
        port: i32, actor: const u8[:], host: const u8[:] = "", ca_file: const u8[:] = "", credential: const u8[:] = "") -> i64 {
    if ws.tabs.len != 0 || ws.paths.len != 0 || ws.session.port != 0 { return BUSY; }
    if port < 1 || port > 65535 || !room::valid_string(actor,1,64) || (host.len == 0) != (ca_file.len == 0) {
        return INVALID_ARGUMENT;
    }
    if credential.len > 0 && (host.len == 0 || !room::valid_string(credential,16,128)) { return INVALID_ARGUMENT; }
    if seed.len > room_transport::SOURCE_LIMIT { return LIMIT; }
    if !session_engine::validate(kind,seed) { return INVALID_FILE; }
    var pending = koffice_workspace::DesktopWorkspace { active_tab: 0, .. };
    let surface = koffice_workspace::detect_surface_from_path(str("memory.",kind)[..]);
    if room_kind(surface) != kind { return INVALID_ARGUMENT; }
    pending.tabs.push(koffice_workspace::TabEntry { surface: surface, source_len: seed.len, .. });
    pending.sources.append(seed);
    if !koffice_workspace::init_room(pending,port) { return INVALID_HANDLE; }
    if credential.len > 0 {
        pending.session.controlled = true;
        pending.session.credential.append(credential);
    }
    if host.len > 0 && !room_transport::configure(pending.session.endpoint,host,ca_file) {
        return room_failure(ws,"invalid_room_authority");
    }
    return room_exchange(ws,pending,actor,koffice_workspace::Edit { kind: room::SYNC, .. },"");
}

fn room_pull(ws: koffice_workspace::DesktopWorkspace&) -> i64 {
    if !room_ready(ws) { return INVALID_HANDLE; }
    var pending = koffice_workspace::DesktopWorkspace { .. };
    room_copy(pending,ws);
    let actor = ws.session.account;
    return room_exchange(ws,pending,actor[..],koffice_workspace::Edit { kind: room::SYNC, .. },"");
}

// Rebuild the immutable predecessor chain. A restore can have redirected
// the forward links of a historical branch since this operation committed.
fn room_at(ws: const koffice_workspace::DesktopWorkspace&, revision: i64, bytes: u8[>..]&) -> bool {
    if revision < 0 || revision >= ws.room_heads.len { return false; }
    var view = koffice_workspace::DesktopWorkspace { .. };
    room_copy(view,ws);
    var cursor = view.room_heads[revision];
    view.tabs[0].cursor = cursor;
    var next = -1;
    while cursor >= 0 {
        view.edits[cursor].next = next;
        next = cursor;
        cursor = view.edits[cursor].previous;
    }
    view.tabs[0].first = next;
    return room_bytes(view,bytes) == OK;
}

// Call only after authenticating a fresh pull. Compare the decoded command
// with the actual journal operation, never with the current document value.
// Zero means this actor has no receipt for the requested ID.
fn room_receipt(ws: koffice_workspace::DesktopWorkspace&, expected: i64, operation_id: const u8[:],
        cmd: const session_engine::Command&, digest: const u8[:]) -> i64 {
    for e in ws.room_timeline {
        if e.actor[..] != ws.session.account[..] || e.id[..] != operation_id { continue; }
        if !room::can_submit(ws.session.role,e.kind,ws.tabs[0].surface == kgpui_theme::SURFACE_PDF) {
            return room_failure(ws,"permission_denied");
        }
        if expected != e.rev-1 && (digest.len != 0 || expected != ws.session.revision) {
            return room_failure(ws,"stale_revision");
        }
        let action = cmd.action;
        let kind = if action[..] == "review_batch" { room::REVIEW_BATCH }
            else if action[..] == "replace_text" { room::SPLICE }
            else if action[..] == "set_number" { koffice_workspace::EDIT_NUMBER }
            else if action[..] == "set_formula" { koffice_workspace::EDIT_FORMULA }
            else if action[..] == "add_slide" { koffice_workspace::EDIT_SLIDE }
            else if action[..] == "rotate_pdf" { koffice_workspace::EDIT_ROTATE }
            else { koffice_workspace::EDIT_TEXT };
        if e.kind != kind || e.rev < 1 || e.rev >= ws.room_heads.len { return room_failure(ws,"operation_id_conflict"); }
        let index = ws.room_heads[e.rev];
        if index < 0 || index >= ws.edits.len { return room_failure(ws,"operation_id_conflict"); }
        let saved = ws.edits[index];
        if ws.payloads[saved.off..saved.off+saved.size] != cmd.text[..] || e.sheet != cmd.sheet {
            return room_failure(ws,"operation_id_conflict");
        }
        var row = if action[..] == "rotate_pdf" { cmd.page } else { cmd.row };
        var col = cmd.col;
        var delta = cmd.delta;
        if kind == room::SPLICE {
            var original: u8[>..] = [];
            if !room_at(ws,e.rev-1,original) || !session_engine::unique_location(original[..],cmd.needle[..],row,col) {
                return room_failure(ws,"operation_id_conflict");
            }
            delta = cmd.needle.len;
        }
        if e.row != row || e.col != col || e.delta != delta { return room_failure(ws,"operation_id_conflict"); }
        if digest.len > 0 {
            var actual: u8[>..] = [];
            if !room_at(ws,e.rev,actual) || collab::sha256_hex_bytes(actual[..])[..] != digest {
                return room_failure(ws,"operation_id_conflict");
            }
        }
        ws.last_error.clear();
        return if digest.len > 0 { e.rev } else { ws.session.revision };
    }
    return 0;
}

// Direct submissions accept one SDK command. Only the approved path below
// can supply an array, which is replayed by the same restricted SDK engine.
// Poll before submitting so a changed process credential cannot silently
// change the author. The server checks the current ACL on the write itself.
fn room_submit(ws: koffice_workspace::DesktopWorkspace&, expected: i64, operation_id: const u8[:],
        raw: const u8[:], output_digest: const u8[:] = "", expires: i64 = 0, lookup_only: bool = false,
        grouped: bool = false, draft: bool = false) -> i64 {
    if !room_ready(ws) { return INVALID_HANDLE; }
    if !room::valid_string(operation_id,1,64) { return INVALID_ARGUMENT; }
    if output_digest.len > 0 && (output_digest.len != 64 || operation_id.len != 64) { return INVALID_ARGUMENT; }
    let surface = ws.tabs[0].surface;
    var cmd = session_engine::Command { .. };
    if grouped {
        if output_digest.len != 64 || raw.len == 0 || raw.len > room::MAX_BATCH ||
            (surface != kgpui_theme::SURFACE_DOCUMENT && surface != kgpui_theme::SURFACE_SPREADSHEET) { return INVALID_ARGUMENT; }
        cmd.action.append("review_batch");
        format(cmd.text,output_digest,"\n",raw);
    } else if !session_engine::decode(room_kind(surface),raw,cmd) { return room_failure(ws,"invalid_command"); }
    let rev = room_pull(ws);
    if rev < 0 { return if lookup_only { room_failure(ws,"commit_unknown") } else { rev }; }
    let receipt = room_receipt(ws,expected,operation_id,cmd,output_digest);
    if lookup_only && receipt == READ_ONLY { return room_failure(ws,"commit_unknown"); }
    if receipt != 0 { return receipt; }
    if lookup_only { return room_failure(ws,"not_committed"); }
    if draft && ws.session.controlled && ws.session.draft_seconds <= 0 { return READ_ONLY; }
    if expected != rev { return room_failure(ws,"stale_revision"); }
    if ws.session.role < collab::MODE_EDIT { return room_failure(ws,"permission_denied"); }
    var edit = koffice_workspace::Edit { kind: koffice_workspace::EDIT_TEXT, sheet_id: 0, .. };
    let action = cmd.action;
    if grouped {
        edit.kind = room::REVIEW_BATCH;
    } else if action[..] == "replace_text" || action[..] == "set_number" || action[..] == "set_formula" {
        // Preflight the exact current file. A bare room edit must not turn
        // an invalid formula or an ambiguous replacement into an append.
        var source: u8[>..] = [];
        let status = room_bytes(ws,source);
        if status < 0 { return status; }
        if session_engine::edit(room_kind(surface),source[..],raw).len == 0 {
            return room_failure(ws,"invalid_command");
        }
        if action[..] == "replace_text" {
            var paragraph = 0;
            var offset = 0;
            if !session_engine::unique_location(source[..],cmd.needle[..],paragraph,offset) {
                return room_failure(ws,"invalid_command");
            }
            edit.kind = room::SPLICE;
            edit.row = paragraph;
            edit.col = offset;
            edit.delta = cmd.needle.len;
        } else {
            edit.kind = if action[..] == "set_number" { koffice_workspace::EDIT_NUMBER } else { koffice_workspace::EDIT_FORMULA };
        }
    } else if action[..] != "type_text" && action[..] != "set_cell" && action[..] != "add_slide" && action[..] != "rotate_pdf" {
        return room_failure(ws,"invalid_command");
    }
    if surface == kgpui_theme::SURFACE_SPREADSHEET {
        edit.sheet_id = cmd.sheet;
        edit.row = cmd.row;
        edit.col = cmd.col;
    } else if surface == kgpui_theme::SURFACE_PRESENTATION {
        edit.kind = koffice_workspace::EDIT_SLIDE;
    } else if surface == kgpui_theme::SURFACE_PDF {
        edit.kind = koffice_workspace::EDIT_ROTATE;
        edit.row = cmd.page;
        edit.delta = cmd.delta;
    }
    var pending = koffice_workspace::DesktopWorkspace { .. };
    room_copy(pending,ws);
    pending.session.draft_write = draft;
    pending.session.next_id.append(operation_id);
    if output_digest.len > 0 {
        pending.session.expected_output.append(output_digest);
        pending.session.approval_expires = expires;
    }
    let actor = ws.session.account;
    let result = room_exchange(ws,pending,actor[..],edit,cmd.text[..]);
    if result >= 0 {
        // A direct, non-overlapping write may merge with a concurrent edit.
        // Reviewed writes must always be the immediate successor of their base.
        let base = if output_digest.len == 0 { result } else { expected };
        let confirmed = room_receipt(ws,base,operation_id,cmd,output_digest);
        if confirmed > 0 { return confirmed; }
    }
    // A failed exchange can follow a successful append. Reconcile against
    // the authenticated log before reporting either success or cancellation.
    let reason = ws.last_error;
    if room_pull(ws) < 0 { return room_failure(ws,"commit_unknown"); }
    let base = if output_digest.len == 0 { ws.session.revision } else { expected };
    let confirmed = room_receipt(ws,base,operation_id,cmd,output_digest);
    if confirmed == READ_ONLY { return room_failure(ws,"commit_unknown"); }
    if confirmed != 0 { return confirmed; }
    return room_failure(ws,if result < 0 { reason[..] } else { "not_committed" });
}

fn room_export(ws: koffice_workspace::DesktopWorkspace&, expected: i64, out: u8[>..]&) -> i64 {
    let rev = room_pull(ws);
    if rev < 0 { return rev; }
    if rev != expected { return room_failure(ws,"stale_revision"); }
    return room_bytes(ws,out);
}

fn room_bytes(ws: koffice_workspace::DesktopWorkspace&, out: u8[>..]&) -> i64 {
    var doc = writer::WriterDocument { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var calc = formula::Workbook { .. };
    var slides = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdf_doc = pdf::PdfDocument { .. };
    var bytes: u8[>..] = [];
    let tab = ws.tabs[0];
    if !koffice_workspace::project(ws,tab,doc,sheet,calc,slides,md,pdf_doc) ||
       !koffice_workspace::serialize(ws,tab,slides,pdf_doc,bytes) ||
       !session_engine::validate(room_kind(tab.surface),bytes[..]) {
        return room_failure(ws,"export_failed");
    }
    out.clear();
    out.append(bytes[..]);
    return OK;
}

// A review session is a reference to a particular authoritative revision.
// It can prepare one atomic batch and cannot publish to local history directly.
fn room_open_review(ws: koffice_workspace::DesktopWorkspace&, rt: OfficeRuntime&, expected: i64,
        tenant: const u8[:], reviewer: const u8[:]) -> i64 {
    var seed: u8[>..] = [];
    let status = room_export(ws,expected,seed);
    if status < 0 { return status; }
    if ws.session.role < collab::MODE_EDIT { return READ_ONLY; }
    let kind = room_kind(ws.tabs[0].surface);
    if kind != "docx" && kind != "xlsx" { return REJECTED; }
    let id = open_bytes(rt,kind,seed[..]);
    if id < 0 { return id; }
    let bound = bind_review(rt,id,tenant,ws.session.id[..],reviewer);
    if bound < 0 {
        let _ = close(rt,id);
        return bound;
    }
    let i = locate(rt,id);
    rt.sessions[i].room_rev = expected;
    rt.sessions[i].revision = expected;
    rt.sessions[i].submitter = ws.session.account;
    return id;
}

fn room_apply(ws: koffice_workspace::DesktopWorkspace&, rt: OfficeRuntime&, id: i64, proposal: i64) -> i64 {
    let i = locate(rt,id);
    if i < 0 { return i; }
    var s = rt.sessions[i];
    let lookup_only = proposal > 0 && s.room_unconfirmed == proposal && s.proposal == proposal;
    if !lookup_only {
        let status = proposal_status(rt,id,proposal);
        if status < 0 { return status; }
        if !s.approved { return NEED_APPROVAL; }
    }
    if !room_ready(ws) || s.room_rev < 0 || s.document[..] != ws.session.id[..] ||
       s.submitter[..] != ws.session.account[..] || s.review_digest.len != 64 { return REJECTED; }
    let row = rt.snapshots[record_index(rt,proposal)];
    let end = row.start+row.size;
    var cmd: u8[>..] = [];
    let grouped = !single_command(rt.pool[end..end+row.commands],cmd);
    if grouped {
        cmd.clear();
        cmd.append(rt.pool[end..end+row.commands]);
    }
    let digest = collab::sha256_hex_bytes(rt.pool[row.start..end]);
    let result = room_submit(ws,s.room_rev,s.review_digest[..],cmd[..],digest[..],s.expires,lookup_only,grouped);
    if result == COMMIT_UNKNOWN {
        if !lookup_only { emit(rt,s,"RoomCommitUnknown",proposal); }
        s.room_unconfirmed = proposal;
        rt.sessions[i] = s;
        return result;
    }
    s.room_unconfirmed = 0;
    if result < 0 {
        revoke(rt,s);
        rt.sessions[i] = s;
        return result;
    }
    // The room is the only writer. Keep the immutable source for inspection
    // and invalidate this approval, even after a lost-response retry.
    var receipt = s;
    receipt.revision = result;
    emit(rt,receipt,"RoomProposalApplied",proposal);
    rt.snapshots[record_index(rt,proposal)].owner = 0;
    compact(rt);
    reset_proposal(s);
    s.readonly = true;
    rt.sessions[i] = s;
    return result;
}
