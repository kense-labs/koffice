// The host persists its ordered queue. No credential, approver or filesystem
// path enters a draft. This is an editor API, never an AI review shortcut.
namespace office;
import std;
import os;
import json;
import kgpui;
import koffice_surface;
import koffice_collab;
import koffice_session;
import .runtime;
import .rooms;

fn draft_command(kind: const u8[:], raw: const u8[:], cmd: session_engine::Command&) -> bool {
    if !session_engine::decode(kind,raw,cmd) { return false; }
    if kind == "docx" { return cmd.action[..] == "replace_text"; }
    return kind == "xlsx" && (cmd.action[..] == "set_number" || cmd.action[..] == "set_formula" ||
        cmd.action[..] == "set_cell");
}

// Re-encode from authenticated identity and a reconstructed predecessor
// before accepting any persisted bytes. The checksum is not authorization.
fn draft_record(ws: const koffice_workspace::DesktopWorkspace&, base: i64, op: const u8[:],
        raw: const u8[:], source: const u8[:], out: u8[>..]&) {
    out.clear();
    format(out,"{\"version\":1,\"room\":\"",ws.session.id[..],"\",\"actor\":");
    json::format_string(out,ws.session.account[..]);
    if ws.session.controlled { out.append(",\"controlled\":true"); }
    format(out,",\"base\":",base,",\"baseSha256\":\"",collab::sha256_hex_bytes(source)[..],"\",\"operation\":");
    json::format_string(out,op);
    out.append(",\"command\":");
    json::format_string(out,raw);
    let digest = collab::sha256_hex_bytes(out[..]);
    format(out,",\"sha256\":\"",digest[..],"\"}");
}

// A backward clock jump, elapsed monotonic time or wall time including sleep
// invalidates the cached permission. Only a new authenticated pull renews it.
fn draft_deadline(client: const room::Client&, mono: i64, wall: i64) -> i64 {
    if !client.controlled { return REJECTED; }
    if client.role < collab::MODE_EDIT || client.draft_seconds <= 0 ||
       client.draft_seconds > room::MAX_DRAFT_SECONDS { return READ_ONLY; }
    let duration = client.draft_seconds*1000000000;
    if client.draft_wall <= 0 || client.draft_start < 0 || wall < client.draft_wall ||
       mono < client.draft_start || wall-client.draft_wall >= duration ||
       mono-client.draft_start >= duration { return EXPIRED; }
    return client.draft_wall/1000000 + client.draft_seconds*1000;
}

fn room_draft_deadline(ws: const koffice_workspace::DesktopWorkspace&) -> i64 {
    if !room_ready(ws) { return INVALID_HANDLE; }
    return draft_deadline(ws.session,clock_ns(),time_ns());
}

// No network request. Only the last locally authorized revision may be used.
fn room_prepare(ws: koffice_workspace::DesktopWorkspace&, expected: i64, op: const u8[:],
        raw: const u8[:], out: u8[>..]&) -> i64 {
    if !room_ready(ws) { return INVALID_HANDLE; }
    if !room::valid_string(op,1,64) { return INVALID_ARGUMENT; }
    if ws.session.role < collab::MODE_EDIT { return READ_ONLY; }
    if ws.session.controlled {
        let deadline = room_draft_deadline(ws);
        if deadline < 0 { return deadline; }
    }
    if expected != ws.session.revision { return STALE; }
    for e in ws.room_timeline {
        if e.actor[..] == ws.session.account[..] && e.id[..] == op { return REJECTED; }
    }
    let kind = room_kind(ws.tabs[0].surface);
    var cmd = session_engine::Command { .. };
    if !draft_command(kind,raw,cmd) { return REJECTED; }
    var bytes: u8[>..] = [];
    if !room_at(ws,expected,bytes) || session_engine::edit(kind,bytes[..],raw).len == 0 { return REJECTED; }
    var record: u8[>..] = [];
    draft_record(ws,expected,op,raw,bytes[..],record);
    if record.len > 524288 { return LIMIT; }
    if ws.session.controlled {
        let deadline = room_draft_deadline(ws);
        if deadline < 0 { return deadline; }
    }
    out.clear();
    out.append(record[..]);
    return OK;
}

