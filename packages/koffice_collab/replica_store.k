namespace collab;
import std;
import os;
import json;
import hex;
import .replica;
import .replica_watch;

// A retry returns the current snapshot, including edits made since creation.
// Its original receipt proves the seed bytes even after snapshot compaction.
fn open_replica_store(r: ReplicaStore&, path: const u8[:], artifact_id: const u8[:], kind: const u8[:],
                       actor_id: const u8[:], op_id: const u8[:], mode_str: const u8[:],
                       requested_client: i64, update: const u8[:], joined: bool) -> const u8[:] {
    let meta,exists = os::lstat(path);
    if !exists {
        let err = initialize_replica(r,artifact_id,kind,actor_id,op_id,mode_str,requested_client,update,joined);
        if err.len > 0 { return err; }
        if !save_store(r,path) { return "office.collaboration.create_failed"; }
        return "";
    }
    let expected_ns = r.ns;
    let expected_kind = r.actor_kind;
    if meta.kind != 1 || !load_store(path,r) { return "office.collaboration.store_exists"; }
    if r.actor_id[..] != actor_id || r.actor_kind[..] != expected_kind[..] { return "office.collaboration.actor_mismatch"; }
    if r.mode != parse_mode(mode_str) { return "office.collaboration.mode_mismatch"; }
    if r.artifact_id[..] != artifact_id { return "office.collaboration.artifact_mismatch"; }
    if r.kind[..] != kind { return "office.collaboration.kind_mismatch"; }
    if r.ns[..] != expected_ns[..] { return "office.collaboration.namespace_mismatch"; }
    if requested_client != 0 && r.client_id != requested_client { return "office.collaboration.client_id_mismatch"; }
    let prior = find_receipt(r,op_id);
    if prior < 0 { return "office.collaboration.store_exists"; }
    let rec = r.receipts[prior];
    var seed: u8[>..] = [];
    if joined {
        if update.len == 0 { return "office.collaboration.invalid_yjs_update"; }
        yjs::b64_encode(update,seed);
    }
    if rec.sequence != 1 || rec.action[..] != "created" || rec.actor_id[..] != actor_id ||
       rec.digest[..] != request_digest("created",seed[..])[..] { return "office.collaboration.operation_conflict"; }
    return "";
}

