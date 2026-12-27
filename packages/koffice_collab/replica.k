// Durable Append-Only Collaboration Replica Store, Typed Mutations,
// Idempotent Operation Receipts, Optimistic Drift Guard, Agent Proposals,
// and Single-Frame FrameCaret Return.
namespace collab;
import std;
import os;
import json;
import crypto;
import hex;
import text.unicode;
import koffice_policy;
import koffice_grapheme;
import .yjs_v1;
import .crdt;
import .update_v1;
import .replica_binary;
import .replica_watch;

const ARTIFACT_KINDS: const u8[:] = "document markdown spreadsheet presentation pdf";
const ACCESS_MODES: const u8[:] = "view comment suggest edit";
const MODE_VIEW: i64 = 0;
const MODE_COMMENT: i64 = 1;
const MODE_SUGGEST: i64 = 2;
const MODE_EDIT: i64 = 3;

struct FrameCaret {
    frame_seq: i64 = 0,
    anchor_utf16: i64 = 0,
    head_utf16: i64 = 0,
    paragraph_id: u8[..64] = "",
}

struct ReceiptEntry {
    op_id: u8[..64] = "",
    actor_id: u8[..64] = "",
    digest: u8[..64] = "",
    update_hash: u8[..64] = "",
    sequence: i64 = 0,
    action: u8[..32] = "",
}

struct ProposalItem {
    id: u8[..64] = "",
    author: u8[..64] = "",
    kind: u8[..32] = "",   // suggestion / redaction / page-rotation / comment
    text: u8[..256] = "",
    status: i64 = 0,       // 0=pending, 1=accepted, 2=rejected
}

struct CollabEvent {
    sequence: i64 = 0,
    actor_id: u8[..64] = "",
    op_id: u8[..64] = "",
    kind: u8[..32] = "",
    summary: u8[..128] = "",
}

root struct ReplicaStore {
    artifact_id: u8[..128] = "",
    kind: u8[..32] = "markdown",
    ns: u8[..64] = "aster.office",
    actor_kind: u8[..6] = "agent",
    actor_id: u8[..64] = "",
    client_id: i64 = 1,
    mode: i64 = MODE_EDIT,
    sequence: i64 = 0,
    live: bool = true,
    content: u8[>..] = [],
    sv_b64: u8[>..] = [],
    last_update_b64: u8[>..] = [],
    caret: FrameCaret = FrameCaret { .. },
    receipts: ReceiptEntry[>..] = [],
    proposals: ProposalItem[>..] = [],
    events: CollabEvent[>..] = [],
    watch_updates: WatchUpdate[>..] = [],
    watch_bytes: u8[>..] = [],
}

// Browser record identifiers use ECMAScript whitespace and UTF-16 lengths.
fn record_space(cp: i64) -> bool {
    return (cp >= 9 && cp <= 13) || cp == 32 || cp == 160 || cp == 0x1680 ||
        (cp >= 0x2000 && cp <= 0x200a) || cp == 0x2028 || cp == 0x2029 ||
        cp == 0x202f || cp == 0x205f || cp == 0x3000 || cp == 0xfeff;
}

fn record_identifier(id: const u8[:], maximum: i64) -> bool {
    if id.len == 0 || id.len > maximum*3 { return false; }
    var units = 0;
    var last = 0;
    each_utf8(id) { cp =>
        if units == 0 && record_space(cp) { return false; }
        units += if cp >= 0x10000 { 2 } else { 1 };
        last = cp;
    }
    return units <= maximum && !record_space(last);
}

fn parse_mode(s: const u8[:]) -> i64 {
    if s == "view" { return MODE_VIEW; }
    if s == "comment" { return MODE_COMMENT; }
    if s == "suggest" { return MODE_SUGGEST; }
    if s == "edit" { return MODE_EDIT; }
    return -1;
}

fn mode_name(m: i64) -> const u8[:] {
    if m == MODE_VIEW { return "view"; }
    if m == MODE_COMMENT { return "comment"; }
    if m == MODE_SUGGEST { return "suggest"; }
    if m == MODE_EDIT { return "edit"; }
    return "";
}

fn sha256_hex_bytes(data: const u8[:]) -> u8[>..] {
    var st = crypto::sha256_init();
    crypto::sha256_update(st, data);
    let dig = crypto::sha256_final(st);
    var out: u8[>..] = [];
    hex::encode(out, dig[..]);
    return out;
}

