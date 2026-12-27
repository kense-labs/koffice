// A local replica may receive state from a peer without gaining edit
// rights. Publication and host-authorized sessions have separate policies.
namespace collab;
import std;
import json;
import .crdt;
import .replica;

const MAX_MESSAGE: i64 = 67108864;
const MAX_VECTOR_BYTES: i64 = 1048576;

// The replica's actor authorizes the write. A transport origin names
// the original contributor and must not replace the authorizing actor.
struct SyncOrigin {
    kind: u8[..9] = "",
    actor_id: u8[..64] = "",
    op_id: u8[..64] = "",
}

fn format_origin(out: u8[>..]&, origin: const SyncOrigin&) {
    format(out,"{\"protocol\":\"",ycrdt::PROTOCOL_NAME,"\",\"kind\":\"",origin.kind[..],"\"");
    if origin.actor_id.len > 0 {
        out.append(",\"actorId\":");
        json::format_string(out,origin.actor_id[..]);
    }
    if origin.op_id.len > 0 {
        out.append(",\"operationId\":");
        json::format_string(out,origin.op_id[..]);
    }
    out.push('}');
}

struct SyncScope {
    artifact: const u8[:],
    kind: const u8[:],
    markdown_import: bool = false,
}

fn sync_identity(r: const ReplicaStore&, scope: SyncScope, actor: const u8[:], mode: const u8[:]) -> const u8[:] {
    // The original CLI accepts remote authors when importing Markdown
    // updates into an editable replica. Never grant that to an MCP call.
    let peer = scope.markdown_import && r.kind[..] == "markdown" && r.mode == MODE_EDIT && mode == "edit";
    if r.actor_id[..] != actor && !peer { return "office.collaboration.actor_mismatch"; }
    if r.mode != parse_mode(mode) { return "office.collaboration.mode_mismatch"; }
    if r.artifact_id[..] != scope.artifact { return "office.collaboration.artifact_mismatch"; }
    if r.kind[..] != scope.kind { return "office.collaboration.kind_mismatch"; }
    return "";
}

// Earlier stores bound the action and data but omitted the precondition.
// Match that historical key on retries only. New keys bind both inputs.
fn sync_digest(r: const ReplicaStore&, operation: const u8[:], action: const u8[:],
               payload: const u8[:], vector: const u8[:], origin: SyncOrigin = SyncOrigin { .. }) -> u8[>..] {
    var family = str("sync-",action,":",vector);
    if origin.kind.len > 0 {
        family.push(':');
        format_origin(family,origin);
        return request_digest(family[..],payload);
    }
    let prior = find_receipt(r,operation);
    if prior >= 0 && r.receipts[prior].digest[..] == request_digest(action,payload)[..] {
        return str(r.receipts[prior].digest[..]);
    }
    return request_digest(family[..],payload);
}

fn sync_conflict(code: const u8[:], scoped: bool) -> const u8[:] {
    if scoped && code == "office.collaboration.operation_id_conflict" {
        return "office.collaboration.operation_conflict";
    }
    return code;
}