// Serialize ReplicaStore to durable JSON file on disk (atomic write).
fn save_store(r: const ReplicaStore&, path: const u8[:]) -> bool {
    if r.mode < MODE_VIEW || r.mode > MODE_EDIT { return false; }
    var out: u8[>..] = [];
    var aid: u8[>..] = []; json::format_string(aid, r.artifact_id[..]);
    var knd: u8[>..] = []; json::format_string(knd, r.kind[..]);
    var nss: u8[>..] = []; json::format_string(nss, r.ns[..]);
    var act: u8[>..] = []; json::format_string(act, r.actor_id[..]);
    var cnt: u8[>..] = []; json::format_string(cnt, r.content[..]);
    var svj: u8[>..] = []; json::format_string(svj, r.sv_b64[..]);
    var upj: u8[>..] = []; json::format_string(upj, r.last_update_b64[..]);

    out.append("{\"format\":\"aster.office.collaboration-replica\",\"schemaVersion\":1");
    out.append(",\"artifactId\":"); out.append(aid[..]);
    out.append(",\"kind\":"); out.append(knd[..]);
    out.append(",\"namespace\":"); out.append(nss[..]);
    out.append(",\"actorId\":"); out.append(act[..]);
    if r.actor_kind[..] != "agent" {
        var who: u8[>..] = []; json::format_string(who, r.actor_kind[..]);
        out.append(",\"actorKind\":"); out.append(who[..]);
    }
    out.append(",\"clientId\":"); format(out, r.client_id);
    out.append(",\"mode\":\""); out.append(mode_name(r.mode)); out.append("\"");
    out.append(",\"sequence\":"); format(out, r.sequence);
    out.append(",\"live\":"); out.append(if r.live { "true" } else { "false" });
    out.append(",\"stateVectorBase64\":"); out.append(svj[..]);
    out.append(",\"lastUpdateBase64\":"); out.append(upj[..]);
    out.append(",\"content\":"); out.append(cnt[..]);
    out.append(",\"frameCaret\":{\"frameSeq\":"); format(out, r.caret.frame_seq);
    out.append(",\"anchorUtf16\":"); format(out, r.caret.anchor_utf16);
    out.append(",\"headUtf16\":"); format(out, r.caret.head_utf16); out.append("}");

    append_watch_updates(r,out);
    out.append(",\"receipts\":[");
    for i in r.receipts.len {
        if i > 0 { out.push(','); }
        var oj: u8[>..] = []; json::format_string(oj, r.receipts[i].op_id[..]);
        var aj: u8[>..] = []; json::format_string(aj, r.receipts[i].action[..]);
        out.append("{\"operationId\":"); out.append(oj[..]);
        out.append(",\"sequence\":"); format(out, r.receipts[i].sequence);
        out.append(",\"action\":"); out.append(aj[..]);
        if r.receipts[i].digest.len > 0 {
            out.append(",\"actorId\":"); json::format_string(out,r.receipts[i].actor_id[..]);
            out.append(",\"requestSha256\":"); json::format_string(out,r.receipts[i].digest[..]);
            if r.receipts[i].update_hash.len > 0 {
                out.append(",\"updateSha256\":"); json::format_string(out,r.receipts[i].update_hash[..]);
            }
        }
        out.push('}');
    }
    out.append("],\"proposals\":[");
    for i in r.proposals.len {
        if i > 0 { out.push(','); }
        var ij: u8[>..] = []; json::format_string(ij, r.proposals[i].id[..]);
        var au: u8[>..] = []; json::format_string(au, r.proposals[i].author[..]);
        var kj: u8[>..] = []; json::format_string(kj, r.proposals[i].kind[..]);
        var tj: u8[>..] = []; json::format_string(tj, r.proposals[i].text[..]);
        out.append("{\"id\":"); out.append(ij[..]);
        out.append(",\"author\":"); out.append(au[..]);
        out.append(",\"kind\":"); out.append(kj[..]);
        out.append(",\"text\":"); out.append(tj[..]);
        out.append(",\"status\":"); format(out, r.proposals[i].status); out.push('}');
    }
    out.append("],\"events\":[");
    for i in r.events.len {
        if i > 0 { out.push(','); }
        var ac: u8[>..] = []; json::format_string(ac, r.events[i].actor_id[..]);
        var oi: u8[>..] = []; json::format_string(oi, r.events[i].op_id[..]);
        var ek: u8[>..] = []; json::format_string(ek, r.events[i].kind[..]);
        var sm: u8[>..] = []; json::format_string(sm, r.events[i].summary[..]);
        out.append("{\"sequence\":"); format(out, r.events[i].sequence);
        out.append(",\"actorId\":"); out.append(ac[..]);
        out.append(",\"operationId\":"); out.append(oi[..]);
        out.append(",\"kind\":"); out.append(ek[..]);
        out.append(",\"summary\":"); out.append(sm[..]); out.push('}');
    }
    out.append("]}\n");
    return write_file_atomic(path, out[..]);
}

fn clear_store(r: ReplicaStore&) {
    r.artifact_id.clear();
    r.kind.clear();
    r.ns.clear();
    r.actor_id.clear();
    r.content.clear();
    r.sv_b64.clear();
    r.last_update_b64.clear();
    r.receipts.clear();
    r.proposals.clear();
    r.events.clear();
    clear_watch_updates(r);
}

fn load_store(path: const u8[:], r: ReplicaStore&) -> bool {
    var candidate = ReplicaStore { .. };
    if !read_store(path,candidate) { return false; }
    clear_store(r);
    r.artifact_id = candidate.artifact_id;
    r.kind = candidate.kind;
    r.ns = candidate.ns;
    r.actor_kind = candidate.actor_kind;
    r.actor_id = candidate.actor_id;
    r.client_id = candidate.client_id;
    r.mode = candidate.mode;
    r.sequence = candidate.sequence;
    r.live = candidate.live;
    r.content.append(candidate.content[..]);
    r.sv_b64.append(candidate.sv_b64[..]);
    r.last_update_b64.append(candidate.last_update_b64[..]);
    r.caret = candidate.caret;
    for rec in candidate.receipts { r.receipts.push(rec); }
    for pr in candidate.proposals { r.proposals.push(pr); }
    for ev in candidate.events { r.events.push(ev); }
    for entry in candidate.watch_updates { r.watch_updates.push(entry); }
    r.watch_bytes.append(candidate.watch_bytes[..]);
    return true;
}

