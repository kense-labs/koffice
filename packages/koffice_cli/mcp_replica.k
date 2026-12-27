namespace office_cli;
import std;
import json;
import koffice_collab;
import koffice_docx;
import .collab_receipt;

fn mcp_vector(rep: const collab::ReplicaStore&, args: json::Node?, guard_b64: u8[>..]&) -> const u8[:] {
    if !json::member(args,"ifStateVectorBase64") { return ""; }
    var raw: u8[>..] = [];
    let issue = collab::decode_vector_base64(office_dump::string(args,"ifStateVectorBase64"),raw);
    if issue.len > 0 { return issue; }
    var expected = yjs::StateVector { .. };
    let invalid = collab::decode_vector(raw[..],expected);
    if invalid.len > 0 { return invalid; }
    collab::guard_vector(rep,raw[..],expected,guard_b64);
    return "";
}

// KOffice stores one compacted Yjs snapshot, not per-event update bytes.
// A page therefore contains zero events or one reset, even at limit=1.
fn mcp_events(id: const u8[:], args: json::Node?, rep: const collab::ReplicaStore&) {
    let after = json_opt_i64(json::member(args,"afterSequence"),rep.sequence);
    let limit = json_opt_i64(json::member(args,"limit"),64);
    let include = office_dump::flag(args,"includeUpdates");
    if limit < 1 || limit > 256 { mcp_error(id,"office.collaboration.event_limit_invalid"); return; }
    if after > rep.sequence { mcp_error(id,"office.collaboration.sequence_ahead"); return; }
    var sv: u8[>..] = [];
    var raw: u8[>..] = [];
    if !yjs::b64_decode(rep.sv_b64[..],sv) || !yjs::b64_decode(rep.last_update_b64[..],raw) {
        mcp_error(id,"office.collaboration.invalid_store");
        return;
    }
    let count = if after < rep.sequence { 1 } else { 0 };
    var out = str("{\"action\":\"events\",\"count\":",count,",\"latestSequence\":",rep.sequence,
                  ",\"startingSequence\":",after,",\"cursorSequence\":",rep.sequence,",\"checkpointSequence\":",rep.sequence,
                  ",\"currentSequence\":",rep.sequence,",\"hasMore\":false,\"eventCount\":",count,",\"includeUpdates\":",include,
                  ",\"stateVectorBase64\":\"",rep.sv_b64[..],"\",\"stateVectorSha256\":\"",sha256_hex(sv[..])[..],"\",\"updates\":[],\"reset\":");
    if count == 0 { out.append("null"); }
    else {
        format(out,"{\"reason\":\"history-compacted\",\"sequence\":",rep.sequence,",\"cursorSequence\":",rep.sequence,
               ",\"updateBytes\":",raw.len,",\"updateSha256\":\"",sha256_hex(raw[..])[..],"\"");
        if include { office_dump::field(out,"updateBase64",rep.last_update_b64[..]); }
        out.push('}');
    }
    out.push('}');
    mcp_reply_tool(id,false,out[..]);
}

fn mcp_replica_receipt(id: const u8[:], rep: const collab::ReplicaStore&, action: const u8[:],
                       operation: const u8[:], replay: bool, caret: i64 = -1) {
    var sv: u8[>..] = [];
    yjs::b64_decode(rep.sv_b64[..],sv);
    var out = str("{\"action\":\"",action,"\",\"operationId\":");
    json::format_string(out,operation);
    format(out,splice_caret(caret)[..],",\"replayed\":",replay,",\"duplicate\":",replay,",\"live\":",rep.live,",\"sequence\":",rep.sequence,
           ",\"stateVectorBase64\":\"",rep.sv_b64[..],"\",\"stateVectorSha256\":\"",sha256_hex(sv[..])[..],"\"}");
    mcp_reply_tool(id,false,out[..]);
}
