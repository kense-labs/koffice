namespace office_cli;
import .mcp_schema;
import .mcp_replica;
import .mcp_documents;
import .mcp_sessions;
import .batch_compat;
struct SessionSlot {
    active: bool = false,
    id: u8[..128] = "",
    path: u8[..1024] = "",
    read_only: bool = false,
    dirty: bool = false,
    legacy_text: bool = false,
    kind: i64 = 0,
    bytes_off: i64 = 0,
    bytes_len: i64 = 0,
    archive_bytes: i64 = 0,
    archive_sha: u8[..64] = "",
    content_sha: u8[..64] = "",
}

fn json_opt_i64(node: json::Node?, fallback: i64) -> i64 {
    guard node else { return fallback; }
    match node.val {
        Int v => { return v.v; },
        _ => { return fallback; },
    }
}

fn mcp_reply_tool(id_str: const u8[:], is_error: bool, payload: const u8[:]) {
    var esc: u8[>..] = [];
    json::format_string(esc, payload);
    print("{\"jsonrpc\":\"2.0\",\"id\":", id_str,
        ",\"result\":{\"content\":[{\"type\":\"text\",\"text\":", esc[..], "}],\"structuredContent\":", payload, ",\"isError\":", is_error, "}}");
}

fn find_session(slots: const SessionSlot[:], sid: const u8[:]) -> i64 {
    for i in slots.len {
        if slots[i].active && slots[i].id[..] == sid { return i; }
    }
    return -1;
}

fn session_json(slot: const SessionSlot&) -> u8[>..] {
    var ij: u8[>..] = []; json::format_string(ij, slot.id[..]);
    var pj: u8[>..] = []; json::format_string(pj, slot.path[..]);
    return str("{\"session\":", ij[..], ",\"path\":", pj[..], ",\"kind\":\"", opc::kind_name(slot.kind),
        "\",\"readOnly\":", slot.read_only, ",\"dirty\":", slot.dirty,
        ",\"revision\":{\"archiveBytes\":",slot.archive_bytes,",\"sha256\":\"",slot.archive_sha[..],
        "\"},\"contentSha256\":\"",slot.content_sha[..],"\"}");
}

fn mcp_error(id: const u8[:], code: const u8[:]) {
    mcp_reply_tool(id,true,str("{\"code\":\"",code,"\"}")[..]);
}

fn mcp_parameters(id: const u8[:], name: const u8[:], code: const u8[:] = "") {
    var message: u8[>..] = [];
    json::format_string(message,str("Invalid arguments for ",name,". Check required fields, types and allowed values in tools/list.")[..]);
    var data: u8[>..] = [];
    if code.len > 0 { format(data,",\"data\":{\"code\":\"",code,"\"}"); }
    print("{\"jsonrpc\":\"2.0\",\"id\":",id,",\"error\":{\"code\":-32602,\"message\":",message[..],data[..],"}}");
}
