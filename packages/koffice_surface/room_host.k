// A single local sequencer validates changes using the real import, command
// and export paths. Only typed editor operations can enter a journal.
namespace room_host;
import std;
import os;
import path;
import crypto;
import net;
import tls;
import json;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;
import koffice_pptx;
import koffice_markdown;
import koffice_pdf;
import koffice_ui;
import koffice_collab;
import kgpui;
import .workspace;

root struct Host {
    members: room::Member[>..] = [],
    member_path: u8[>..] = [],
    private_acl: bool = false,
    controlled: bool = false,
    document: u8[..96] = "",
    room_id: u8[..32] = "",
    source: u8[>..] = [],
    source_key: u8[..64] = "",
    path: u8[>..] = [],
    log: u8[>..] = [],
    offsets: i64[>..] = [],
    events: room::Event[>..] = [],
    surface: i64 = -1,
}

// A failed projection is thrown away without touching the live log.
fn validate(h: const Host&, candidate: const u8[:], expected_output: const u8[:] = "") -> bool {
    var ws = koffice_workspace::DesktopWorkspace { .. };
    var doc = writer::WriterDocument { .. };
    var calc = formula::Workbook { .. };
    var sheet = xlsx::SpreadsheetModel { .. };
    var deck = pptx::PresentationDeck { .. };
    var md = markdown::MdDocument { .. };
    var pdoc = pdf::PdfDocument { .. };
    ws.tabs.push(koffice_workspace::TabEntry { surface: h.surface, source_len: h.source.len, .. });
    ws.active_tab = 0;
    ws.sources.append(h.source[..]);
    if !koffice_workspace::project(ws, ws.tabs[0],doc,sheet,calc,deck,md,pdoc) ||
        !koffice_workspace::init_room(ws,0) { return false; }
    var pos = h.offsets[0];
    while pos < candidate.len {
        let len = find(candidate[pos..],"\n");
        if len <= 0 { return false; }
        var e = room::Event { .. };
        var text: u8[>..] = [];
        if !room::decode_event(candidate[pos..pos+len],e,text) ||
            !koffice_workspace::apply_room_event(ws,doc,sheet,calc,deck,md,pdoc,e,text[..]) { return false; }
        pos += len+1;
    }
    var rendered: u8[>..] = [];
    if !koffice_workspace::serialize(ws,ws.tabs[0],deck,pdoc,rendered) { return false; }
    if expected_output.len > 0 && collab::sha256_hex_bytes(rendered[..])[..] != expected_output { return false; }
    return koffice_workspace::load_source(h.surface,rendered[..],doc,sheet,calc,deck,md,pdoc,ws.md_source);
}

fn private_members(file: const u8[:]) -> bool {
    return stat_kind(file,false) == 1 && (stat_mode(file,false) & 511) == 384;
}

fn init(h: Host&, source: const u8[:], journal: const u8[:], members: const u8[:], existing_only: bool = false) -> bool {
    if h.private_acl && !private_members(members) { return false; }
    if !room::load_members(members,h.members,h.controlled) || !read_file(source,h.source) { return false; }
    h.member_path.append(members);
    var resolved: u8[>..] = [];
    if !realpath(source,resolved) { return false; }
    h.source_key.append(collab::sha256_hex_bytes(resolved[..])[..]);
    h.surface = koffice_workspace::detect_surface_from_path(source);
    if h.surface < 0 { return false; }
    h.document.append(koffice_workspace::surface_name(h.surface));
    h.document.push('-');
    h.document.append(collab::sha256_hex_bytes(h.source[..])[..]);
    h.path.append(journal);
    let hdr = str(if h.controlled { "KOfficeRoom1C " } else { "KOfficeRoom1 " },h.document[..]," ");
    let exists = file_exists(journal);
    if existing_only && !exists { return false; }
    if exists {
        if stat_size(journal,true) > room::MAX_LOG || !read_file(journal,h.log) || !starts_with(h.log[..],hdr[..]) { return false; }
        let end = find(h.log[..],"\n");
        if end != hdr.len + 32 || !room::valid_string(h.log[hdr.len..end],32,32) { return false; }
        h.room_id.append(h.log[hdr.len..end]);
    } else {
        var id: u8[>..] = [];
        if !room::new_id(id) { return false; }
        h.room_id.append(id[..]);
        format(h.log,hdr[..],id[..],"\n");
    }
    var pos = hdr.len+33;
    h.offsets.push(pos);
    while pos < h.log.len {
        var e = room::Event { .. };
        var payload: u8[>..] = [];
        let size = find(h.log[pos..],"\n");
        if size <= 0 || !room::decode_event(h.log[pos..pos+size],e,payload) || e.rev != h.events.len+1 { return false; }
        for old in h.events { if old.id[..] == e.id[..] && old.actor[..] == e.actor[..] { return false; } }
        h.events.push(e);
        pos += size + 1;
        h.offsets.push(pos);
    }
    if !validate(h,h.log[..]) { return false; }
    return exists || (!file_exists(journal) && write_file_atomic(journal,h.log[..]));
}

