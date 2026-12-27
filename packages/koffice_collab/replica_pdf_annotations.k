namespace collab;
import std;
import json;
import .crdt;
import .containers;
import .replica_pdf_records;
import .session_model;
import .replica;

// A source can predate immutable source identities. Once present, the single
// serialized identity must match all three properties, including byte length.
fn pdf_pages(doc: const ycrdt::YDoc&, ns: const u8[:]) -> i64 {
    let source = ycrdt::named(ns,"pdf.source");
    let identities = ycrdt::named(ns,"pdf.source-identities");
    var count = 0;
    var identity = -1;
    for it,i in doc.items {
        if it.deleted { continue; }
        if ycrdt::belongs(it,source) { count++; }
        if ycrdt::belongs(it,identities) {
            if identity >= 0 || it.has_sub { return -1; }
            identity = i;
        }
    }
    if count != 3 { return -1; }
    let sha = pdf_string(doc,ycrdt::map_index(doc,source,"sha256"));
    if sha.len != 64 { return -1; }
    for b in sha {
        if !(b >= '0' && b <= '9') && !(b >= 'a' && b <= 'f') { return -1; }
    }
    let pages = pdf_number(doc,ycrdt::map_index(doc,source,"pageCount"));
    let bytes = pdf_number(doc,ycrdt::map_index(doc,source,"byteLength"));
    if pages < 1 || pages > 1000000 || bytes < 1 || bytes > 4294967296 { return -1; }
    if identity >= 0 {
        let expected = str("{\"byteLength\":",bytes,",\"pageCount\":",pages,",\"sha256\":\"",sha,"\"}");
        if expected[..] != pdf_string(doc,identity) { return -1; }
    }
    return pages;
}

fn pdf_claim(doc: const ycrdt::YDoc&, c: PdfCollection&, i: i64) -> bool {
    let raw = pdf_string(doc,i);
    var decoded: u8[>..] = [];
    var nodes: json::Node[>..] = [];
    let claim,err = json::parse(raw,nodes,decoded);
    if err.len > 0 || !session_members(claim,"fingerprint id kind") { return false; }
    let kind = session_text(claim,"kind");
    let id = session_text(claim,"id");
    let fp = session_text(claim,"fingerprint");
    if !pdf_identifier(id) || fp.len == 0 { return false; }
    var expected: u8[>..] = [];
    expected.append("{\"fingerprint\":");
    json::format_string(expected,fp);
    expected.append(",\"id\":");
    json::format_string(expected,id);
    expected.append(",\"kind\":");
    json::format_string(expected,kind);
    expected.push('}');
    if expected[..] != raw { return false; }
    var body: u8[>..] = [];
    var tree: json::Node[>..] = [];
    let root,e = json::parse(fp,tree,body);
    if e.len > 0 { return false; }
    if kind != "annotation" {
        return kind == "redaction" || kind == "review-decision" || kind == "page-operation" || kind == "signature-placement";
    }
    let rec = pdf_lookup(c,-1,id);
    if rec < 0 { return true; }
    if c.props[rec].claim >= 0 { return raw == pdf_string(doc,c.props[rec].claim); }
    let source = pdf_string(doc,pdf_leaf(c,rec,"source"));
    let page = pdf_number(doc,pdf_leaf(c,rec,"pageIndex"));
    if session_text(root,"id") != id || session_text(root,"source") != source ||
       j_i64(json::member(root,"pageIndex"),-1) != page { return false; }
    let annotation = pdf_lookup(c,rec,"annotation");
    if annotation < 0 { return false; }
    let typ = pdf_number(doc,pdf_leaf(c,annotation,"type"));
    let claimed = json::member(root,"type");
    let nested = json::member(json::member(root,"annotation"),"type");
    if claimed || nested || source == "created" {
        if j_i64(if claimed { claimed } else { nested },-1) != typ { return false; }
    }
    c.props[rec].claim = i;
    return true;
}

fn pdf_annotations(doc: const ycrdt::YDoc&, ns: const u8[:], pages: i64, c: PdfCollection&) -> bool {
    if !pdf_records(doc,ns,false,c) { return false; }
    let claims = ycrdt::named(ns,"pdf.record-claims");
    for it,i in doc.items {
        if !it.deleted && ycrdt::belongs(it,claims) && (it.has_sub || !pdf_claim(doc,c,i)) { return false; }
    }
    for rec in c.order {
        var child = c.props[rec].first;
        while child >= 0 {
            let name = pdf_name(c,child);
            if name != "annotation" && name != "pageIndex" && name != "source" && name != "id" && name != "deleted" { return false; }
            if name == "deleted" && (c.props[child].object || doc.items[c.props[child].item].any_kind != 120) { return false; }
            child = c.props[child].next;
        }
        let ann = pdf_lookup(c,rec,"annotation");
        if c.props[rec].claim < 0 || ann < 0 || !c.props[ann].object { return false; }
        let page = pdf_number(doc,pdf_leaf(c,rec,"pageIndex"));
        let source = pdf_string(doc,pdf_leaf(c,rec,"source"));
        let typ = pdf_number(doc,pdf_leaf(c,ann,"type"));
        if source != "base" && source != "created" { return false; }
        if page < 0 || page >= pages || page != pdf_number(doc,pdf_leaf(c,ann,"pageIndex")) ||
           pdf_name(c,rec) != pdf_string(doc,pdf_leaf(c,ann,"id")) { return false; }
        if typ != 3 && typ != 9 && typ != 10 && typ != 12 && typ != 15 { return false; }
    }
    return true;
}

recursive fn pdf_write_object(doc: const ycrdt::YDoc&, c: const PdfCollection&, root: i64, out: u8[>..]&) -> bool {
    out.push('{');
    var child = c.props[root].first;
    while child >= 0 {
        let p = c.props[child];
        json::format_key(out,pdf_name(c,child));
        if p.object {
            if !pdf_write_object(doc,c,child,out) { return false; }
        } else if !ycrdt::any_json(doc,doc.items[p.item],out) { return false; }
        child = p.next;
        if child >= 0 { out.push(','); }
    }
    out.push('}');
    return true;
}