fn find_receipt(r: const ReplicaStore&, op_id: const u8[:]) -> i64 {
    for i in r.receipts.len {
        if r.receipts[i].op_id[..] == op_id { return i; }
    }
    return -1;
}

fn valid_identifier(value: const u8[:]) -> bool {
    if value.len < 1 || value.len > 64 || !unicode::valid_utf8(value) { return false; }
    for b in value { if b < 32 || b == 127 { return false; } }
    return trim(value).len > 0;
}

// The caller may narrow the persisted permission, never widen it. A replay
// still requires authorization but need not satisfy an obsolete state vector.
fn validate_operation(r: const ReplicaStore&, actor: const u8[:], op_id: const u8[:],
        requested: const u8[:], required: i64, digest: const u8[:], guard_sv: const u8[:]) -> bool, bool, const u8[:] {
    let mode = parse_mode(requested);
    if mode < 0 || r.mode < MODE_VIEW || r.mode > MODE_EDIT { return false, false, "office.collaboration.invalid_mode"; }
    if !policy::collab_mode_allows_op(min(r.mode,mode),required) {
        return false, false, "office.collaboration.permission_denied";
    }
    if !valid_identifier(actor) || !valid_identifier(op_id) { return false, false, "office.collaboration.invalid_identity"; }
    let prior = find_receipt(r,op_id);
    if prior >= 0 {
        let rec = r.receipts[prior];
        // Legacy receipts have no proof of payload equality.
        if rec.actor_id[..] != actor || rec.digest.len != 64 || rec.digest[..] != digest {
            return false, false, "office.collaboration.operation_id_conflict";
        }
        return true, true, "";
    }
    if !policy::collab_drift_guard_ok(guard_sv.len > 0,guard_sv == r.sv_b64[..]) {
        return false, false, "office.collaboration.state_vector_drift";
    }
    return true, false, "";
}

fn request_digest(family: const u8[:], payload: const u8[:]) -> u8[>..] {
    var st = crypto::sha256_init();
    crypto::sha256_update(st,family);
    crypto::sha256_update(st,"\n");
    crypto::sha256_update(st,payload);
    let dig = crypto::sha256_final(st);
    var out: u8[>..] = [];
    hex::encode(out,dig[..]);
    return out;
}

fn record_receipt_and_event(r: ReplicaStore&, actor: const u8[:], op_id: const u8[:], action: const u8[:],
        summary: const u8[:], digest: const u8[:], changed: bool = true, update_hash: const u8[:] = "",
        watch: WatchUpdate = WatchUpdate { .. }, delta: const u8[:] = "") {
    if changed { r.sequence++; }
    var rec = ReceiptEntry { sequence:if changed { r.sequence } else { 0 }, .. };
    rec.op_id.append(op_id);
    rec.actor_id.append(actor);
    rec.digest.append(digest);
    rec.update_hash.append(update_hash);
    rec.action.append(action[..min(action.len, 32)]);
    r.receipts.push(rec);
    if !changed { return; }

    var ev = CollabEvent { sequence: r.sequence, .. };
    ev.actor_id.append(actor[..min(actor.len, 64)]);
    ev.op_id.append(op_id[..min(op_id.len, 64)]);
    ev.kind.append(action[..min(action.len, 32)]);
    var end = min(summary.len,128);
    while end < summary.len && end > 0 && (summary[end] & 192) == 128 { end--; }
    ev.summary.append(summary[..end]);
    r.events.push(ev);
    record_watch_update(r,watch,delta);
}

fn checkpoint(r: ReplicaStore&, actor: const u8[:], op_id: const u8[:], mode: const u8[:],
        leave: bool, guard_sv: const u8[:], scope: SyncScope? = null) -> bool, bool, const u8[:] {
    if scope {
        let issue = sync_identity(r,scope,actor,mode);
        if issue.len > 0 { return false,false,issue; }
    }
    let action = if leave { "leave" } else { "checkpoint" };
    let digest = sync_digest(r,op_id,action,"",guard_sv);
    if actor != r.actor_id[..] { return false,false,"office.collaboration.actor_mismatch"; }
    let requested = parse_mode(mode);
    if requested >= 0 && requested != r.mode && !leave { return false,false,"office.collaboration.mode_mismatch"; }
    let required = if requested == r.mode { MODE_VIEW } else { MODE_EDIT };
    let ok, replay, err = validate_operation(r,actor,op_id,mode,required,digest[..],guard_sv);
    if !ok || replay { return ok, replay, sync_conflict(err,scope != null); }
    if leave { r.live = false; }
    record_receipt_and_event(r,actor,op_id,action,action,digest[..]);
    return true, false, "";
}