fn conflicts(h: const Host&, e: room::Event) -> bool {
    if e.rev > h.events.len { return true; }
    if e.rev == h.events.len { return false; }
    if e.kind == room::RESTORE || e.kind == room::REPLACE || e.kind == room::REVIEW_BATCH ||
       e.kind == koffice_workspace::EDIT_RESOLVE { return true; }
    for prior in h.events[e.rev..] {
        // A reviewed batch can affect multiple paragraphs or worksheets.
        if prior.kind == room::RESTORE || prior.kind == room::REVIEW_BATCH { return true; }
        // Offsets are relative to the observed paragraph. Reject an outdated
        // write to the same paragraph before replay can target unrelated text.
        if (e.kind == room::SPLICE || e.kind == room::FORMAT) && (prior.kind == room::REPLACE ||
            ((prior.kind == room::SPLICE || prior.kind == room::FORMAT) && prior.row == e.row)) { return true; }
        if prior.kind == room::NOTES && e.kind == room::NOTES && prior.row == e.row { return true; }
        if h.surface == kgpui_theme::SURFACE_SPREADSHEET && prior.sheet == e.sheet {
            let rows,cols = room::extent(e.kind,e.delta);
            let height,width = room::extent(prior.kind,prior.delta);
            if prior.row < e.row + rows && prior.row + height > e.row &&
                prior.col < e.col + cols && prior.col + width > e.col { return true; }
        }
    }
    return false;
}

fn submit(h: Host&, change: room::Event, text: const u8[:], expected_output: const u8[:] = "", token: const u8[:] = "", draft: bool = false) -> const u8[:] {
    var e = change;
    if e.kind == room::REVIEW_BATCH && (expected_output.len != 64 || text.len <= 65 ||
            text[..64] != expected_output || text[64] != '\n') { return "invalid_document_operation"; }
    var line: u8[>..] = [];
    for prev, i in h.events {
        if e.id[..] == prev.id[..] && e.actor[..] == prev.actor[..] {
            if expected_output.len > 0 && e.rev != prev.rev-1 { return "operation_id_conflict"; }
            e.time = prev.time;
            e.rev = prev.rev;
            room::encode_event(e,text,line);
            if line[..] != h.log[h.offsets[i]..h.offsets[i+1]-1] { return "operation_id_conflict"; }
            return "";
        }
    }
    if (draft || expected_output.len > 0) && e.rev != h.events.len { return "revision_conflict"; }
    if conflicts(h,e) { return "revision_conflict"; }
    e.rev = h.events.len+1;
    e.time = time_ns() / 1000000;
    room::encode_event(e,text,line);
    line.push('\n');
    if e.rev > room::MAX_EVENTS || h.log.len + line.len > room::MAX_LOG { return "room_limit"; }
    var candidate: u8[>..] = [];
    candidate.append(h.log[..]);
    candidate.append(line[..]);
    if !validate(h,candidate[..],expected_output) { return "invalid_document_operation"; }
    var disk: u8[>..] = [];
    if !read_file(h.path[..],disk) || disk[..] != h.log[..] { return "journal_changed"; }
    if token.len > 0 || expected_output.len > 0 {
        // Replay may take time. Re-read the authenticated grant before append.
        if !refresh_members(h) { return "access_denied"; }
        var allowed = false;
        for m in h.members {
            if m.secret[..] == token && m.name[..] == change.actor[..] && (!draft || m.draft_seconds > 0) &&
                room::can_submit(m.role,e.kind,h.surface == kgpui_theme::SURFACE_PDF) { allowed = true; }
        }
        if !allowed { return "permission_denied"; }
        if expected_output.len > 0 && time_ns()/1000000 >= change.time { return "approval_expired"; }
    }
    if !write_file_atomic(h.path[..],candidate[..]) { return "journal_write_failed"; }
    h.log.append(line[..]);
    h.events.push(e);
    h.offsets.push(h.log.len);
    return "";
}

