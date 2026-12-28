// The trusted host performs compare-and-swap in its storage provider.
// A binding is immutable until close. There is one in-flight save per document.
namespace office;
import std;
import text.unicode;
import .runtime;

fn valid_version(version: const u8[:]) -> bool {
    return version.len > 0 && version.len <= 256 && !contains(version,0) && unicode::valid_utf8(version);
}

fn storage_bind(rt: OfficeRuntime&, id: i64, version: const u8[:]) -> i64 {
    let i = locate(rt,id);
    if i < 0 { return i; }
    if !valid_version(version) { return INVALID_ARGUMENT; }
    let s = rt.sessions[i];
    if s.room_rev >= 0 { return REJECTED; }
    if s.storage_version.len > 0 {
        return if s.storage_version[..] == version { OK } else { STORAGE_CONFLICT };
    }
    rt.sessions[i].storage_version.append(version);
    rt.sessions[i].save_revision = -1;
    rt.sessions[i].exported = -1;
    return OK;
}

fn storage_begin(rt: OfficeRuntime&, id: i64, expected: i64, version: const u8[:]) -> i64 {
    let i = locate(rt,id);
    if i < 0 { return i; }
    var s = rt.sessions[i];
    if s.readonly || s.room_rev >= 0 { return READ_ONLY; }
    if expected != s.revision { return STALE; }
    if !valid_version(version) || s.storage_version[..] != version { return STORAGE_CONFLICT; }
    if s.save_ticket != 0 { return BUSY; }
    s.save_ticket = next_id(rt);
    s.save_revision = expected;
    s.save_cursor = s.cursor;
    s.save_epoch = s.access_epoch;
    s.save_exported = false;
    rt.sessions[i] = s;
    emit(rt,s,"SaveStarted",0,s.save_ticket);
    return s.save_ticket;
}

fn storage_check(rt: const OfficeRuntime&, id: i64, ticket: i64) -> i64 {
    let i = locate(rt,id);
    if i < 0 { return i; }
    let s = rt.sessions[i];
    if ticket <= 0 || s.save_ticket != ticket || s.save_revision != s.revision ||
       s.save_epoch != s.access_epoch { return STALE; }
    if s.readonly { return READ_ONLY; }
    return i;
}

fn storage_export(rt: OfficeRuntime&, id: i64, ticket: i64, out: u8[>..]&) -> i64 {
    let i = storage_check(rt,id,ticket);
    if i < 0 { return i; }
    out.clear();
    out.append(content(rt,rt.sessions[i]));
    rt.sessions[i].save_exported = true;
    return OK;
}

// A late receipt advances the external version but never acknowledges newer
// edits. A stale cursor cannot be reused, even after a history branch.
fn storage_finish(rt: OfficeRuntime&, id: i64, ticket: i64, status: i64, version: const u8[:] = "") -> i64 {
    let i = locate(rt,id);
    if i < 0 { return i; }
    var s = rt.sessions[i];
    if ticket <= 0 || s.save_ticket != ticket { return STALE; }
    if status == OK {
        if !s.save_exported { return NO_EXPORT; }
        if !valid_version(version) { return INVALID_ARGUMENT; }
        s.storage_version.clear();
        s.storage_version.append(version);
        s.saved = s.save_cursor;
        s.exported = -1;
    } else if (status != STORAGE_CONFLICT && status != CANCELLED && status != REJECTED) || version.len != 0 {
        return INVALID_ARGUMENT;
    }
    let late = s.revision != s.save_revision || s.access_epoch != s.save_epoch;
    s.save_failed = status != OK;
    s.save_ticket = 0;
    s.save_exported = false;
    rt.sessions[i] = s;
    let event = if status == OK { if late { "SaveSuperseded" } else { "Saved" } }
        else if status == STORAGE_CONFLICT { "SaveConflict" } else { "SaveAborted" };
    emit(rt,s,event,0,ticket,status);
    return status;
}
