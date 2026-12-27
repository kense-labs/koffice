// Native inspection and the original KOffice replica summary share one
// source of truth, including the current checkpoint and protocol roots.
namespace collab;
import std;
import json;
import .replica;
import .replica_state;
import .crdt;
import .containers;
import .yjs_v1;

fn inspect_json(r: const ReplicaStore&, store_path: const u8[:], out: u8[>..]&) {
    out.clear();
    var sp: u8[>..] = []; json::format_string(sp, store_path);
    var aid: u8[>..] = []; json::format_string(aid, r.artifact_id[..]);
    var knd: u8[>..] = []; json::format_string(knd, r.kind[..]);
    var svj: u8[>..] = []; json::format_string(svj, r.sv_b64[..]);
    var sv_raw: u8[>..] = [];
    yjs::b64_decode(r.sv_b64[..], sv_raw);
    let sv_sha = sha256_hex_bytes(sv_raw[..]);
    out.append("{\"store\":"); out.append(sp[..]);
    out.append(",\"manifest\":{\"format\":\"aster.office.collaboration-replica\",\"schemaVersion\":1,\"protocol\":\"aster.office.collaboration\",\"protocolVersion\":1,\"artifactId\":");
    out.append(aid[..]); out.append(",\"kind\":"); out.append(knd[..]);
    var ns: u8[>..] = []; json::format_string(ns, r.ns[..]);
    var actor: u8[>..] = []; json::format_string(actor, r.actor_id[..]);
    var who: u8[>..] = []; json::format_string(who, r.actor_kind[..]);
    format(out,",\"namespace\":",ns[..],",\"actorId\":",actor[..],",\"actorKind\":",who[..],
           ",\"mode\":\"",mode_name(r.mode),"\"");
    out.append(",\"clientId\":"); format(out, r.client_id);
    out.append("},\"sequence\":"); format(out, r.sequence);
    out.append(",\"live\":"); out.append(if r.live { "true" } else { "false" });
    out.append(",\"mode\":\""); out.append(mode_name(r.mode)); out.append("\"");
    out.append(",\"stateVectorBase64\":"); out.append(svj[..]);
    out.append(",\"stateVectorSha256\":\""); out.append(sv_sha[..]); out.append("\"");
    out.append(",\"receiptCount\":"); format(out, r.receipts.len);
    out.append(",\"proposalCount\":"); format(out, r.proposals.len);
    out.append(",\"stateVector\":"); out.append(svj[..]);
    inspection_state(r,sv_raw[..],out);
    out.append("}");
}

fn inspection_state(rep: const ReplicaStore&, sv_raw: const u8[:], out: u8[>..]&) {
    // A KOffice store persists the current full snapshot on every write.
    format(out,",\"currentSequence\":",rep.sequence,",\"checkpointSequence\":",rep.sequence,
           ",\"updateCount\":0,\"updateBytes\":0,\"operationCount\":",rep.receipts.len);
    var sv = yjs::StateVector { .. };
    if !yjs::sv_decode(sv_raw,sv,true) { return; }
    out.append(",\"stateVectorEntries\":[");
    for entry,i in sv.entries {
        if i > 0 { out.push(','); }
        format(out,"{\"clientId\":",entry.client_id,",\"clock\":",entry.clock,"}");
    }
    out.push(']');
    var doc = ycrdt::YDoc { .. };
    if !restore_document(rep,doc) { return; }
    let ns = rep.ns[..];
    var index = StateIndex { .. };
    index_state(doc,ns,rep.kind[..],index);
    out.append(",\"pendingUpdates\":false,\"rootNames\":[");
    for entry,i in index.roots {
        if i > 0 { out.push(','); }
        json::format_string(out,entry.name[..]);
    }
    let meta = ycrdt::named(ns,"metadata");
    let initializers = ycrdt::named(ns,"bootstrap.initializers");
    var count = 0;
    for it in doc.items {
        if !it.deleted && !it.has_sub && ycrdt::belongs(it,initializers) { count++; }
    }
    var fields = 0;
    var metadata: u8[>..] = [];
    for key in split("protocol version artifactId kind initialized",' ') {
        let i = ycrdt::map_index(doc,meta,key);
        if i < 0 { continue; }
        if fields > 0 { metadata.push(','); }
        json::format_key(metadata,key);
        if !ycrdt::any_json(doc,doc.items[i],metadata) { metadata.append("null"); }
        fields++;
    }
    let init = ycrdt::map_index(doc,meta,"initialized");
    let complete = fields == 5 && init >= 0 && (doc.items[init].any_kind == 120 || doc.items[init].any_kind == 121);
    out.append("],\"metadata\":");
    if fields > 0 { format(out,"{",metadata[..],"}"); }
    else { out.append("null"); }
    format(out,",\"metadataFieldsPresent\":",fields,",\"metadataComplete\":",complete,
           ",\"bootstrapInitializerCount\":",count,",\"bootstrapValid\":");
    if !complete { out.append("null"); }
    else { format(out,count <= 1 && (doc.items[init].any_kind != 120 || count == 1)); }
    var digest: u8[>..] = [];
    if document_state_hash(doc,index,sv_raw,digest) {
        format(out,",\"documentStateSha256\":\"",digest[..],"\"");
    }
}
