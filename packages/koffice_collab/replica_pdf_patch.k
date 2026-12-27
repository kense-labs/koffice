// PDF records store one map entry per primitive, array or object marker.
// Paths and record IDs are independently JSON encoded by the browser.
namespace collab;
import std;
import json;
import .crdt;
import .containers;
import .replica;
import .replica_value;
import .markdown_mutation;
import .replica_pdf;

fn pdf_object(node: json::Node?) -> bool {
    guard node else { return false; }
    match node.val { Obj => { return true; }, _ => { return false; }, }
}

fn pdf_record_key(id: const u8[:], path: const u8[:], object: bool) -> u8[>..] {
    let inner = str(if object { "[\"object\"," } else { "[\"value\"," },path,"]");
    var key: u8[>..] = [];
    key.push('[');
    json::format_string(key,id);
    key.push(',');
    json::format_string(key,inner[..]);
    key.push(']');
    return key;
}

struct PdfPatch {
    items: i64,
    work: i64 = MAX_MESSAGE,
    bytes: i64 = MAX_MESSAGE,
    write: bool = false,
}

recursive fn pdf_patch(doc: ycrdt::YDoc&, fields: ycrdt::Container, id: const u8[:], path: u8[>..]&,
                       old: json::Node?, live: json::Node?, next: json::Node?, yes: json::Node?,
                       plan: PdfPatch&) -> const u8[:] {
    if json_equal(old,next) || json_equal(live,next) { return ""; }
    let was_object = pdf_object(old);
    let is_object = pdf_object(next);
    let merging = was_object && is_object && pdf_object(live);
    if !merging && !json_equal(old,live) { return MATCH_CONFLICT; }
    if !merging && path.len > 0 {
        if !plan.write {
            plan.work -= plan.items;
            plan.items++;
            plan.bytes -= 2*(path.len+id.len)+32;
            if plan.work < 0 || plan.bytes < 0 { return MUTATION_TOO_LARGE; }
        } else {
            if old && (!next || was_object != is_object) {
                let key = pdf_record_key(id,path[..],was_object);
                if !ycrdt::map_delete(doc,fields,key[..]) { return PDF_INVALID; }
            }
            if next {
                let key = pdf_record_key(id,path[..],is_object);
                if !ycrdt::map_json(doc,fields,key[..],if is_object { yes } else { next }) { return INVALID_MUTATION; }
            }
        }
    }
    if was_object && old {
        json::each(old) { field =>
            if !merging || !json::member(next,field.key) {
                let begin = path.len;
                if begin > 0 { path.push(','); }
                json::format_string(path,field.key);
                let issue = pdf_patch(doc,fields,id,path,field,json::member(live,field.key),null,yes,plan);
                if issue.len > 0 { return issue; }
                path.resize(begin,0);
            }
        }
    }
    if is_object && next {
        json::each(next) { field =>
            let begin = path.len;
            if begin > 0 { path.push(','); }
            json::format_string(path,field.key);
            let expected = if merging { json::member(old,field.key) } else { null };
            let actual = if merging { json::member(live,field.key) } else { null };
            let issue = pdf_patch(doc,fields,id,path,expected,actual,field,yes,plan);
            if issue.len > 0 { return issue; }
            path.resize(begin,0);
        }
    }
    return "";
}

fn pdf_apply_fields(doc: ycrdt::YDoc&, fields: ycrdt::Container, id: const u8[:], root: const u8[:],
                    old: json::Node?, live: json::Node?, next: json::Node?) -> const u8[:] {
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let yes,_ = json::parse("true",nodes,buf);
    var path: u8[>..] = [];
    if root.len > 0 { json::format_string(path,root); }
    var plan = PdfPatch { items:doc.items.len,.. };
    let issue = pdf_patch(doc,fields,id,path,old,live,next,yes,plan);
    if issue.len > 0 { return issue; }
    plan.write = true;
    return pdf_patch(doc,fields,id,path,old,live,next,yes,plan);
}

fn pdf_append_record(doc: ycrdt::YDoc&, ns: const u8[:], collection: const u8[:], id: const u8[:],
                     record: json::Node?, claim: const u8[:]) -> const u8[:] {
    let name = str("pdf.",collection);
    let fields = ycrdt::named(ns,str(name[..],".fields")[..]);
    let presence = ycrdt::named(ns,str(name[..],".presence")[..]);
    let order = ycrdt::named(ns,str(name[..],".order")[..]);
    let issue = pdf_apply_fields(doc,fields,id,"",null,null,record);
    if issue.len > 0 { return issue; }
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let yes,_ = json::parse("true",nodes,buf);
    if !ycrdt::map_json(doc,presence,id,yes) || !ycrdt::array_push(doc,order,id) { return PDF_INVALID; }
    if claim.len > 0 && !ycrdt::array_push(doc,ycrdt::named(ns,"pdf.record-claims"),claim) { return PDF_INVALID; }
    return "";
}