fn configure_replica(r: ReplicaStore&, ns: const u8[:], actor_kind: const u8[:]) -> const u8[:] {
    let name = trim(ns);
    // All YItem parent names, including the longest bootstrap root, must fit.
    let suffix = ".bootstrap.initializers";
    if name.len == 0 || !policy::xml_fragment_parent_valid(name.len + suffix.len) ||
       name[0] == '.' || name[name.len - 1] == '.' { return "office.collaboration.namespace_invalid"; }
    for c in name {
        if !(c >= 'a' && c <= 'z') && !(c >= 'A' && c <= 'Z') && !(c >= '0' && c <= '9') &&
           c != '.' && c != '_' && c != '-' { return "office.collaboration.namespace_invalid"; }
    }
    if actor_kind != "agent" && actor_kind != "human" && actor_kind != "system" {
        return "office.collaboration.usage";
    }
    r.ns.clear(); r.ns.append(name);
    r.actor_kind.clear(); r.actor_kind.append(actor_kind);
    return "";
}

fn read_replica_identity(r: ReplicaStore&, node: json::Node?) -> const u8[:] {
    let ns = json::member(node, "namespace");
    let who = json::member(node, "actorKind");
    let name, _ = json::as_string(ns);
    let actor_kind, _ = json::as_string(who);
    return configure_replica(r, if ns == null { ycrdt::DEFAULT_NS } else { name },
                               if who == null { "agent" } else { actor_kind });
}

fn read_replica_text(doc: const ycrdt::YDoc&, ns: const u8[:], out: u8[>..]&) {
    let md_root = str(ns, ".markdown.source");
    ycrdt::ydoc_read_text(doc, md_root[..], out);
    if out.len > 0 || ns != ycrdt::DEFAULT_NS { return; }
    // Legacy generic Y.Text documents have no Office namespace. Do not
    // project text from a different Office namespace into the default one.
    for it in doc.items {
        if ends_with(it.parent_name[..], ".markdown.source") { return; }
    }
    ycrdt::ydoc_read_all_text(doc, out);
}

// Check even entries displaced by a concurrent map write in this update.
// Projecting only the winner can hide a foreign initializer.
fn replica_identity(doc: const ycrdt::YDoc&, ns: const u8[:], artifact: const u8[:], kind: const u8[:]) -> const u8[:] {
    let root = str(ns,".metadata");
    for it in doc.items {
        if (it.deleted && !it.superseded) || !it.has_sub || it.parent_name[..] != root[..] { continue; }
        let key = it.parent_sub[..];
        let value = doc.val_pool[it.val_off..it.val_off+it.val_len];
        if key == "artifactId" && (it.any_kind != 119 || value != artifact) { return "office.collaboration.artifact_mismatch"; }
        if key == "kind" && (it.any_kind != 119 || value != kind) { return "office.collaboration.document_mismatch"; }
        if key == "protocol" && (it.any_kind != 119 || value != ycrdt::PROTOCOL_NAME) { return "office.collaboration.metadata_invalid"; }
        if key == "version" && (it.any_kind != 125 || it.int_val != ycrdt::PROTOCOL_VERSION) { return "office.collaboration.metadata_invalid"; }
    }
    return "";
}

// Yjs identifies each insertion by (client, clock). Distinct writers on
// independent replicas must not reuse a constant client number.
fn fresh_client(exclude: i64 = 0) -> i64 {
    var entropy: u8[7] = [0;7];
    var client = 0;
    while client == 0 || client == exclude {
        if !random_bytes(entropy[..]) { return 0; }
        client = 0;
        for b in entropy { client = (client << 8) | b; }
        client &= yjs::MAX_CLIENT_ID;
    }
    return client;
}

fn create_replica(
    r: ReplicaStore&,
    artifact_id: const u8[:],
    kind: const u8[:],
    actor_id: const u8[:],
    op_id: const u8[:],
    mode_str: const u8[:],
    client_id: i64,
    initial_update_b64: const u8[:]
) -> bool {
    var update: u8[>..] = [];
    let joined = initial_update_b64.len > 0;
    if joined && decode_bounded_base64(initial_update_b64,MAX_MESSAGE,update,"office.collaboration.invalid_base64").len > 0 {
        return false;
    }
    return initialize_replica(r,artifact_id,kind,actor_id,op_id,mode_str,client_id,update[..],joined).len == 0;
}

