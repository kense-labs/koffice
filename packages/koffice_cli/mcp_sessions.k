namespace office_cli;
import std;
import os;
import json;
import koffice_opc;

fn mcp_session_id(value: const u8[:]) -> bool {
    if value.len == 0 || value.len > 128 { return false; }
    for c in value {
        if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
           c == '-' || c == '_' { continue; }
        return false;
    }
    return true;
}

fn session_failure(id: const u8[:], code: const u8[:], message: const u8[:],
                   details: const u8[:] = "{}", cause: const u8[:] = "", suggestion: const u8[:] = "") {
    var payload = str("{\"code\":\"",code,"\",\"message\":");
    json::format_string(payload,message);
    if cause.len > 0 { format(payload,",\"causeCode\":\"",cause,"\""); }
    if suggestion.len > 0 {
        payload.append(",\"suggestion\":");
        json::format_string(payload,suggestion);
    }
    format(payload,",\"details\":",details,"}");
    mcp_reply_tool(id,true,payload[..]);
}

fn document_session(id: const u8[:], slots: const SessionSlot[:], sid: const u8[:], mutable: bool = false) -> i64 {
    let index = find_session(slots,sid);
    if index < 0 {
        session_failure(id,"use.office.session_not_found","Session is not open","{}","use.office.session_missing");
        return -1;
    }
    if mutable && slots[index].read_only {
        session_failure(id,"use.office.session_immutable","Session is read-only","{}","use.office.read_only");
        return -1;
    }
    return index;
}

fn revision_matches(id: const u8[:], slot: const SessionSlot&) -> bool {
    var bytes: u8[>..] = [];
    let ok = read_input(slot.path[..],opc::MAX_FILE,bytes).len == 0;
    var current: u8[>..] = [];
    if ok {
        let digest = sha256_hex(bytes[..]);
        if bytes.len == slot.archive_bytes && digest[..] == slot.archive_sha[..] { return true; }
        format(current,"current revision is ",bytes.len," bytes with SHA-256 ",digest[..]);
    } else { current.append("The file is missing, unreadable or exceeds the package limit"); }
    var details = str("{\"expectedBytes\":",slot.archive_bytes,",\"expectedSha256\":\"",slot.archive_sha[..],"\",\"current\":");
    json::format_string(details,current[..]);
    details.push('}');
    session_failure(id,"use.office.revision_mismatch","Source file changed after opening",details[..],
                    "use.office.save_conflict","Reopen the newer revision or save the edits to another file.");
    return false;
}

// Drop only the old archive for the edited or closed session. Otherwise the
// pool grows by a complete package on every save and never shrinks on close.
fn release_session_bytes(slots: SessionSlot[64]&, index: i64, pool: u8[>..]&) {
    let offset = slots[index].bytes_off;
    let size = slots[index].bytes_len;
    for i in offset+size..pool.len { pool[i-size] = pool[i]; }
    pool.resize(pool.len-size,0);
    for i in slots.len {
        if slots[i].active && slots[i].bytes_off > offset { slots[i].bytes_off -= size; }
    }
    slots[index].bytes_off = 0;
    slots[index].bytes_len = 0;
}
