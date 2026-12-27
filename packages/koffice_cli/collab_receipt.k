namespace office_cli;
import std;
import json;
import koffice_collab;

fn replica_conflict(report: const collab::MutationReport&) -> u8[>..] {
    var out = str("{");
    if report.index >= 0 {
        format(out,"\"indexUtf16\":",report.index,",\"deleteUtf16\":",report.deleted);
        if report.length >= 0 { format(out,",\"lengthUtf16\":",report.length); }
    } else if report.expected >= 0 {
        format(out,"\"expectedMatches\":",report.expected);
        if report.actual >= 0 { format(out,",\"actualMatches\":",report.actual); }
        if report.occurrence >= 0 { format(out,",\"occurrence\":",report.occurrence); }
        if report.expected < 1 || report.expected > collab::MAX_MATCHES {
            format(out,",\"maxExpectedMatches\":",collab::MAX_MATCHES);
        }
    } else if report.anchor >= 0 {
        format(out,"\"expectedIndexUtf16\":",report.anchor,",\"actualIndexUtf16\":",report.observed);
    }
    out.push('}');
    return out;
}

fn splice_caret(index: i64) -> u8[>..] {
    var out: u8[>..] = [];
    if index >= 0 { format(out,",\"caret\":{\"kind\":\"markdown\",\"indexUtf16\":",index,"}"); }
    return out;
}

// Existing read callers consume plain text. The projection form carries
// the native addresses needed for typed collaboration mutations.
fn replica_read_json(rep: const collab::ReplicaStore&, action: const u8[:], projection: bool,
                     mcp: bool, out: u8[>..]&) -> const u8[:] {
    if !projection {
        format(out,"{\"action\":\"",action,"\",\"kind\":\"",rep.kind[..],"\",\"sequence\":",rep.sequence,
            ",\"stateVectorBase64\":\"",rep.sv_b64[..],"\",\"content\":");
        json::format_string(out,rep.content[..]);
        format(out,",\"frameCaret\":{\"frameSeq\":",rep.caret.frame_seq,",\"anchorUtf16\":",rep.caret.anchor_utf16,
            ",\"headUtf16\":",rep.caret.head_utf16,"}}");
        return "";
    }
    var content: u8[>..] = [];
    var vector: u8[>..] = [];
    let issue = collab::project_content(rep,content,vector);
    if issue.len > 0 { return issue; }
    var encoded: u8[>..] = [];
    yjs::b64_encode(vector[..],encoded);
    out.append("{\"schema\":\"aster.office.collaboration.projection\",\"version\":4,\"artifactId\":");
    json::format_string(out,rep.artifact_id[..]);
    format(out,",\"artifactKind\":\"",rep.kind[..],"\",\"sequence\":",rep.sequence,
        ",\"stateVectorSha256\":\"",sha256_hex(vector[..])[..],"\",\"");
    out.append(if mcp { "stateVectorBase64" } else { "stateVector" });
    format(out,"\":\"",encoded[..],"\",\"content\":",content[..],"}");
    return "";
}

fn typed_receipt(rep: const collab::ReplicaStore&, operation: const u8[:], mutation: const u8[:],
                 report: const collab::MutationReport&, replay: bool, mcp: bool) -> u8[>..] {
    var raw: u8[>..] = [];
    yjs::b64_decode(rep.sv_b64[..],raw);
    var out = str("{\"action\":\"mutated\",\"operationId\":");
    json::format_string(out,operation);
    format(out,",\"duplicate\":",replay,",\"replayed\":",replay,",\"stateChanged\":",report.state_changed,",\"sequence\":");
    if report.state_changed { format(out,report.edit_sequence); } else { out.append("null"); }
    let recorded = collab::find_receipt(rep,operation);
    // A replay refers to the original delta even after later edits and
    // checkpoints. Pre-upgrade stores did not retain its digest.
    if recorded >= 0 && rep.receipts[recorded].update_hash.len == 64 {
        format(out,",\"updateSha256\":\"",rep.receipts[recorded].update_hash[..],"\"");
    }
    out.append(",\"checkpointed\":false");
    if rep.kind[..] == "markdown" {
        out.append(splice_caret(report.caret)[..]);
        format(out,",\"frameCaret\":{\"frameSeq\":",rep.caret.frame_seq,",\"anchorUtf16\":",rep.caret.anchor_utf16,
               ",\"headUtf16\":",rep.caret.head_utf16,"}");
    } else if report.cursor.len > 0 { format(out,",\"caret\":",report.cursor[..]); }
    if !mcp { format(out,",\"stateVector\":\"",rep.sv_b64[..],"\""); }
    format(out,",\"stateVectorBase64\":\"",rep.sv_b64[..],"\",\"stateVectorSha256\":\"",sha256_hex(raw[..])[..],
           "\",\"mutation\":",mutation,"}");
    return out;
}

fn inspection_reply(insp: const u8[:]) -> u8[>..] {
    // Older clients read .replica, while native callers read top-level fields.
    return str(insp[..insp.len-1],",\"action\":\"inspect\",\"replica\":",insp,"}");
}
