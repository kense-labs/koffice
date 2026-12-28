// One host-owned runtime. IDs never repeat within its lifetime, including
// shutdown/initialize. No paths, network handles or application event loop.
namespace office;
import std;
import koffice_opc;
import koffice_docx;
import koffice_session;
import koffice_surface;
import json;
import .contract;

const OK: i64 = 0;
const INVALID_HANDLE: i64 = -1;
const INVALID_ARGUMENT: i64 = -2;
const INVALID_FILE: i64 = -3;
const READ_ONLY: i64 = -4;
const STALE: i64 = -5;
const DIRTY: i64 = -6;
const LIMIT: i64 = -7;
const REJECTED: i64 = -8;
const NO_HISTORY: i64 = -9;
const NO_EXPORT: i64 = -10;
const BUSY: i64 = -11;
const NEED_APPROVAL: i64 = -12;
const EXPIRED: i64 = -13;
const RENDER_FAILED: i64 = -14;
const COMMIT_UNKNOWN: i64 = -15;
const CANCELLED: i64 = -16;
const STORAGE_CONFLICT: i64 = -17;

const POOL_LIMIT: i64 = 134217728;
const HISTORY_LIMIT: i64 = 32;
const SESSION_LIMIT: i64 = 16;

struct DocumentSession {
    id: i64 = 0,
    kind: u8[..8] = "",
    revision: i64 = 0,
    cursor: i64 = 0,
    saved: i64 = 0,
    exported: i64 = -1,
    readonly: bool = false,
    access_epoch: i64 = 0,
    storage_version: u8[..256] = "",
    save_ticket: i64 = 0,
    save_revision: i64 = -1,
    save_cursor: i64 = 0,
    save_epoch: i64 = 0,
    save_exported: bool = false,
    save_failed: bool = false,
    proposal: i64 = 0,
    base: i64 = 0,
    expires: i64 = 0,
    approved: bool = false,
    actor: u8[..64] = "",
    submitter: u8[..64] = "",
    room_rev: i64 = -1,
    room_unconfirmed: i64 = 0,
    tenant: u8[..64] = "",
    document: u8[..128] = "",
    reviewer: u8[..64] = "",
    review_digest: u8[..64] = "",
}

struct Snapshot {
    id: i64,
    owner: i64,
    start: i64,
    size: i64,
    commands: i64,
    pending: bool,
    // A history record stores only the changed middle relative to the
    // adjacent version toward the cursor. The cursor is always contiguous.
    prefix: i64 = 0,
    suffix: i64 = 0,
}

struct OfficeEditor {
    id: i64,
    session: i64,
    width: i64 = 960,
    height: i64 = 640,
    attached: bool = false,
    viewer: bool = false,
    dark: bool = false,
    english: bool = false,
    compact: bool = false,
    row: i64 = 0,
    col: i64 = 0,
    page: i64 = 0,
    range_row: i64 = 0,
    range_col: i64 = 0,
    grid_columns: i64 = 0,
    grid_revision: i64 = -1,
}

struct OfficeTask {
    id: i64,
    owner: i64,
    base: i64,
    epoch: i64,
    worker: i64,
    channel_id: u64,
    mutation: bool,
    cancelled: bool = false,
    status: i64 = BUSY,
    offset: i64 = 0,
    size: i64 = 0,
}

struct Event {
    page_index: i64 = -1,
    page_count: i64 = 0,
    editor: i64 = 0,
    row: i64 = 0,
    col: i64 = 0,
    range_row: i64 = 0,
    range_col: i64 = 0,
    request: i64 = 0,
    status: i64 = 0,
    id: i64,
    revision: i64,
    dirty: bool,
    name: u8[..32] = "",
    proposal: i64 = 0,
    tenant: u8[..64] = "",
    document: u8[..128] = "",
    reviewer: u8[..64] = "",
    actor: u8[..64] = "",
    submitter: u8[..64] = "",
    review_digest: u8[..64] = "",
}