// Read a complete ACL on each request. A missing or malformed update
// denies access, including for clients that authenticated before the change.
fn refresh_members(h: Host&) -> bool {
    if h.member_path.len == 0 { return false; }
    if h.private_acl && !private_members(h.member_path[..]) { return false; }
    var next: room::Member[>..] = [];
    if !room::load_members(h.member_path[..],next,h.controlled) { return false; }
    for m,i in next {
        for old in h.members {
            if m.name[..] == old.name[..] && m.secret[..] == old.secret[..] { next[i].seen = old.seen; }
        }
    }
    for i in h.members.len { secure_zero(h.members[i].secret[..]); }
    h.members.clear();
    for m in next { h.members.push(m); }
    return true;
}

fn respond(h: Host&, packet: const u8[:], output: u8[>..]&, secure: bool = false) -> const u8[:] {
    if !refresh_members(h) { return "access_denied"; }
    let a = find(packet,"\n");
    if a < 16 { return "access_denied"; }
    var idx = -1;
    for m, i in h.members {
        if m.secret[..] == packet[..a] { idx = i; break; }
    }
    if idx < 0 { return "access_denied"; }
    if secure && !h.controlled && packet[a+1..] == "FETCH" {
        if h.source.len > room_transport::SOURCE_LIMIT { return "source_limit"; }
        format(output,"FILE ",h.document[..],"\n");
        output.append(h.source[..]);
        return "";
    }
    let b = a+1+find(packet[a+1..],"\n");
    if b <= a || packet[a+1..b] != h.document[..] { return "document_mismatch"; }
    let c = b+1+find(packet[b+1..],"\n");
    if c <= b || (c > b+1 && packet[b+1..c] != h.room_id[..]) { return "session_changed"; }
    var e = room::Event { .. };
    var text: u8[>..] = [];
    var message = c+1;
    var draft = false;
    if h.controlled {
        if !secure || !starts_with(packet[message..],"CONTROL1\n") { return "access_denied"; }
        message += 9;
        draft = starts_with(packet[message..],"DRAFT1\n");
        if draft {
            if h.members[idx].draft_seconds <= 0 { return "permission_denied"; }
            message += 7;
        }
    }
    var expected_output: u8[..64] = "";
    if starts_with(packet[message..],"REVIEW1\n") {
        message += 8;
        if packet.len-message < 65 || packet[message+64] != '\n' { return "invalid_request"; }
        expected_output.append(packet[message..message+64]);
        message += 65;
    }
    if !room::decode_event(packet[message..],e,text) || e.rev > h.events.len { return "invalid_request"; }
    let m = h.members[idx];
    if draft && (expected_output.len > 0 || e.actor[..] != m.name[..] ||
        (e.kind != room::SPLICE && e.kind != koffice_workspace::EDIT_TEXT &&
         e.kind != koffice_workspace::EDIT_NUMBER && e.kind != koffice_workspace::EDIT_FORMULA)) {
        return "permission_denied";
    }
    if expected_output.len > 0 && (e.kind == room::SYNC || e.actor[..] != m.name[..] || e.id.len != 64) {
        return "permission_denied";
    }
    if !room::can_submit(m.role,e.kind,h.surface == kgpui_theme::SURFACE_PDF) { return "permission_denied"; }
    if e.kind != room::SYNC {
        if c == b+1 { return "join_required"; }
        e.actor = m.name;
        let err = submit(h,e,text[..],expected_output[..],packet[..a],draft);
        if err.len > 0 { return err; }
        // The refreshed grant may have moved to another position.
        idx = -1;
        for entry, j in h.members {
            if entry.secret[..] == packet[..a] && entry.name[..] == e.actor[..] { idx = j; break; }
        }
        if idx < 0 { return "access_denied"; }
    }
    let now = clock_ns();
    h.members[idx].seen = now;
    var names: u8[>..] = [];
    for entry in h.members {
        if entry.seen == 0 || now-entry.seen > 10000000000 || names.len + entry.name.len + 2 > 1024 { continue; }
        if names.len > 0 { names.append(", "); }
        names.append(entry.name[..]);
    }
    format(output,"{\"revision\":",h.events.len,",\"role\":",h.members[idx].role,",\"room\":\"",h.room_id[..],"\",\"actor\":");
    json::format_string(output,m.name[..]);
    output.append(",\"sourceKey\":");
    json::format_string(output,h.source_key[..]);
    if h.controlled { format(output,",\"controlled\":true,\"draftSeconds\":",h.members[idx].draft_seconds); }
    output.append(",\"members\":");
    json::format_string(output,names[..]);
    output.append("}\n");
    output.append(h.log[h.offsets[e.rev]..]);
    return "";
}