fn initialize_replica(r: ReplicaStore&, artifact_id: const u8[:], kind: const u8[:],
                      actor_id: const u8[:], op_id: const u8[:], mode_str: const u8[:],
                      requested_client: i64, update: const u8[:], joined: bool) -> const u8[:] {
    let mode = parse_mode(mode_str);
    if mode < 0 || !valid_identifier(actor_id) || !valid_identifier(op_id) ||
       artifact_id.len == 0 || artifact_id.len > 128 { return "office.collaboration.create_failed"; }
    var supported = false;
    for name in split(ARTIFACT_KINDS,' ') { if name == kind { supported = true; break; } }
    if !supported { return "office.collaboration.usage"; }
    let client = if requested_client == 0 { fresh_client() } else { requested_client };
    if client < 1 || client > yjs::MAX_CLIENT_ID { return "office.collaboration.client_id_invalid"; }
    var initial: u8[>..] = [];
    var sv = yjs::StateVector { .. };
    if joined {
        var ydoc = ycrdt::YDoc { .. };
        ycrdt::ydoc_init(ydoc,client);
        if !ycrdt::ydoc_apply_update_v1(ydoc,update,true) { return "office.collaboration.invalid_yjs_update"; }
        let mismatch = replica_identity(ydoc,r.ns[..],artifact_id,kind);
        if mismatch.len > 0 { return mismatch; }
        ycrdt::ydoc_state_vector(ydoc,sv);
        read_replica_text(ydoc,r.ns[..],initial);
    }
    if !store_vector(r,sv) { return "office.collaboration.state_vector_too_large"; }
    var seed: u8[>..] = [];
    if joined { yjs::b64_encode(update,seed); }
    let initial_update_b64 = seed[..];
    r.artifact_id.clear(); r.artifact_id.append(artifact_id[..min(artifact_id.len, 128)]);
    r.kind.clear(); r.kind.append(kind[..min(kind.len, 32)]);
    r.actor_id.clear(); r.actor_id.append(actor_id[..min(actor_id.len, 64)]);
    r.client_id = client;
    r.mode = mode;
    r.sequence = 0;
    r.live = true;
    r.content.clear();
    r.receipts.clear();
    r.proposals.clear();
    r.events.clear();
    r.last_update_b64.clear();

    r.content.append(initial[..]);
    r.last_update_b64.append(if initial_update_b64.len > 0 { initial_update_b64 } else { "AAA=" });
    r.caret = FrameCaret { frame_seq: 1, anchor_utf16: 0, head_utf16: 0, .. };
    record_receipt_and_event(r, actor_id, op_id, "created", kind, request_digest("created",initial_update_b64)[..]);
    return "";
}

fn restore_document(rep: const ReplicaStore&, doc: ycrdt::YDoc&, strict: bool = true) -> bool {
    ycrdt::ydoc_init(doc,rep.client_id);
    if rep.last_update_b64.len == 0 || rep.last_update_b64[..] == "AAA=" { return true; }
    var raw: u8[>..] = [];
    return yjs::b64_decode(rep.last_update_b64[..],raw) && ycrdt::ydoc_apply_update_v1(doc,raw[..],strict);
}