root struct OfficeRuntime {
    id: i64 = 0,
    sequence: i64 = 0,
    sessions: DocumentSession[>..] = [],
    editors: OfficeEditor[>..] = [],
    snapshots: Snapshot[>..] = [],
    pool: u8[>..] = [],
    pool_limit: i64 = POOL_LIMIT,
    events: Event[>..] = [],
    jobs: OfficeTask[>..] = [],
    results: u8[>..] = [],
    head: i64 = 0,
    dropped: i64 = 0,
    grid_owner: i64 = -1,
    grid_rows: koffice_surface::GridBand[>..] = [],
    grid_cols: koffice_surface::GridBand[>..] = [],
}

fn error_message(status: i64) -> const u8[:] {
    if status == OK { return "ok"; }
    if status == INVALID_HANDLE { return "invalid_handle"; }
    if status == INVALID_ARGUMENT { return "invalid_argument"; }
    if status == INVALID_FILE { return "invalid_file"; }
    if status == READ_ONLY { return "read_only"; }
    if status == STALE { return "stale_revision"; }
    if status == DIRTY { return "unsaved_changes"; }
    if status == LIMIT { return "resource_limit"; }
    if status == REJECTED { return "command_rejected"; }
    if status == NO_HISTORY { return "no_history"; }
    if status == NO_EXPORT { return "export_required"; }
    if status == BUSY { return "busy"; }
    if status == NEED_APPROVAL { return "approval_required"; }
    if status == EXPIRED { return "proposal_expired"; }
    if status == RENDER_FAILED { return "render_failed"; }
    if status == COMMIT_UNKNOWN { return "commit_unknown"; }
    if status == CANCELLED { return "task_cancelled"; }
    if status == STORAGE_CONFLICT { return "storage_conflict"; }
    return "unknown_error";
}

fn next_id(rt: OfficeRuntime&) -> i64 {
    rt.sequence += 1;
    return rt.sequence;
}

fn initialize(rt: OfficeRuntime&) -> i64 {
    if rt.id != 0 { return BUSY; }
    if rt.pool_limit < 1 || rt.pool_limit > POOL_LIMIT { return INVALID_ARGUMENT; }
    let id = next_id(rt);
    rt.id = id;
    return id;
}

fn shutdown(rt: OfficeRuntime&) -> i64 {
    if rt.id == 0 { return INVALID_HANDLE; }
    if rt.sessions.len > 0 || rt.editors.len > 0 || rt.jobs.len > 0 { return BUSY; }
    rt.id = 0;
    rt.grid_owner = -1;
    rt.grid_rows.clear();
    rt.grid_cols.clear();
    rt.events.clear();
    rt.head = 0;
    rt.dropped = 0;
    return OK;
}

fn locate(rt: const OfficeRuntime&, id: i64) -> i64 {
    for i in rt.sessions.len { if rt.sessions[i].id == id { return i; } }
    return INVALID_HANDLE;
}

fn revision(rt: const OfficeRuntime&, id: i64) -> i64 {
    let i = locate(rt,id);
    if i < 0 { return i; }
    return rt.sessions[i].revision;
}

fn is_dirty(s: DocumentSession) -> bool { return s.saved != s.cursor; }

fn emit(rt: OfficeRuntime&, s: DocumentSession, name: const u8[:], proposal: i64 = 0, request: i64 = 0, status: i64 = 0) {
    var e = Event { id: s.id, revision: s.revision, dirty: is_dirty(s), proposal: proposal, request: request, status: status, .. };
    e.name.append(name);
    if s.reviewer.len > 0 && proposal > 0 {
        e.tenant = s.tenant;
        e.document = s.document;
        e.reviewer = s.reviewer;
        e.actor = s.actor;
        e.submitter = s.submitter;
        e.review_digest = s.review_digest;
    }
    // A slow host gets an explicit gap notification and must resnapshot.
    if rt.events.len >= 1024 {
        if rt.head == 0 {
            rt.dropped += rt.events.len;
            rt.events.clear();
        } else {
            let unread = rt.events.len-rt.head;
            for i in unread { rt.events[i] = rt.events[i+rt.head]; }
            rt.events.resize(unread,e);
            rt.head = 0;
        }
    }
    rt.events.push(e);
}