fn read_store(path: const u8[:], r: ReplicaStore&) -> bool {
    var raw: u8[>..] = [];
    if !read_file(path, raw) { return false; }
    clear_store(r);
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let root, jerr = json::parse(raw[..], nodes, buf);
    if jerr.len > 0 { return false; }

    let aid, ok_a = json::as_string(json::member(root, "artifactId"));
    if !ok_a { return false; }
    let knd, _ = json::as_string(json::member(root, "kind"));
    if read_replica_identity(r, root).len > 0 { return false; }
    let act, _ = json::as_string(json::member(root, "actorId"));
    let md, _ = json::as_string(json::member(root, "mode"));
    let cnt, _ = json::as_string(json::member(root, "content"));
    let svb, _ = json::as_string(json::member(root, "stateVectorBase64"));
    let upb, _ = json::as_string(json::member(root, "lastUpdateBase64"));
    let lv, ok_l = json::as_bool(json::member(root, "live"));
    if parse_mode(md) < 0 || !valid_identifier(act) || aid.len == 0 || aid.len > 128 ||
       knd.len == 0 || knd.len > 32 { return false; }
    if svb.len > 0 {
        var raw_sv: u8[>..] = [];
        var vector = yjs::StateVector { .. };
        if decode_vector_base64(svb,raw_sv).len > 0 || decode_vector(raw_sv[..],vector).len > 0 { return false; }
    }
    let rec_arr = json::member(root, "receipts");
    if rec_arr {
        json::each(rec_arr) { item =>
            let oi, _ = json::as_string(json::member(item, "operationId"));
            let ac, _ = json::as_string(json::member(item, "action"));
            let who, _ = json::as_string(json::member(item, "actorId"));
            let hash, _ = json::as_string(json::member(item, "requestSha256"));
            if !valid_identifier(oi) || ac.len == 0 || ac.len > 32 { return false; }
            var rec = ReceiptEntry { sequence: j_i64(json::member(item, "sequence"), 0), .. };
            rec.op_id.append(oi);
            rec.action.append(ac);
            if json::member(item,"requestSha256") != null {
                var raw_hash: u8[>..] = [];
                if !valid_identifier(who) || hash.len != 64 || !hex::decode(raw_hash,hash) { return false; }
                rec.actor_id.append(who);
                rec.digest.append(hash);
            }
            if json::member(item,"updateSha256") {
                let value,valid = json::as_string(json::member(item,"updateSha256"));
                var decoded: u8[>..] = [];
                if !valid || value.len != 64 || !hex::decode(decoded,value) { return false; }
                rec.update_hash.append(value);
            }
            r.receipts.push(rec);
        }
    }

    r.artifact_id.append(aid[..min(aid.len, 128)]);
    r.kind.append(knd[..min(knd.len, 32)]);
    r.actor_id.append(act[..min(act.len, 64)]);
    r.client_id = j_i64(json::member(root, "clientId"), 1);
    r.mode = parse_mode(md);
    r.sequence = j_i64(json::member(root, "sequence"), 0);
    r.live = if ok_l { lv } else { true };
    r.content.append(cnt);
    r.sv_b64.append(if svb.len > 0 { svb } else { "AA==" });
    r.last_update_b64.append(if upb.len > 0 { upb } else { "AAA=" });

    let fc = json::member(root, "frameCaret");
    r.caret = FrameCaret {
        frame_seq: j_i64(json::member(fc, "frameSeq"), r.sequence),
        anchor_utf16: j_i64(json::member(fc, "anchorUtf16"), 0),
        head_utf16: j_i64(json::member(fc, "headUtf16"), 0),
        ..
    };


    let prop_arr = json::member(root, "proposals");
    if prop_arr {
        json::each(prop_arr) { item =>
            let pi, _ = json::as_string(json::member(item, "id"));
            let au, _ = json::as_string(json::member(item, "author"));
            let pk, _ = json::as_string(json::member(item, "kind"));
            let pt, _ = json::as_string(json::member(item, "text"));
            var pr = ProposalItem { status: j_i64(json::member(item, "status"), 0), .. };
            pr.id.append(pi[..min(pi.len, 64)]);
            pr.author.append(au[..min(au.len, 64)]);
            pr.kind.append(pk[..min(pk.len, 32)]);
            pr.text.append(pt[..min(pt.len, 256)]);
            r.proposals.push(pr);
        }
    }

    let ev_arr = json::member(root, "events");
    if ev_arr {
        json::each(ev_arr) { item =>
            let ac, _ = json::as_string(json::member(item, "actorId"));
            let oi, _ = json::as_string(json::member(item, "operationId"));
            let ek, _ = json::as_string(json::member(item, "kind"));
            let sm, _ = json::as_string(json::member(item, "summary"));
            var ev = CollabEvent { sequence: j_i64(json::member(item, "sequence"), 0), .. };
            ev.actor_id.append(ac[..min(ac.len, 64)]);
            ev.op_id.append(oi[..min(oi.len, 64)]);
            ev.kind.append(ek[..min(ek.len, 32)]);
            ev.summary.append(sm[..min(sm.len, 128)]);
            r.events.push(ev);
        }
    }
    return read_watch_updates(r,json::member(root,"watchUpdates"));
}