// Apply a binary Yjs v1 update with idempotent operation_id & optional ifStateVector drift check.
// Returns (ok, idempotent_replay, error_code)
fn apply_binary_update(
    r: ReplicaStore&,
    upd_b64: const u8[:],
    actor_id: const u8[:],
    op_id: const u8[:],
    mode_str: const u8[:],
    if_sv_b64: const u8[:],
    strict: bool = false,
    scope: SyncScope? = null,
    session: SyncOrigin? = null
) -> bool, bool, const u8[:] {
    if scope {
        let issue = sync_identity(r,scope,actor_id,mode_str);
        if issue.len > 0 { return false,false,issue; }
    }
    // Sessions, even those without an explicit origin, keep their edit
    // permission requirement while sharing scoped no-op and retry semantics.
    let origin = if session { session } else { SyncOrigin { .. } };
    let digest = sync_digest(r,op_id,"binary",upd_b64,if_sv_b64,origin);
    let required = if scope { MODE_VIEW } else { MODE_EDIT };
    let ok, replay, err = validate_operation(r,actor_id,op_id,mode_str,required,digest[..],if_sv_b64);
    if !ok || replay { return ok, replay, sync_conflict(err,scope != null || session != null); }
    var raw_upd: u8[>..] = [];
    let issue = decode_bounded_base64(upd_b64,MAX_MESSAGE,raw_upd,"office.collaboration.invalid_base64");
    if issue.len > 0 { return false, false, issue; }
    var ydoc = ycrdt::YDoc { .. };
    if !restore_document(r,ydoc,strict) { return false,false,"office.collaboration.invalid_store"; }
    let previous_items = ydoc.items.len;
    let previous_deletes = ycrdt::deleted_clocks(ydoc);
    if !ycrdt::ydoc_apply_update_v1(ydoc, raw_upd[..],strict) {
        return false, false, "office.collaboration.invalid_yjs_update";
    }
    let mismatch = replica_identity(ydoc,r.ns[..],r.artifact_id[..],r.kind[..]);
    if mismatch.len > 0 { return false, false, mismatch; }
    let update_hash = sha256_hex_bytes(raw_upd[..]);
    // A delete-only delta can change content without advancing any client clock.
    if (scope != null || session != null) && ydoc.items.len == previous_items && ycrdt::deleted_clocks(ydoc) == previous_deletes {
        record_receipt_and_event(r,actor_id,op_id,"applied","yjs-v1-update",digest[..],false,update_hash[..]);
        return true,false,"";
    }
    var sv = yjs::StateVector { .. };
    ycrdt::ydoc_state_vector(ydoc, sv);
    var empty_sv = yjs::StateVector { .. };
    var merged_bin: u8[>..] = [];
    if !ycrdt::ydoc_encode_update_v1(ydoc,empty_sv,merged_bin) || merged_bin.len > MAX_MESSAGE {
        return false,false,"office.collaboration.input_too_large";
    }
    let watch = prepare_watch_update(r,actor_id,op_id,if_sv_b64,null,update_hash[..],raw_upd.len,origin);
    if !store_vector(r,sv) { return false,false,"office.collaboration.state_vector_too_large"; }
    read_replica_text(ydoc,r.ns[..],r.content);
    yjs::b64_encode(merged_bin[..], r.last_update_b64);
    r.caret.frame_seq = r.sequence + 1;
    let u16_end = grapheme::utf16_len(r.content[..]);
    r.caret.anchor_utf16 = u16_end;
    r.caret.head_utf16 = u16_end;
    record_receipt_and_event(r,actor_id,op_id,"applied","yjs-v1-update",digest[..],true,update_hash[..],watch,raw_upd[..]);
    return true, false, "";
}

fn j_i64(node: json::Node?, fallback: i64) -> i64 {
    guard node else { return fallback; }
    match node.val {
        Int v => { return v.v; },
        _ => { return fallback; },
    }
}

// A merged document can contain more clients than either incoming update.
// Never persist a vector that our v1 decoder cannot reopen.
fn store_vector(r: ReplicaStore&, sv: const yjs::StateVector&) -> bool {
    if sv.entries.len > yjs::MAX_VECTOR_CLIENTS { return false; }
    yjs::sv_to_base64(sv,r.sv_b64);
    return true;
}

fn decode_bounded_base64(encoded: const u8[:], maximum: i64, raw: u8[>..]&, invalid: const u8[:]) -> const u8[:] {
    if encoded.len > (maximum+2)/3*4 { return "office.collaboration.input_too_large"; }
    if !yjs::b64_decode(encoded,raw) { return invalid; }
    if raw.len > maximum { return "office.collaboration.input_too_large"; }
    var canonical: u8[>..] = [];
    yjs::b64_encode(raw[..],canonical);
    if canonical[..] != encoded { return invalid; }
    return "";
}

fn decode_vector_base64(encoded: const u8[:], raw: u8[>..]&) -> const u8[:] {
    return decode_bounded_base64(encoded,MAX_VECTOR_BYTES,raw,"office.collaboration.usage");
}

fn decode_vector(raw: const u8[:], vector: yjs::StateVector&) -> const u8[:] {
    if raw.len > MAX_VECTOR_BYTES { return "office.collaboration.input_too_large"; }
    if !yjs::sv_decode(raw, vector, true) { return "office.collaboration.state_vector_invalid"; }
    return "";
}

