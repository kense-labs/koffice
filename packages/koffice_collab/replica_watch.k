// A snapshot stays independently readable. The optional suffix carries
// only original Yjs bytes, never deltas inferred from the snapshot.
namespace collab;
import std;
import hex;
import json;
import .replica;
import .replica_binary;
import .session_model;
import .replica_payload;
import .yjs_v1;

const WATCH_UPDATE_LIMIT: i64 = 256;
const WATCH_BYTE_LIMIT: i64 = 8388608;

struct WatchUpdate {
    receipt: i64 = 0,
    end: i64 = 0,
    before: u8[..64] = "",
    after: u8[..64] = "",
    payload: u8[..64] = "",
    origin: SyncOrigin = SyncOrigin { .. },
}

fn watch_checkpoint(r: const ReplicaStore&) -> i64 {
    return r.sequence - r.watch_updates.len;
}

fn watch_delta(r: const ReplicaStore&, i: i64) -> const u8[:] {
    let start = if i == 0 { 0 } else { r.watch_updates[i-1].end };
    return r.watch_bytes[start..r.watch_updates[i].end];
}

fn watch_vector_hash(r: const ReplicaStore&) -> u8[>..] {
    var raw: u8[>..] = [];
    if !yjs::b64_decode(r.sv_b64[..],raw) { return []; }
    return sha256_hex_bytes(raw[..]);
}

fn prepare_watch_update(r: const ReplicaStore&, actor: const u8[:], operation: const u8[:],
                        guard_sv: const u8[:], mutation: json::Node?, update_hash: const u8[:],
                        size: i64, origin: SyncOrigin = SyncOrigin { .. }) -> WatchUpdate {
    var entry = WatchUpdate { receipt: r.receipts.len, origin:origin, .. };
    // A first edit creates the document root. Legacy imports can also
    // name a peer whose actor kind is not known to the local replica.
    if r.last_update_b64[..] == "AAA=" || actor != r.actor_id[..] || size > WATCH_BYTE_LIMIT {
        return entry;
    }
    entry.before.append(watch_vector_hash(r)[..]);
    entry.payload.append(watch_payload_hash(r,operation,guard_sv,mutation,update_hash,origin)[..]);
    return entry;
}

fn clear_watch_updates(r: ReplicaStore&) {
    r.watch_updates.clear();
    r.watch_bytes.clear();
}

fn record_watch_update(r: ReplicaStore&, change: WatchUpdate, delta: const u8[:]) {
    if change.before.len != 64 || change.payload.len != 64 || delta.len == 0 || delta.len > WATCH_BYTE_LIMIT {
        clear_watch_updates(r);
        return;
    }
    var entry = change;
    entry.after.append(watch_vector_hash(r)[..]);
    if entry.after.len != 64 {
        clear_watch_updates(r);
        return;
    }
    if r.watch_updates.len >= WATCH_UPDATE_LIMIT || r.watch_bytes.len + delta.len > WATCH_BYTE_LIMIT {
        clear_watch_updates(r);
    }
    r.watch_bytes.append(delta);
    entry.end = r.watch_bytes.len;
    r.watch_updates.push(entry);
}

fn append_watch_updates(r: const ReplicaStore&, out: u8[>..]&) {
    if r.watch_updates.len == 0 { return; }
    out.append(",\"watchUpdates\":[");
    var encoded: u8[>..] = [];
    for entry,i in r.watch_updates {
        if i > 0 { out.push(','); }
        yjs::b64_encode(watch_delta(r,i),encoded);
        format(out,"{\"receiptIndex\":",entry.receipt,",\"payloadSha256\":\"",entry.payload[..],
            "\",\"beforeStateVectorSha256\":\"",entry.before[..],"\",\"afterStateVectorSha256\":\"",entry.after[..],
            "\",\"updateBase64\":\"",encoded[..],"\"");
        if entry.origin.kind.len > 0 {
            out.append(",\"origin\":");
            format_origin(out,entry.origin);
        }
        out.push('}');
    }
    out.push(']');
}

fn read_watch_updates(r: ReplicaStore&, updates: json::Node?) -> bool {
    guard updates else { return true; }
    var count = 0;
    match updates.val {
        Arr arr => { count = arr.count; },
        _ => { return false; },
    }
    if count < 1 || count > WATCH_UPDATE_LIMIT || count > r.sequence { return false; }
    json::each(updates) { item =>
        let index = j_i64(json::member(item,"receiptIndex"),-1);
        if index < 0 || index >= r.receipts.len { return false; }
        let rec = r.receipts[index];
        let i = r.watch_updates.len;
        if rec.sequence != r.sequence-count+i+1 || rec.actor_id[..] != r.actor_id[..] ||
           rec.update_hash.len != 64 || rec.digest.len != 64 { return false; }
        let before,_ = json::as_string(json::member(item,"beforeStateVectorSha256"));
        let after,_ = json::as_string(json::member(item,"afterStateVectorSha256"));
        let payload,_ = json::as_string(json::member(item,"payloadSha256"));
        var hash: u8[>..] = [];
        if before.len != 64 || after.len != 64 || payload.len != 64 || !hex::decode(hash,before) ||
           !hex::decode(hash,after) || !hex::decode(hash,payload) { return false; }
        if i > 0 && (index <= r.watch_updates[i-1].receipt || before != r.watch_updates[i-1].after[..]) { return false; }
        let encoded,_ = json::as_string(json::member(item,"updateBase64"));
        var raw: u8[>..] = [];
        if decode_bounded_base64(encoded,WATCH_BYTE_LIMIT-r.watch_bytes.len,raw,"invalid").len > 0 ||
           raw.len == 0 || sha256_hex_bytes(raw[..])[..] != rec.update_hash[..] { return false; }
        r.watch_bytes.append(raw[..]);
        var entry = WatchUpdate { receipt: index, end: r.watch_bytes.len, .. };
        entry.before.append(before);
        entry.after.append(after);
        entry.payload.append(payload);
        let origin = json::member(item,"origin");
        if origin && (rec.action[..] != "applied" || !parse_origin(origin,entry.origin)) { return false; }
        r.watch_updates.push(entry);
    }
    return r.watch_updates.len == count && r.watch_updates[count-1].after[..] == watch_vector_hash(r)[..];
}
