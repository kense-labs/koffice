// Review proposals are append-only records. Decisions refer to an immutable
// source-page proposal and never rewrite the underlying PDF or page count.
namespace collab;
import std;
import json;
import .crdt;
import .containers;
import .replica;
import .replica_value;
import .replica_pdf;
import .replica_pdf_annotations;
import .replica_pdf_records;
import .replica_pdf_review_rules;
import .replica_pdf_patch;
import .session_model;
import .markdown_mutation;

fn pdf_review_collection(kind: const u8[:]) -> const u8[:] {
    if kind == "redaction" { return "redaction-proposals"; }
    if kind == "review-decision" { return "review-decisions"; }
    return "page-operations";
}

fn pdf_review_record(input: json::Node?, actor: const u8[:], kind: const u8[:], out: u8[>..]&) -> bool {
    guard input else { return false; }
    let action = session_text(input,"type");
    let id = pdf_review_id(kind);
    out.append("{\"id\":");
    json::format_string(out,session_text(input,id));
    out.append(if kind == "review-decision" { ",\"actorId\":" } else { ",\"proposedBy\":" });
    json::format_string(out,actor);
    if kind == "page-operation" {
        let op = if action == "pdf-propose-page-rotation" { "rotate" }
                 else if action == "pdf-propose-page-deletion" { "delete" } else { "reorder" };
        out.append(",\"kind\":");
        json::format_string(out,op);
    }
    json::each(input) { field =>
        if field.key != "type" && field.key != id && pdf_optional(field) {
            out.push(',');
            json::format_key(out,field.key);
            if !json_canonical(field,out) { return false; }
        }
    }
    out.push('}');
    return true;
}

fn pdf_encode_claim(kind: const u8[:], id: const u8[:], record: json::Node?, out: u8[>..]&) -> bool {
    var fingerprint: u8[>..] = [];
    if !json_canonical(record,fingerprint) { return false; }
    out.append("{\"fingerprint\":");
    json::format_string(out,fingerprint[..]);
    out.append(",\"id\":");
    json::format_string(out,id);
    out.append(",\"kind\":");
    json::format_string(out,kind);
    out.push('}');
    return true;
}

// Index all claims, including claims for records that have not arrived yet.
// Equal IDs in different collections refer to distinct proposals.
fn pdf_review_claims(doc: const ycrdt::YDoc&, ns: const u8[:], claims: PdfCollection&) -> bool {
    let root = ycrdt::named(ns,"pdf.record-claims");
    claims.buckets.resize(max(64,doc.items.len),-1);
    for it,i in doc.items {
        if it.deleted || !ycrdt::belongs(it,root) { continue; }
        let raw = pdf_string(doc,i);
        var nodes: json::Node[>..] = [];
        var buf: u8[>..] = [];
        let claim,err = json::parse(raw,nodes,buf);
        if it.has_sub || err.len > 0 { return false; }
        let id = session_text(claim,"id");
        let kind = session_text(claim,"kind");
        if !pdf_identifier(id) || (kind != "annotation" && kind != "signature-placement" &&
            kind != "page-operation" && kind != "redaction" && kind != "review-decision") { return false; }
        var tree: json::Node[>..] = [];
        var bytes: u8[>..] = [];
        let record,issue = json::parse(session_text(claim,"fingerprint"),tree,bytes);
        var canonical: u8[>..] = [];
        if issue.len > 0 || !pdf_encode_claim(kind,id,record,canonical) || canonical[..] != raw { return false; }
        let index = pdf_intern(claims,-1,str(kind,":",id)[..]);
        let prior = claims.props[index].claim;
        if prior >= 0 && pdf_string(doc,prior) != raw { return false; }
        claims.props[index].claim = i;
    }
    return true;
}

fn pdf_review_state(doc: const ycrdt::YDoc&, ns: const u8[:], count: i64, claims: PdfCollection&) -> bool {
    if count < 1 || !pdf_review_claims(doc,ns,claims) { return false; }
    for kind in split("redaction page-operation review-decision",' ') {
        var records = PdfCollection { .. };
        if !pdf_records(doc,ns,false,records,pdf_review_collection(kind)) { return false; }
        for rec in records.order {
            let id = pdf_name(records,rec);
            let index = pdf_lookup(claims,-1,str(kind,":",id)[..]);
            if index < 0 { return false; }
            var raw: u8[>..] = [];
            if !pdf_write_object(doc,records,rec,raw) { return false; }
            var nodes: json::Node[>..] = [];
            var buf: u8[>..] = [];
            let record,err = json::parse(raw[..],nodes,buf);
            var expected: u8[>..] = [];
            if err.len > 0 || pdf_validate_review(record,kind,count,true).len > 0 ||
               !pdf_encode_claim(kind,id,record,expected) || expected[..] != pdf_string(doc,claims.props[index].claim) { return false; }
            claims.props[index].item = records.props[rec].item;
            if kind == "review-decision" {
                let key = str(session_text(record,"targetKind"),":",session_text(record,"targetId"));
                let target = pdf_lookup(claims,-1,key[..]);
                if target < 0 || claims.props[target].item < 0 || claims.props[target].decided { return false; }
                claims.props[target].decided = true;
            }
        }
    }
    return true;
}

fn pdf_review(doc: ycrdt::YDoc&, ns: const u8[:], input: json::Node?, actor: const u8[:]) -> const u8[:] {
    let kind = pdf_review_kind(session_text(input,"type"));
    let id = session_text(input,pdf_review_id(kind));
    var raw: u8[>..] = [];
    if !pdf_review_record(input,actor,kind,raw) { return INVALID_MUTATION; }
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let record,err = json::parse(raw[..],nodes,buf);
    if err.len > 0 { return INVALID_MUTATION; }
    let count = pdf_pages(doc,ns);
    let issue = pdf_validate_review(record,kind,count,false);
    if issue == INVALID_MUTATION { return issue; }
    var claims = PdfCollection { .. };
    if !pdf_review_state(doc,ns,count,claims) { return PDF_INVALID; }
    if issue.len > 0 { return issue; }
    var claim: u8[>..] = [];
    if !pdf_encode_claim(kind,id,record,claim) { return INVALID_MUTATION; }
    let index = pdf_lookup(claims,-1,str(kind,":",id)[..]);
    if index >= 0 {
        if pdf_string(doc,claims.props[index].claim) != claim[..] { return MATCH_CONFLICT; }
        if claims.props[index].item >= 0 { return ""; }
        claim.clear();
    }
    if kind == "review-decision" {
        let key = str(session_text(input,"targetKind"),":",session_text(input,"targetId"));
        let target = pdf_lookup(claims,-1,key[..]);
        if target < 0 || claims.props[target].item < 0 || claims.props[target].decided { return MATCH_CONFLICT; }
    }
    let applied = pdf_append_record(doc,ns,pdf_review_collection(kind),id,record,claim[..]);
    if applied.len > 0 { return applied; }
    var updated = PdfCollection { .. };
    return if pdf_review_state(doc,ns,count,updated) { "" } else { PDF_INVALID };
}
