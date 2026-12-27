namespace collab;
import std;
import json;
import .crdt;
import .replica;
import .containers;
import .replica_presentation;
import .replica_presentation_json;
import .session_model;

// Older replicas contain no claims. When a claim exists its fingerprint
// identifies the original element type, not the mutable current text.
fn scene_claims(doc: const ycrdt::YDoc&, ns: const u8[:], work: i64&) -> bool {
    let claims = ycrdt::named(ns,"presentation.record-claims");
    var seen: i64[>..] = [];
    for it,i in doc.items {
        if it.deleted || !ycrdt::belongs(it,claims) { continue; }
        work -= doc.items.len;
        if work < 0 || it.has_sub { return false; }
        if seen.len == 0 { seen.resize(doc.items.len,-1); }
        let raw = scene_string(doc,i);
        var nodes: json::Node[>..] = [];
        var buf: u8[>..] = [];
        let node,err = json::parse(raw,nodes,buf);
        if err.len > 0 || !session_members(node,"containerId containerKind fingerprint id kind") { return false; }
        let container = session_text(node,"containerId");
        let kind = session_text(node,"containerKind");
        let id = session_text(node,"id");
        let fp = session_text(node,"fingerprint");
        if session_text(node,"kind") != "element" || !record_identifier(id,256) || !record_identifier(container,256) ||
           (kind != "slide" && kind != "master" && kind != "layout") || fp.len > SCENE_BYTES { return false; }
        var expected: u8[>..] = [];
        encode_scene_claim(kind,container,id,fp,expected);
        if raw != expected[..] { return false; }
        var fields: json::Node[>..] = [];
        var data: u8[>..] = [];
        let original,issue = json::parse(fp,fields,data);
        if issue.len > 0 || !scene_valid(original,id) || json::member(original,"tombstone") { return false; }
        var canonical: u8[>..] = [];
        if !scene_canonical(original,canonical) || canonical[..] != fp { return false; }
        let collection = str("presentation.",kind,"s");
        let page = ycrdt::map_index(doc,ycrdt::named(ns,collection[..]),container);
        if page < 0 { continue; }
        let elements = ycrdt::map_index(doc,ycrdt::child(doc.items[page]),"elements");
        if elements < 0 { return false; }
        let element = ycrdt::map_index(doc,ycrdt::child(doc.items[elements]),id);
        if element < 0 { continue; }
        let typ = ycrdt::map_index(doc,ycrdt::child(doc.items[element]),"type");
        if scene_string(doc,typ) != session_text(original,"type") { return false; }
        if seen[element] >= 0 && raw != scene_string(doc,seen[element]) { return false; }
        seen[element] = i;
    }
    return true;
}

fn encode_scene_claim(kind: const u8[:], container: const u8[:], id: const u8[:], fp: const u8[:], out: u8[>..]&) {
    out.append("{\"containerId\":");
    json::format_string(out,container);
    format(out,",\"containerKind\":\"",kind,"\",\"fingerprint\":");
    json::format_string(out,fp);
    out.append(",\"id\":");
    json::format_string(out,id);
    out.append(",\"kind\":\"element\"}");
}

fn scene_claim_exists(doc: const ycrdt::YDoc&, claims: ycrdt::Container, kind: const u8[:],
                      container: const u8[:], id: const u8[:], fp: const u8[:]) -> bool,bool {
    var exists = false;
    for it,i in doc.items {
        if it.deleted || !ycrdt::belongs(it,claims) { continue; }
        var nodes: json::Node[>..] = [];
        var buf: u8[>..] = [];
        let claim,err = json::parse(scene_string(doc,i),nodes,buf);
        if err.len > 0 { return false,false; }
        if session_text(claim,"containerId") != container || session_text(claim,"containerKind") != kind ||
           session_text(claim,"id") != id { continue; }
        if session_text(claim,"fingerprint") != fp { return false,false; }
        exists = true;
    }
    return exists,true;
}