// Hold an exclusive loopback binding for the journal lifetime. The OS
// releases it on process death, including a crash between write and reply.
// The socket carries no data. A port collision fails closed at startup.
fn claim_journal(journal: const u8[:]) -> i64 {
    var parent: u8[>..] = [];
    if !realpath(path::dir(journal),parent) { return -1; }
    let key = str(parent[..],"/",path::base(journal));
    let hash = crypto::sha256(key[..]);
    let n = (hash[0] as i64) * 256 + hash[1];
    return net::bind_udp("127.0.0.1",(16000 + n % 32000) as i32);
}

fn download(endpoint: const room_transport::Endpoint&, port: i32, dest: const u8[:]) -> bool {
    if endpoint.host.len == 0 || dest.len == 0 || file_exists(dest) { return false; }
    var token: u8[>..] = [];
    defer secure_zero(token[..]);
    if !env("KOFFICE_ROOM_TOKEN",token) || !room::valid_string(token[..],16,128) { return false; }
    token.append("\nFETCH");
    var bytes: u8[>..] = [];
    if !room_transport::exchange(endpoint,port,token[..],room_transport::SOURCE_LIMIT+128,bytes) ||
        !starts_with(bytes[..],"FILE ") { return false; }
    let pos = find(bytes[..],"\n");
    if pos <= 5 || pos > 110 { return false; }
    let raw = bytes[pos+1..];
    let surface = koffice_workspace::detect_surface_from_path(dest);
    let header = str(koffice_workspace::surface_name(surface),"-",collab::sha256_hex_bytes(raw)[..]);
    return header[..] == bytes[5..pos] && !file_exists(dest) && write_file_atomic(dest,raw);
}

fn handle_connection(fd: i64, h: Host&, id: const room_transport::Identity&, secure: bool) {
    defer net::close(fd);
    let timeout: i32 = if secure { 5000 } else { 1000 };
    let _ = net::set_timeout(fd,timeout,timeout);
    var ch = tls::Channel { .. };
    defer tls::reset(ch);
    var request: u8[>..] = [];
    defer secure_zero(request[..]);
    if secure {
        if !room_transport::handshake(fd,id,ch) || !room_transport::receive(fd,ch,room::MAX_INPUT,request) { return; }
    } else if !room::receive(fd,room::MAX_INPUT,request) { return; }
    var response: u8[>..] = [];
    let err = respond(h,request[..],response,secure);
    if err.len > 0 { response.clear(); format(response,"ERR ",err); }
    if secure { let _ = room_transport::send(fd,ch,response[..]); }
    else { let _ = room::send(fd,response[..]); }
}

fn serve(source: const u8[:], journal: const u8[:], members: const u8[:], port_file: const u8[:], port: i32,
         bind: const u8[:] = "127.0.0.1", tls_dir: const u8[:] = "", private_acl: bool = false, controlled: bool = false) -> bool {
    let secure = tls_dir.len > 0;
    if controlled && !secure { return false; }
    var ip: u8[4] = [0;4];
    if !tls::parse_ipv4_literal(bind,ip[..]) || (!secure && bind != "127.0.0.1") { return false; }
    var id = room_transport::Identity { .. };
    defer secure_zero(id.key[..]);
    if secure && !room_transport::load(id,tls_dir) { return false; }
    if journal.len == 0 || members.len == 0 || journal == source || journal == members || port_file == journal ||
        port_file == source || port_file == members || (port_file.len > 0 && file_exists(port_file)) { return false; }
    let claim = claim_journal(journal);
    if claim <= 0 {
        write_stderr("koffice: journal_busy\n");
        return false;
    }
    defer net::close(claim);
    var h = Host { private_acl: private_acl, controlled: controlled, .. };
    if !init(h,source,journal,members) { return false; }
    let listener = net::listen_tcp(bind,port);
    if listener <= 0 { return false; }
    defer net::close(listener);
    let bound = net::local_port(listener);
    if port_file.len > 0 && (stat_kind(port_file,false) != 0 || !write_file_atomic(port_file,str(bound)[..])) { return false; }
    print("{\"ok\":true,\"port\":",bound,",\"revision\":",h.events.len,"}");
    loop {
        let fd = net::accept(listener,1000);
        if fd < 0 { return false; }
        if fd == 0 { continue; }
        handle_connection(fd,h,id,secure);
    }
}
