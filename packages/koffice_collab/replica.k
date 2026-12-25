// Durable Append-Only Collaboration Replica Store, Typed Mutations,
// Idempotent Operation Receipts, Optimistic Drift Guard, Agent Proposals,
// and Single-Frame FrameCaret Return.
namespace collab;
import std;
import os;
import json;
import crypto;
import hex;
import koffice_policy;
import koffice_grapheme;
import .yjs_v1;
import .crdt;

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
    actor_id: u8[..64] = "",
    client_id: i64 = 1,
    mode: i64 = MODE_EDIT,
    sequence: i64 = 0,
    live: bool = true,
    content: u8[>..] = [],
    sv_b64: u8[..256] = "AA==",
    last_update_b64: u8[>..] = [],
    caret: FrameCaret = FrameCaret { .. },
    receipts: ReceiptEntry[>..] = [],
    proposals: ProposalItem[>..] = [],
    events: CollabEvent[>..] = [],
}

fn parse_mode(s: const u8[:]) -> i64 {
    if s == "view" { return MODE_VIEW; }
    if s == "comment" { return MODE_COMMENT; }
    if s == "suggest" { return MODE_SUGGEST; }
    return MODE_EDIT;
}

fn mode_name(m: i64) -> const u8[:] {
    if m == MODE_VIEW { return "view"; }
    if m == MODE_COMMENT { return "comment"; }
    if m == MODE_SUGGEST { return "suggest"; }
    return "edit";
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

fn record_receipt_and_event(r: ReplicaStore&, actor: const u8[:], op_id: const u8[:], action: const u8[:], summary: const u8[:]) {
    r.sequence++;
    var rec = ReceiptEntry { sequence: r.sequence, .. };
    rec.op_id.append(op_id[..min(op_id.len, 64)]);
    rec.action.append(action[..min(action.len, 32)]);
    r.receipts.push(rec);

    var ev = CollabEvent { sequence: r.sequence, .. };
    ev.actor_id.append(actor[..min(actor.len, 64)]);
    ev.op_id.append(op_id[..min(op_id.len, 64)]);
    ev.kind.append(action[..min(action.len, 32)]);
    ev.summary.append(summary[..min(summary.len, 128)]);
    r.events.push(ev);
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
    r.artifact_id.clear(); r.artifact_id.append(artifact_id[..min(artifact_id.len, 128)]);
    r.kind.clear(); r.kind.append(kind[..min(kind.len, 32)]);
    r.actor_id.clear(); r.actor_id.append(actor_id[..min(actor_id.len, 64)]);
    r.client_id = if client_id > 0 { client_id } else { 1 };
    r.mode = parse_mode(mode_str);
    r.sequence = 0;
    r.live = true;
    r.content.clear();
    r.receipts.clear();
    r.proposals.clear();
    r.events.clear();
    r.last_update_b64.clear();

    var sv = yjs::StateVector { .. };
    if initial_update_b64.len > 0 {
        var raw_upd: u8[>..] = [];
        if !yjs::b64_decode(initial_update_b64, raw_upd) { return false; }
        var ydoc = ycrdt::YDoc { .. };
        ycrdt::ydoc_init(ydoc, r.client_id);
        if !ycrdt::ydoc_apply_update_v1(ydoc, raw_upd[..]) { return false; }
        ycrdt::ydoc_state_vector(ydoc, sv);
        let md_root = str(r.ns[..], ".markdown.source");
        ycrdt::ydoc_read_text(ydoc, md_root[..], r.content);
        if r.content.len == 0 { ycrdt::ydoc_read_all_text(ydoc, r.content); }
        r.last_update_b64.append(initial_update_b64);
    } else {
        r.last_update_b64.append("AAA=");
    }
    var svb: u8[>..] = [];
    yjs::sv_to_base64(sv, svb);
    r.sv_b64.clear();
    r.sv_b64.append(svb[..min(svb.len, 256)]);
    r.caret = FrameCaret { frame_seq: 1, anchor_utf16: 0, head_utf16: 0, .. };
    record_receipt_and_event(r, actor_id, op_id, "created", kind);
    return true;
}

// Apply a binary Yjs v1 update with idempotent operation_id & optional ifStateVector drift check.
// Returns (ok, idempotent_replay, error_code)
fn apply_binary_update(
    r: ReplicaStore&,
    upd_b64: const u8[:],
    actor_id: const u8[:],
    op_id: const u8[:],
    mode_str: const u8[:],
    if_sv_b64: const u8[:]
) -> bool, bool, const u8[:] {
    if find_receipt(r, op_id) >= 0 {
        return true, true, "";
    }
    let m = parse_mode(mode_str);
    let can_write = policy::collab_mode_allows_op(m, MODE_EDIT);
    let sv_match = policy::collab_drift_guard_ok(if_sv_b64.len > 0, if_sv_b64 == r.sv_b64[..]);
    if !policy::allow_collab_mutation(can_write, sv_match, false) {
        if !can_write { return false, false, "office.collaboration.permission_denied"; }
        return false, false, "office.collaboration.state_vector_drift";
    }
    var raw_upd: u8[>..] = [];
    if !yjs::b64_decode(upd_b64, raw_upd) { return false, false, "office.collaboration.invalid_base64"; }
    var ydoc = ycrdt::YDoc { .. };
    ycrdt::ydoc_init(ydoc, r.client_id);
    if r.last_update_b64.len > 0 && r.last_update_b64[..] != "AAA=" {
        var prev_raw: u8[>..] = [];
        if yjs::b64_decode(r.last_update_b64[..], prev_raw) {
            ycrdt::ydoc_apply_update_v1(ydoc, prev_raw[..]);
        }
    }
    if !ycrdt::ydoc_apply_update_v1(ydoc, raw_upd[..]) {
        return false, false, "office.collaboration.invalid_yjs_update";
    }
    let md_root = str(r.ns[..], ".markdown.source");
    ycrdt::ydoc_read_text(ydoc, md_root[..], r.content);
    if r.content.len == 0 { ycrdt::ydoc_read_all_text(ydoc, r.content); }

    var sv = yjs::StateVector { .. };
    ycrdt::ydoc_state_vector(ydoc, sv);
    var new_sv_b64: u8[>..] = [];
    yjs::sv_to_base64(sv, new_sv_b64);
    r.sv_b64.clear();
    r.sv_b64.append(new_sv_b64[..min(new_sv_b64.len, 256)]);

    var empty_sv = yjs::StateVector { .. };
    var merged_bin: u8[>..] = [];
    ycrdt::ydoc_encode_update_v1(ydoc, empty_sv, merged_bin);
    yjs::b64_encode(merged_bin[..], r.last_update_b64);
    r.caret.frame_seq = r.sequence + 1;
    let u16_end = grapheme::utf16_len(r.content[..]);
    r.caret.anchor_utf16 = u16_end;
    r.caret.head_utf16 = u16_end;
    record_receipt_and_event(r, actor_id, op_id, "applied", "yjs-v1-update");
    return true, false, "";
}

// Apply typed mutation JSON across all 5 formats with optimistic drift guard,
// idempotent operation_id receipt, Yjs v1 binary update generation, and single-frame FrameCaret.
fn apply_typed_mutation(
    r: ReplicaStore&,
    mut_json: const u8[:],
    actor_id: const u8[:],
    op_id: const u8[:],
    mode_str: const u8[:],
    if_sv_b64: const u8[:]
) -> bool, bool, const u8[:] {
    if find_receipt(r, op_id) >= 0 {
        return true, true, "";
    }
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let root, jerr = json::parse(mut_json, nodes, buf);
    if jerr.len > 0 { return false, false, "office.collaboration.invalid_mutation_json"; }
    let mtype, ok_t = json::as_string(json::member(root, "type"));
    if !ok_t { return false, false, "office.collaboration.missing_mutation_type"; }
    var mtype_owned: u8[..64] = "";
    mtype_owned.append(mtype[..min(mtype.len, 64)]);

    let m = parse_mode(mode_str);
    let req_level = if starts_with(mtype, "document-comment-") { MODE_COMMENT }
        else if find(mtype, "suggestion") >= 0 || find(mtype, "propose-") >= 0 { MODE_SUGGEST }
        else { MODE_EDIT };
    let can_write = policy::collab_mode_allows_op(m, req_level);
    let sv_match = policy::collab_drift_guard_ok(if_sv_b64.len > 0, if_sv_b64 == r.sv_b64[..]);
    if !policy::allow_collab_mutation(can_write, sv_match, false) {
        if !can_write { return false, false, "office.collaboration.permission_denied"; }
        return false, false, "office.collaboration.state_vector_drift";
    }

    // Proposal / comment mutations
    if mtype == "document-suggestion-create" || mtype == "document-comment-create" ||
       mtype == "pdf-propose-redaction" || mtype == "pdf-propose-page-rotation" {
        let txt, _ = json::as_string(json::member(root, "text"));
        let pid_s, ok_pid = json::as_string(json::member(root, "id"));
        var pr = ProposalItem { status: 0, .. };
        if ok_pid && pid_s.len > 0 { pr.id.append(pid_s[..min(pid_s.len, 64)]); }
        else { let gen = str("prop-", r.proposals.len + 1); pr.id.append(gen[..min(gen.len, 64)]); }
        pr.author.append(actor_id[..min(actor_id.len, 64)]);
        pr.kind.append(mtype[..min(mtype.len, 32)]);
        pr.text.append(txt[..min(txt.len, 256)]);
        r.proposals.push(pr);
        record_receipt_and_event(r, actor_id, op_id, mtype, txt);
        return true, false, "";
    }

    if mtype == "document-suggestion-decide" || mtype == "pdf-decide-review" {
        let pid_s, _ = json::as_string(json::member(root, "id"));
        let dec, _ = json::as_string(json::member(root, "decision"));
        for i in r.proposals.len {
            if r.proposals[i].id[..] == pid_s {
                if !policy::revision_decision_allowed(r.proposals[i].status) {
                    return false, false, "office.collaboration.already_decided";
                }
                var pr = r.proposals[i];
                pr.status = if dec == "accept" { 1 } else { 2 };
                r.proposals[i] = pr;
                record_receipt_and_event(r, actor_id, op_id, mtype, dec);
                return true, false, "";
            }
        }
        return false, false, "office.collaboration.proposal_not_found";
    }

    // Content mutations backed by authentic canonical YDoc CRDT + `aster.office.metadata` bootstrap
    var ydoc = ycrdt::YDoc { client_id: if r.client_id > 0 { r.client_id } else { 1 }, .. };
    if r.last_update_b64.len > 0 && r.last_update_b64[..] != "AAA=" {
        var prev_raw: u8[>..] = [];
        if yjs::b64_decode(r.last_update_b64[..], prev_raw) {
            ycrdt::ydoc_apply_update_v1(ydoc, prev_raw[..]);
        }
    }
    let use_ns = if r.ns.len > 0 { r.ns[..] } else { ycrdt::DEFAULT_NS };
    if !ycrdt::ydoc_is_bootstrapped(ydoc, use_ns) {
        ycrdt::bootstrap_canonical(ydoc, use_ns, r.artifact_id[..], r.kind[..], "");
    }
    let text_root = str(use_ns, ".markdown.source");
    var new_text: u8[>..] = [];
    var caret_u16: i64 = 0;

    if mtype_owned[..] == "markdown-replace" {
        let exp, ok_e = json::as_string(json::member(root, "expectedMarkdown"));
        if !ok_e || exp != r.content[..] { return false, false, "office.collaboration.base_drifted"; }
        let md, _ = json::as_string(json::member(root, "markdown"));
        ycrdt::ydoc_text_delete_all(ydoc, text_root[..]);
        if md.len > 0 { ycrdt::ydoc_text_insert(ydoc, text_root[..], md); }
        new_text.append(md);
        caret_u16 = grapheme::utf16_len(md);
    } else if mtype_owned[..] == "markdown-replace-text" || mtype_owned[..] == "document-replace-text" || mtype_owned[..] == "presentation-replace-text" {
        let s1, ok_s1 = json::as_string(json::member(root, "search"));
        let s2, ok_s2 = json::as_string(json::member(root, "find"));
        let needle = if ok_s1 && s1.len > 0 { s1 } else { s2 };
        let r1, ok_r1 = json::as_string(json::member(root, "replacement"));
        let r2, _ = json::as_string(json::member(root, "replace"));
        let repl = if ok_r1 { r1 } else { r2 };
        if (!ok_s1 && !ok_s2) || needle.len == 0 { return false, false, "office.collaboration.invalid_find"; }
        let hit = find(r.content[..], needle);
        if hit < 0 { return false, false, "office.collaboration.base_drifted"; }
        let del_start_u16 = grapheme::utf16_len(r.content[..hit]);
        let del_len_u16 = grapheme::utf16_len(needle);
        ycrdt::ydoc_text_splice(ydoc, text_root[..], del_start_u16, del_len_u16, repl);
        new_text.append(r.content[..hit]);
        new_text.append(repl);
        new_text.append(r.content[hit + needle.len..]);
        caret_u16 = del_start_u16 + grapheme::utf16_len(repl);
    } else {
        // Generic append/set value for spreadsheet-set-cell, pdf-set-form-value, document-insert-paragraph, etc.
        let txt, ok_tx = json::as_string(json::member(root, "text"));
        let val, ok_v = json::as_string(json::member(root, "value"));
        let payload = if ok_tx { txt } else if ok_v { val } else { mtype_owned[..] };
        if r.content.len > 0 {
            new_text.append(r.content[..]);
            new_text.push('\n');
            ycrdt::ydoc_text_insert(ydoc, text_root[..], "\n");
        }
        new_text.append(payload);
        ycrdt::ydoc_text_insert(ydoc, text_root[..], payload);
        caret_u16 = grapheme::utf16_len(new_text[..]);
    }

    // Encode canonical full Yjs v1 state + updated StateVector
    var sv = yjs::StateVector { .. };
    ycrdt::ydoc_state_vector(ydoc, sv);
    var empty_sv = yjs::StateVector { .. };
    var upd_bin: u8[>..] = [];
    ycrdt::ydoc_encode_update_v1(ydoc, empty_sv, upd_bin);

    r.content.clear();
    r.content.append(new_text[..]);
    var svb: u8[>..] = [];
    yjs::sv_to_base64(sv, svb);
    r.sv_b64.clear();
    r.sv_b64.append(svb[..min(svb.len, 256)]);
    yjs::b64_encode(upd_bin[..], r.last_update_b64);

    // Single-frame FrameCaret update
    r.caret.frame_seq = r.sequence + 1;
    r.caret.anchor_utf16 = caret_u16;
    r.caret.head_utf16 = caret_u16;
    record_receipt_and_event(r, actor_id, op_id, mtype_owned[..], "mutated");
    return true, false, "";
}

// Serialize ReplicaStore to durable JSON file on disk (atomic write).
fn save_store(r: const ReplicaStore&, path: const u8[:]) -> bool {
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

    out.append(",\"receipts\":[");
    for i in r.receipts.len {
        if i > 0 { out.push(','); }
        var oj: u8[>..] = []; json::format_string(oj, r.receipts[i].op_id[..]);
        var aj: u8[>..] = []; json::format_string(aj, r.receipts[i].action[..]);
        out.append("{\"operationId\":"); out.append(oj[..]);
        out.append(",\"sequence\":"); format(out, r.receipts[i].sequence);
        out.append(",\"action\":"); out.append(aj[..]); out.push('}');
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

fn j_i64(node: json::Node?, fallback: i64) -> i64 {
    guard node else { return fallback; }
    match node.val {
        Int v => { return v.v; },
        _ => { return fallback; },
    }
}

fn load_store(path: const u8[:], r: ReplicaStore&) -> bool {
    var raw: u8[>..] = [];
    if !read_file(path, raw) { return false; }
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
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let root, jerr = json::parse(raw[..], nodes, buf);
    if jerr.len > 0 { return false; }

    let aid, ok_a = json::as_string(json::member(root, "artifactId"));
    if !ok_a { return false; }
    let knd, _ = json::as_string(json::member(root, "kind"));
    let nss, _ = json::as_string(json::member(root, "namespace"));
    let act, _ = json::as_string(json::member(root, "actorId"));
    let md, _ = json::as_string(json::member(root, "mode"));
    let cnt, _ = json::as_string(json::member(root, "content"));
    let svb, _ = json::as_string(json::member(root, "stateVectorBase64"));
    let upb, _ = json::as_string(json::member(root, "lastUpdateBase64"));
    let lv, ok_l = json::as_bool(json::member(root, "live"));

    r.artifact_id.append(aid[..min(aid.len, 128)]);
    r.kind.append(knd[..min(knd.len, 32)]);
    r.ns.append(nss[..min(nss.len, 64)]);
    r.actor_id.append(act[..min(act.len, 64)]);
    r.client_id = j_i64(json::member(root, "clientId"), 1);
    r.mode = parse_mode(md);
    r.sequence = j_i64(json::member(root, "sequence"), 0);
    r.live = if ok_l { lv } else { true };
    r.content.append(cnt);
    r.sv_b64.append(if svb.len > 0 { svb[..min(svb.len, 256)] } else { "AA==" });
    r.last_update_b64.append(if upb.len > 0 { upb } else { "AAA=" });

    let fc = json::member(root, "frameCaret");
    r.caret = FrameCaret {
        frame_seq: j_i64(json::member(fc, "frameSeq"), r.sequence),
        anchor_utf16: j_i64(json::member(fc, "anchorUtf16"), 0),
        head_utf16: j_i64(json::member(fc, "headUtf16"), 0),
        ..
    };

    let rec_arr = json::member(root, "receipts");
    if rec_arr {
        json::each(rec_arr) { item =>
            let oi, _ = json::as_string(json::member(item, "operationId"));
            let ac, _ = json::as_string(json::member(item, "action"));
            var rec = ReceiptEntry { sequence: j_i64(json::member(item, "sequence"), 0), .. };
            rec.op_id.append(oi[..min(oi.len, 64)]);
            rec.action.append(ac[..min(ac.len, 32)]);
            r.receipts.push(rec);
        }
    }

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
    return true;
}

// Compute inspect JSON payload for CLI & MCP `office_collaboration_inspect`.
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
    out.append(",\"manifest\":{\"format\":\"aster.office.collaboration-replica\",\"schemaVersion\":1,\"artifactId\":");
    out.append(aid[..]); out.append(",\"kind\":"); out.append(knd[..]);
    out.append(",\"clientId\":"); format(out, r.client_id);
    out.append("},\"sequence\":"); format(out, r.sequence);
    out.append(",\"live\":"); out.append(if r.live { "true" } else { "false" });
    out.append(",\"mode\":\""); out.append(mode_name(r.mode)); out.append("\"");
    out.append(",\"stateVectorBase64\":"); out.append(svj[..]);
    out.append(",\"stateVectorSha256\":\""); out.append(sv_sha[..]); out.append("\"");
    out.append(",\"receiptCount\":"); format(out, r.receipts.len);
    out.append(",\"proposalCount\":"); format(out, r.proposals.len);
    out.append("}");
}

// Build diff JSON (returns binary Yjs v1 update + state vector + sha256 hashes).
fn diff_json(r: const ReplicaStore&, out: u8[>..]&) {
    out.clear();
    var upd_raw: u8[>..] = [];
    yjs::b64_decode(r.last_update_b64[..], upd_raw);
    var sv_raw: u8[>..] = [];
    yjs::b64_decode(r.sv_b64[..], sv_raw);
    let u_sha = sha256_hex_bytes(upd_raw[..]);
    let s_sha = sha256_hex_bytes(sv_raw[..]);
    var uj: u8[>..] = []; json::format_string(uj, r.last_update_b64[..]);
    var sj: u8[>..] = []; json::format_string(sj, r.sv_b64[..]);
    out.append("{\"action\":\"diff\",\"output\":null,\"updateBase64\":"); out.append(uj[..]);
    out.append(",\"updateBytes\":"); format(out, upd_raw.len);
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