fn peek_event(rt: const OfficeRuntime&) -> u8[>..] {
    if rt.dropped > 0 { return str("{\"type\":\"EventsDropped\",\"count\":",rt.dropped,"}"); }
    if rt.head >= rt.events.len { return []; }
    let e = rt.events[rt.head];
    var details: u8[>..] = [];
    if e.editor > 0 && e.page_index >= 0 {
        format(details,",\"editor\":",e.editor,",\"pageIndex\":",e.page_index,",\"pageCount\":",e.page_count);
    } else if e.editor > 0 {
        format(details,",\"editor\":",e.editor,",\"sheet\":0,\"row\":",e.row,",\"col\":",e.col,
            ",\"rangeRow\":",e.range_row,",\"rangeCol\":",e.range_col);
    }
    if e.request > 0 { format(details,",\"request\":",e.request,",\"status\":",e.status); }
    if e.reviewer.len > 0 {
        details.append(""","tenant":""");
        json::format_string(details,e.tenant[..]);
        details.append(""","document":""");
        json::format_string(details,e.document[..]);
        details.append(""","actor":""");
        json::format_string(details,e.actor[..]);
        details.append(",\"submitter\":");
        json::format_string(details,e.submitter[..]);
        details.append(""","reviewer":""");
        json::format_string(details,e.reviewer[..]);
        details.append(""","reviewDigest":""");
        json::format_string(details,e.review_digest[..]);
    }
    return str("{\"type\":\"",e.name[..],"\",\"session\":",e.id,",\"revision\":",e.revision,
        ",\"dirty\":",if e.dirty { "true" } else { "false" },",\"proposal\":",e.proposal,details[..],"}");
}

fn consume_event(rt: OfficeRuntime&) {
    if rt.dropped > 0 { rt.dropped = 0; return; }
    if rt.head < rt.events.len { rt.head += 1; }
    if rt.head == rt.events.len { rt.events.clear(); rt.head = 0; }
}

fn poll_event(rt: OfficeRuntime&) -> u8[>..] {
    let result = peek_event(rt);
    consume_event(rt);
    return result;
}

fn record_index(rt: const OfficeRuntime&, cursor: i64) -> i64 {
    for i in rt.snapshots.len { if rt.snapshots[i].id == cursor { return i; } }
    return -1;
}

fn content(rt: const OfficeRuntime&, s: DocumentSession) -> const u8[:] {
    let i = record_index(rt,s.cursor);
    if i < 0 { return ""; }
    let row = rt.snapshots[i];
    return rt.pool[row.start..row.start+row.size];
}

// Compact only after a commit is guaranteed. Move forward so overlapping
// ranges are safe, including interleaved records belonging to other sessions.
fn compact(rt: OfficeRuntime&) {
    var pos: i64 = 0;
    var count: i64 = 0;
    for i in rt.snapshots.len {
        var row = rt.snapshots[i];
        if row.owner == 0 { continue; }
        let n = row.size + row.commands;
        if row.start != pos {
            for j in n { rt.pool[pos+j] = rt.pool[row.start+j]; }
        }
        row.start = pos;
        pos += n;
        rt.snapshots[count] = row;
        count += 1;
    }
    rt.snapshots.resize(count, Snapshot { id: 0, owner: 0, start: 0, size: 0, commands: 0, pending: false, .. });
    rt.pool.resize(pos,0);
}

fn store(rt: OfficeRuntime&, owner: i64, data: const u8[:], commands: const u8[:]) -> i64 {
    let id = next_id(rt);
    rt.snapshots.push(Snapshot { id: id, owner: owner, start: rt.pool.len, size: data.len,
        commands: commands.len, pending: commands.len > 0, .. });
    rt.pool.append(data);
    rt.pool.append(commands);
    return id;
}

fn open_bytes(rt: OfficeRuntime&, kind: const u8[:], data: const u8[:], readonly: bool = false) -> i64 {
    return start_session(rt,kind,data,readonly,false);
}

fn start_session(rt: OfficeRuntime&, kind: const u8[:], data: const u8[:], readonly: bool, created: bool) -> i64 {
    if rt.id <= 0 { return INVALID_HANDLE; }
    if rt.sessions.len >= SESSION_LIMIT || data.len > rt.pool_limit - rt.pool.len { return LIMIT; }
    if kind.len > 8 || !session_engine::validate(kind,data) { return INVALID_FILE; }
    let id = next_id(rt);
    let cursor = store(rt,id,data,"");
    var s = DocumentSession { id: id, cursor: cursor, saved: if created { 0 } else { cursor }, readonly: readonly, .. };
    s.kind.append(kind);
    rt.sessions.push(s);
    emit(rt,s,if created { "Created" } else { "Opened" });
    return id;
}

