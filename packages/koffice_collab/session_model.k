namespace collab;
import std;
import json;
import text.unicode;
import .replica;
import .replica_binary;
import .crdt;
import .yjs_v1;

const SESSION_INPUT: const u8[:] = "office.collaboration.session_input_invalid";
const INVALID_MESSAGE: const u8[:] = "office.collaboration.transport_message_invalid";
const INVALID_PRESENCE: const u8[:] = "office.collaboration.presence_invalid";
const INVALID_AWARENESS: const u8[:] = "office.collaboration.presence_message_invalid";
const MAX_CLIENT: i64 = yjs::MAX_CLIENT_ID;
const MAX_AWARENESS: i64 = 262144;
const MAX_RECORD: i64 = ((MAX_MESSAGE + 2) / 3) * 4 + 65536;

fn session_members(node: json::Node?, allowed: const u8[:]) -> bool {
    guard node else { return false; }
    match node.val { Obj => {}, _ => { return false; }, }
    var seen: i64 = 0;
    json::each(node) { member =>
        var bit: i64 = 0;
        for key,i in split(allowed, ' ') {
            if key == member.key { bit = 1 << i; break; }
        }
        if bit == 0 || (seen & bit) != 0 { return false; }
        seen |= bit;
    }
    return true;
}

fn session_text(node: json::Node?, key: const u8[:]) -> const u8[:] {
    let value, _ = json::as_string(json::member(node,key));
    return value;
}

fn uint_field(item: json::Node?, key: const u8[:], fallback: i64) -> i64 {
    if !json::member(item,key) { return fallback; }
    let n = j_i64(json::member(item,key),-1);
    return if n < 0 || n > 4294967295 { -1 } else { n };
}

fn session_present(node: json::Node?, key: const u8[:]) -> bool {
    let value = json::member(node,key);
    guard value else { return false; }
    match value.val { Null => { return false; }, _ => { return true; }, }
}

fn session_identity(rep: const ReplicaStore&, node: json::Node?) -> bool {
    return session_text(node,"artifactId") == rep.artifact_id[..] &&
           session_text(node,"artifactKind") == rep.kind[..] && session_text(node,"namespace") == rep.ns[..];
}

fn session_header(rep: const ReplicaStore&, out: u8[>..]&) {
    format(out,"\"protocol\":\"",ycrdt::PROTOCOL_NAME,"\",\"version\":1,\"artifactId\":");
    json::format_string(out,rep.artifact_id[..]);
    out.append(",\"artifactKind\":"); json::format_string(out,rep.kind[..]);
    out.append(",\"namespace\":"); json::format_string(out,rep.ns[..]);
}

fn session_payload(encoded: const u8[:], maximum: i64, raw: u8[>..]&) -> const u8[:] {
    return decode_bounded_base64(encoded,maximum,raw,SESSION_INPUT);
}

fn parse_origin(node: json::Node?, out: SyncOrigin&) -> bool {
    if !session_members(node,"protocol kind actorId operationId") || session_text(node,"protocol") != ycrdt::PROTOCOL_NAME {
        return false;
    }
    let role = session_text(node,"kind");
    if role != "editor" && role != "system" && role != "agent" && role != "bootstrap" && role != "import" { return false; }
    let actor = session_text(node,"actorId");
    let operation = session_text(node,"operationId");
    if (json::member(node,"actorId") && !valid_identifier(actor)) ||
       (json::member(node,"operationId") && !valid_identifier(operation)) { return false; }
    out.kind.append(role);
    out.actor_id.append(actor);
    out.op_id.append(operation);
    return true;
}

fn session_envelope(rep: const ReplicaStore&, node: json::Node?, awareness: bool, raw: u8[>..]&,
                    source: SyncOrigin&) -> i64, const u8[:] {
    let keys = if awareness { "protocol version artifactId artifactKind namespace senderClientId payloadBase64" }
               else { "protocol version artifactId artifactKind namespace senderClientId payloadBase64 type origin" };
    if !session_members(node,keys) { return 0,SESSION_INPUT; }
    let sender = j_i64(json::member(node,"senderClientId"),-1);
    let version = j_i64(json::member(node,"version"),-1);
    let payload, ok = json::as_string(json::member(node,"payloadBase64"));
    if sender < 0 || version < 0 || !ok { return 0,SESSION_INPUT; }
    if sender == 0 || sender > MAX_CLIENT { return 0,"office.collaboration.client_id_invalid"; }
    if session_text(node,"protocol") != ycrdt::PROTOCOL_NAME || version != 1 {
        return 0,if awareness { INVALID_AWARENESS } else { INVALID_MESSAGE };
    }
    if !session_identity(rep,node) {
        return 0,if awareness { "office.collaboration.presence_identity_mismatch" }
                 else { "office.collaboration.transport_identity_mismatch" };
    }
    if awareness { return sender,session_payload(payload,MAX_AWARENESS,raw); }
    let kind = session_text(node,"type");
    if kind != "sync-step-1" && kind != "sync-step-2" && kind != "update" { return 0,SESSION_INPUT; }
    let origin = json::member(node,"origin");
    if origin {
        if kind != "update" { return 0,INVALID_MESSAGE; }
        if !parse_origin(origin,source) { return 0,"office.collaboration.origin_invalid"; }
    }
    return sender,session_payload(payload,if kind == "sync-step-1" { MAX_VECTOR_BYTES } else { MAX_MESSAGE },raw);
}
