// The browser stores independent leaves under [recordId, JSON([kind, ...path])].
// Build an index over the live leaves so ordering, projection and edits agree.
namespace collab;
import std;
import json;
import koffice_grapheme;
import .crdt;
import .containers;
import .yjs_v1;

struct PdfProperty {
    off: i64,
    len: i64,
    parent: i64,
    first: i64 = -1,
    next: i64 = -1,
    chain: i64 = -1,
    item: i64 = -1,
    object: bool = false,
    claim: i64 = -1,
    decided: bool = false,
}

root struct PdfCollection {
    keys: u8[>..] = [],
    props: PdfProperty[>..] = [],
    buckets: i64[>..] = [],
    order: i64[>..] = [],
}

fn pdf_identifier(id: const u8[:]) -> bool {
    return record_identifier(id,512);
}

fn pdf_string(d: const ycrdt::YDoc&, i: i64) -> const u8[:] {
    if i < 0 { return ""; }
    let it = d.items[i];
    if it.tag != yjs::TAG_ANY || it.any_kind != 119 { return ""; }
    return d.val_pool[it.val_off..it.val_off+it.val_len];
}

fn pdf_number(d: const ycrdt::YDoc&, i: i64) -> i64 {
    if i < 0 || d.items[i].tag != yjs::TAG_ANY { return -1; }
    let it = d.items[i];
    if it.any_kind == 125 { return it.int_val; }
    if it.any_kind != 123 && it.any_kind != 124 { return -1; }
    var raw: u8[>..] = [];
    if !ycrdt::any_json(d,it,raw) { return -1; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root,err = json::parse(raw[..],nodes,decoded);
    if err.len > 0 { return -1; }
    let n,ok = json::as_f64(root);
    if !ok || n < 0.0 || n > 4294967296.0 || (n as i64) != n { return -1; }
    return n as i64;
}

fn pdf_name(c: const PdfCollection&, i: i64) -> const u8[:] {
    let p = c.props[i];
    return c.keys[p.off..p.off+p.len];
}

fn pdf_slot(c: const PdfCollection&, parent: i64, name: const u8[:]) -> i64 {
    let slot = (hash(name) % (c.buckets.len as u64)) as i64;
    return (slot+parent+1)%c.buckets.len;
}

fn pdf_lookup(c: const PdfCollection&, parent: i64, name: const u8[:]) -> i64 {
    var p = c.buckets[pdf_slot(c,parent,name)];
    while p >= 0 {
        if c.props[p].parent == parent && pdf_name(c,p) == name { return p; }
        p = c.props[p].chain;
    }
    return -1;
}

fn pdf_intern(c: PdfCollection&, parent: i64, name: const u8[:]) -> i64 {
    let prior = pdf_lookup(c,parent,name);
    if prior >= 0 { return prior; }
    let slot = pdf_slot(c,parent,name);
    let i = c.props.len;
    c.props.push(PdfProperty { off: c.keys.len, len: name.len, parent: parent,
        next: if parent >= 0 { c.props[parent].first } else { -1 }, chain: c.buckets[slot], .. });
    c.keys.append(name);
    c.buckets[slot] = i;
    if parent >= 0 { c.props[parent].first = i; }
    return i;
}

fn pdf_leaf(c: const PdfCollection&, parent: i64, key: const u8[:]) -> i64 {
    let p = pdf_lookup(c,parent,key);
    if p < 0 || c.props[p].object { return -1; }
    return c.props[p].item;
}

fn pdf_field(c: PdfCollection&, encoded: const u8[:], index: i64, it: ycrdt::YItem, forms: bool) -> bool {
    var outer: json::Node[>..] = [];
    var raw: u8[>..] = [];
    let key,err = json::parse(encoded,outer,raw);
    guard key else { return false; }
    if err.len != 0 || outer.len != 3 { return false; }
    let id,ok_id = json::as_string(outer[1]);
    let path,ok_path = json::as_string(outer[2]);
    if !ok_id || !ok_path { return false; }
    var parent = pdf_lookup(c,-1,id);
    if parent < 0 { return false; }
    var inner: json::Node[>..] = [];
    var data: u8[>..] = [];
    let parts,err2 = json::parse(path,inner,data);
    guard parts else { return false; }
    if err2.len > 0 || inner.len < 3 || inner.len > 132 { return false; }
    let kind,_ = json::as_string(inner[1]);
    let obj = kind == "object";
    if obj && it.any_kind != 120 { return false; }
    if !obj && kind != "value" { return false; }
    if forms && (obj || inner.len != 3 || it.any_kind != 119) { return false; }
    var canonical: u8[>..] = [];
    canonical.push('[');
    json::format_string(canonical,kind);
    for i in 2..inner.len {
        let name,_ = json::as_string(inner[i]);
        if name.len == 0 || name == "__proto__" || name == "constructor" || name == "prototype" { return false; }
        if forms && name != "id" && name != "value" { return false; }
        canonical.push(',');
        json::format_string(canonical,name);
        parent = pdf_intern(c,parent,name);
    }
    canonical.push(']');
    if canonical[..] != path || c.props[parent].item >= 0 { return false; }
    canonical.clear();
    canonical.push('[');
    json::format_string(canonical,id);
    canonical.push(',');
    json::format_string(canonical,path);
    canonical.push(']');
    if canonical[..] != encoded { return false; }
    c.props[parent].item = index;
    c.props[parent].object = obj;
    return true;
}

fn pdf_records(d: const ycrdt::YDoc&, ns: const u8[:], forms: bool, c: PdfCollection&,
               collection: const u8[:] = "annotations") -> bool {
    let base = str("pdf.",if forms { "form-values" } else { collection });
    let order = ycrdt::named(ns,str(base[..],".order")[..]);
    let presence = ycrdt::named(ns,str(base[..],".presence")[..]);
    let fields = ycrdt::named(ns,str(base[..],".fields")[..]);
    c.buckets.resize(max(64,d.items.len),-1);
    for it,i in d.items {
        if it.deleted || !ycrdt::belongs(it,order) { continue; }
        let id = pdf_string(d,i);
        if it.has_sub || !pdf_identifier(id) { return false; }
        let before = c.props.len;
        let root = pdf_intern(c,-1,id);
        if root == before || forms { c.order.push(root); }
    }
    if c.props.len > 1000000 { return false; }
    for it,i in d.items {
        if it.deleted { continue; }
        if ycrdt::belongs(it,presence) {
            let root = pdf_lookup(c,-1,ycrdt::map_key(d,it));
            if root < 0 || !it.has_sub || it.tag != yjs::TAG_ANY || it.any_kind != 120 ||
                c.props[root].item >= 0 { return false; }
            c.props[root].item = i;
            c.props[root].object = true;
        } else if ycrdt::belongs(it,fields) {
            if !it.has_sub || it.tag != yjs::TAG_ANY || !pdf_field(c,ycrdt::map_key(d,it),i,it,forms) { return false; }
        }
    }
    for p,i in c.props {
        if p.item < 0 || (!p.object && p.first >= 0) { return false; }
        if p.parent >= 0 { continue; }
        if pdf_string(d,pdf_leaf(c,i,"id")) != pdf_name(c,i) { return false; }
        if forms && pdf_leaf(c,i,"value") < 0 { return false; }
    }
    return true;
}