fn create_document(rt: OfficeRuntime&, kind: const u8[:]) -> i64 {
    var data: u8[>..] = [];
    if kind == "md" { data.append("# KOffice\n"); }
    else if kind == "docx" { if !markup::create_blank_docx(data) { return INVALID_FILE; } }
    else if kind == "xlsx" { if !markup::create_blank_xlsx(data) { return INVALID_FILE; } }
    else if kind == "pptx" { if !markup::create_blank_pptx(data) { return INVALID_FILE; } }
    else if kind == "pdf" {
        var doc = writer::WriterDocument { .. };
        writer::doc_init(doc,"KOffice","KOffice");
        writer::add_paragraph(doc,"",24);
        if !writer::export_searchable_pdf(doc,data) { return INVALID_FILE; }
    } else { return INVALID_ARGUMENT; }
    return start_session(rt,kind,data[..],false,true);
}

fn snapshot(rt: const OfficeRuntime&, id: i64) -> u8[>..] {
    let i = locate(rt,id);
    if i < 0 { return []; }
    let s = rt.sessions[i];
    return str("{\"session\":",s.id,",\"kind\":\"",s.kind[..],"\",\"revision\":",s.revision,
        ",\"dirty\":",if is_dirty(s) { "true" } else { "false" },
        ",\"readOnly\":",if s.readonly { "true" } else { "false" },",\"proposal\":",s.proposal,"}");
}

fn inspect(rt: const OfficeRuntime&, id: i64) -> u8[>..] {
    let i = locate(rt,id);
    if i < 0 { return []; }
    let s = rt.sessions[i];
    return session_engine::inspect_json(s.kind[..],content(rt,s));
}

fn query(rt: const OfficeRuntime&, id: i64, term: const u8[:]) -> u8[>..] {
    let i = locate(rt,id);
    if i < 0 { return []; }
    let s = rt.sessions[i];
    return session_engine::query_json(s.kind[..],content(rt,s),term);
}

fn export_bytes(rt: OfficeRuntime&, id: i64, expected: i64, out: u8[>..]&) -> i64 {
    let i = locate(rt,id);
    if i < 0 { return i; }
    let s = rt.sessions[i];
    if expected != s.revision { return STALE; }
    out.clear();
    out.append(content(rt,s));
    rt.sessions[i].exported = expected;
    return OK;
}

fn acknowledge_save(rt: OfficeRuntime&, id: i64, expected: i64) -> i64 {
    let i = locate(rt,id);
    if i < 0 { return i; }
    var s = rt.sessions[i];
    if s.readonly { return READ_ONLY; }
    if expected != s.revision { return STALE; }
    if s.storage_version.len > 0 { return STORAGE_CONFLICT; }
    if expected != s.exported { return NO_EXPORT; }
    s.saved = s.cursor;
    s.save_revision = s.revision;
    s.save_epoch = s.access_epoch;
    s.save_failed = false;
    s.exported = -1;
    rt.sessions[i] = s;
    emit(rt,s,"Saved");
    return OK;
}

fn close(rt: OfficeRuntime&, id: i64, discard: bool = false) -> i64 {
    let i = locate(rt,id);
    if i < 0 { return i; }
    let s = rt.sessions[i];
    if s.save_ticket != 0 { return BUSY; }
    for task in rt.jobs { if task.owner == id { return BUSY; } }
    for e in rt.editors { if e.session == id { return BUSY; } }
    if s.room_unconfirmed != 0 && !discard { return COMMIT_UNKNOWN; }
    if is_dirty(s) && !discard { return DIRTY; }
    for j in rt.snapshots.len { if rt.snapshots[j].owner == id { rt.snapshots[j].owner = 0; } }
    compact(rt);
    rt.sessions[i] = rt.sessions[rt.sessions.len-1];
    rt.sessions.resize(rt.sessions.len-1,DocumentSession { .. });
    emit(rt,s,"Closed");
    return OK;
}