// Yjs state vectors are maps. Preserve the receipt-before-drift order of
// validate_operation by passing the stored encoding for equivalent maps.
fn guard_vector(r: const ReplicaStore&, raw: const u8[:], expected: const yjs::StateVector&, vector_b64: u8[>..]&) {
    var actual = yjs::StateVector { .. };
    var bytes: u8[>..] = [];
    if yjs::b64_decode(r.sv_b64[..], bytes) && yjs::sv_decode(bytes[..], actual) && actual.entries.len == expected.entries.len {
        var equal = true;
        for entry in actual.entries {
            if yjs::sv_get(expected, entry.client_id) != entry.clock { equal = false; break; }
        }
        if equal { vector_b64.append(r.sv_b64[..]); return; }
    }
    // A replay can arrive after the replica has advanced. Keep its original
    // ordering-independent key without discarding explicit zero clocks.
    if expected.entries.len > 1 {
        var canonical = yjs::StateVector { .. };
        canonical.entries.append(expected.entries[..]);
        sort(canonical.entries[..]) { a,b => a.client_id < b.client_id }
        yjs::sv_to_base64(canonical,vector_b64);
    } else { yjs::b64_encode(raw,vector_b64); }
}

fn diff_update(r: const ReplicaStore&, remote: const yjs::StateVector&, update: u8[>..]&) -> const u8[:] {
    if !yjs::b64_decode(r.last_update_b64[..], update) { return "office.collaboration.invalid_store"; }
    if remote.entries.len == 0 { return ""; }
    var doc = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(doc, r.client_id);
    if !ycrdt::ydoc_apply_update_v1(doc, update[..]) { return "office.collaboration.invalid_store"; }
    if !ycrdt::ydoc_encode_update_v1(doc, remote, update) { return "office.collaboration.state_vector_invalid"; }
    return "";
}

fn diff_json(r: const ReplicaStore&, update: const u8[:], out: u8[>..]&, output: const u8[:] = "") {
    out.clear();
    var sv_raw: u8[>..] = [];
    yjs::b64_decode(r.sv_b64[..], sv_raw);
    let u_sha = sha256_hex_bytes(update);
    let s_sha = sha256_hex_bytes(sv_raw[..]);
    var sj: u8[>..] = []; json::format_string(sj, r.sv_b64[..]);
    out.append("{\"action\":\"diff\",\"output\":");
    if output.len == 0 {
        var b64: u8[>..] = [];
        yjs::b64_encode(update, b64);
        out.append("null,\"updateBase64\":\""); out.append(b64[..]); out.push('"');
    } else {
        var dest: u8[>..] = []; json::format_string(dest, output);
        out.append(dest[..]); out.append(",\"updateBase64\":null");
    }
    out.append(",\"updateBytes\":"); format(out, update.len);
    out.append(",\"updateSha256\":\""); out.append(u_sha[..]); out.append("\"");
    out.append(",\"stateVectorBase64\":"); out.append(sj[..]);
    out.append(",\"stateVectorSha256\":\""); out.append(s_sha[..]); out.append("\"}");
}

// Build sync-step1 JSON (returns standard Yjs SyncStep1 [0, 0, varBytes(sv)] + sha256).
fn sync_step1_json(r: const ReplicaStore&, out: u8[>..]&) {
    out.clear();
    var sv = yjs::StateVector { .. };
    var sv_raw: u8[>..] = [];
    if yjs::b64_decode(r.sv_b64[..], sv_raw) { yjs::sv_decode(sv_raw[..], sv); }
    var msg: u8[>..] = [];
    yjs::encode_sync_step1(sv, msg);
    var msg_b64: u8[>..] = [];
    yjs::b64_encode(msg[..], msg_b64);
    let m_sha = sha256_hex_bytes(msg[..]);
    let s_sha = sha256_hex_bytes(sv_raw[..]);
    var mj: u8[>..] = []; json::format_string(mj, msg_b64[..]);
    var sj: u8[>..] = []; json::format_string(sj, r.sv_b64[..]);
    out.append("{\"action\":\"sync-step1\",\"messageBase64\":"); out.append(mj[..]);
    out.append(",\"messageBytes\":"); format(out, msg.len);
    out.append(",\"messageSha256\":\""); out.append(m_sha[..]); out.append("\"");
    out.append(",\"output\":null,\"stateVectorBase64\":"); out.append(sj[..]);
    out.append(",\"stateVectorSha256\":\""); out.append(s_sha[..]); out.append("\"}");
}