// Rebase only if every intervening event is understood. A restore or a
// reviewed batch may have touched arbitrary positions, including other tabs.
fn draft_disjoint(ws: const koffice_workspace::DesktopWorkspace&, base: i64,
        original: const u8[:], cmd: const session_engine::Command&) -> bool {
    if base < 0 || base > ws.room_timeline.len || ws.room_timeline.len != ws.session.revision { return false; }
    if base == ws.session.revision { return true; }
    if cmd.action[..] == "set_formula" { return false; }
    let word = cmd.action[..] == "replace_text";
    var row = 0;
    var left = 0;
    if word && !session_engine::unique_location(original,cmd.needle[..],row,left) { return false; }
    for e in ws.room_timeline[base..] {
        if e.kind == room::RESTORE || e.kind == room::REVIEW_BATCH { return false; }
        if word {
            if e.kind != room::SPLICE && e.kind != room::FORMAT { return false; }
            if e.row != row { continue; }
            if e.col >= left+cmd.needle.len { continue; }
            if e.col+e.delta > left { return false; }
            if e.kind == room::SPLICE {
                if e.rev < 1 || e.rev >= ws.room_heads.len { return false; }
                let i = ws.room_heads[e.rev];
                if i < 0 || i >= ws.edits.len { return false; }
                left += ws.edits[i].size-e.delta;
            }
        } else {
            if e.kind != koffice_workspace::EDIT_TEXT && e.kind != koffice_workspace::EDIT_NUMBER &&
                e.kind != koffice_workspace::EDIT_FORMULA && e.kind != room::PASTE && e.kind != room::FILL {
                return false;
            }
            if cmd.sheet != e.sheet { continue; }
            let height,width = room::extent(e.kind,e.delta);
            if height <= 0 || width <= 0 || (cmd.row >= e.row && cmd.row < e.row+height &&
                cmd.col >= e.col && cmd.col < e.col+width) { return false; }
        }
    }
    if !word { return true; }
    var latest: u8[>..] = [];
    var current_row = 0;
    var current_left = 0;
    return room_at(ws,ws.session.revision,latest) &&
        session_engine::unique_location(latest[..],cmd.needle[..],current_row,current_left) &&
        current_row == row && current_left == left;
}

fn draft_open(ws: koffice_workspace::DesktopWorkspace&, record: const u8[:], preview: bool, out: u8[>..]&) -> i64 {
    if !room_ready(ws) { return INVALID_HANDLE; }
    if record.len < 1 || record.len > 524288 { return INVALID_ARGUMENT; }
    var raw: u8[>..] = [];
    var op: u8[..64] = "";
    var base: i64 = -1;
    {
        var nodes: json::Node[>..] = [];
        var decoded: u8[>..] = [];
        let obj, error = json::parse(record,nodes,decoded);
        if error.len != 0 { return INVALID_ARGUMENT; }
        guard obj else { return INVALID_ARGUMENT; }
        let data, has_cmd = json::as_string(json::member(obj,"command"));
        let name, has_id = json::as_string(json::member(obj,"operation"));
        let rev, has_rev = json::as_i64(json::member(obj,"base"));
        if !has_cmd || !has_id || !has_rev || rev < 0 || !room::valid_string(name,1,64) { return INVALID_ARGUMENT; }
        raw.append(data);
        op.append(name);
        base = rev;
    }
    let kind = room_kind(ws.tabs[0].surface);
    var cmd = session_engine::Command { .. };
    if !draft_command(kind,raw[..],cmd) { return REJECTED; }
    let current = room_pull(ws);
    if current < 0 { return current; }
    if ws.session.role < collab::MODE_EDIT { return READ_ONLY; }
    if ws.session.controlled && ws.session.draft_seconds <= 0 { return READ_ONLY; }
    var source: u8[>..] = [];
    if !room_at(ws,base,source) { return STALE; }
    var canonical: u8[>..] = [];
    draft_record(ws,base,op[..],raw[..],source[..],canonical);
    if record != canonical[..] { return REJECTED; }
    let local = session_engine::edit(kind,source[..],raw[..]);
    if local.len == 0 { return REJECTED; }
    if preview {
        out.clear();
        out.append(local[..]);
        return OK;
    }
    // An acknowledgement may have been lost even when a subsequent peer
    // has edited the same range. Authenticate and reconcile before merging.
    let prior = room_receipt(ws,current,op[..],cmd,"");
    if prior != 0 { return prior; }
    if !draft_disjoint(ws,base,source[..],cmd) { return room_failure(ws,"revision_conflict"); }
    return room_submit(ws,current,op[..],raw[..],"",0,false,false,true);
}

fn room_resume(ws: koffice_workspace::DesktopWorkspace&, record: const u8[:]) -> i64 {
    var unused: u8[>..] = [];
    return draft_open(ws,record,false,unused);
}

fn room_draft_copy(ws: koffice_workspace::DesktopWorkspace&, record: const u8[:], out: u8[>..]&) -> i64 {
    return draft_open(ws,record,true,out);
}
