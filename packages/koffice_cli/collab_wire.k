// Local y-sync frames are either emitted inline or written to a fresh output.
namespace office_cli;
import std;
import os;
import json;
import koffice_collab;

fn write_sync_output(output: const u8[:], bytes: const u8[:]) -> const u8[:] {
    if output.len == 0 { return ""; }
    let _,exists = os::lstat(output);
    if exists { return "office.collaboration.output_exists"; }
    if !write_file_atomic(output,bytes) { return "office.collaboration.output_failed"; }
    return "";
}

fn sync_output_fields(out: u8[>..]&, name: const u8[:], output: const u8[:], bytes: const u8[:]) {
    out.append(",\"output\":");
    if output.len == 0 { out.append("null"); } else { json::format_string(out,output); }
    format(out,",\"",name,"Base64\":");
    if output.len > 0 || bytes.len == 0 { out.append("null"); }
    else {
        var encoded: u8[>..] = [];
        yjs::b64_encode(bytes,encoded);
        json::format_string(out,encoded[..]);
    }
    format(out,",\"",name,"Bytes\":",bytes.len,",\"",name,"Sha256\":");
    if bytes.len == 0 { out.append("null"); }
    else { json::format_string(out,sha256_hex(bytes)[..]); }
}

fn sync_vector(out: u8[>..]&, r: const collab::ReplicaStore&) {
    var vector: u8[>..] = [];
    yjs::b64_decode(r.sv_b64[..],vector);
    format(out,",\"stateVectorBase64\":\"",r.sv_b64[..],"\",\"stateVector\":\"",r.sv_b64[..],
           "\",\"stateVectorSha256\":\"",sha256_hex(vector[..])[..],"\"");
}

fn binary_receipt(r: const collab::ReplicaStore&, operation: const u8[:], replay: bool, out: u8[>..]&) {
    let record = r.receipts[collab::find_receipt(r,operation)];
    out.append("{\"action\":\"applied\",\"operationId\":");
    json::format_string(out,operation);
    format(out,",\"duplicate\":",replay,",\"replayed\":",replay,",\"live\":",r.live,",\"sequence\":");
    if record.sequence == 0 { out.append("null"); } else { format(out,record.sequence); }
    // Older stores did not retain the update hash or distinguish no-ops.
    if record.update_hash.len > 0 {
        format(out,",\"stateChanged\":",record.sequence > 0,",\"updateSha256\":\"",record.update_hash[..],"\"");
    }
    out.append(",\"checkpointed\":false");
    sync_vector(out,r);
    out.push('}');
}

fn checkpoint_receipt(r: const collab::ReplicaStore&, leave: bool, operation: const u8[:],
                      replay: bool, out: u8[>..]&) {
    // A retry refers to its original operation but reports the current replica vector.
    let record = r.receipts[collab::find_receipt(r,operation)];
    out.append("{\"action\":");
    json::format_string(out,if leave { "leave" } else { "checkpoint" });
    out.append(",\"operationId\":");
    json::format_string(out,operation);
    format(out,",\"duplicate\":",replay,",\"replayed\":",replay,",\"live\":",r.live,",\"sequence\":",record.sequence);
    sync_vector(out,r);
    out.push('}');
}
