// Canonical logical state for collaboration inspection. Empty protocol
// roots count even when they have no item in an UpdateV1 frame. Visible
// content has a separate digest from the bytes of an individual delta.
namespace collab;
import std;
import json;
import binary;
import .replica;
import .containers;
import .crdt;
import .yjs_v1;

struct OfficeRoot {
    name: u8[..160] = "",
    kind: i64 = -1,
}

root struct StateIndex {
    roots: OfficeRoot[>..] = [],
    heads: i64[>..] = [],
    links: i64[>..] = [],
}

fn add_roots(state: StateIndex&, ns: const u8[:], kind: i64, suffixes: const u8[:]) {
    for suffix in split(suffixes,' ') {
        var entry = OfficeRoot { kind:kind,.. };
        entry.name.append(ns);
        entry.name.push('.');
        entry.name.append(suffix);
        state.roots.push(entry);
    }
}

fn office_roots(state: StateIndex&, ns: const u8[:], kind: const u8[:]) {
    add_roots(state,ns,1,"metadata");
    add_roots(state,ns,0,"bootstrap.initializers");
    if kind == "markdown" {
        add_roots(state,ns,2,"markdown.source");
    } else if kind == "document" {
        add_roots(state,ns,4,"document.content");
        add_roots(state,ns,1,"document.options document.comments document.change-decisions document.bibliography document.bibliography.sources");
        add_roots(state,ns,0,"document.comment-order document.change-decision-order document.bibliography.source-order document.record-claims");
    } else if kind == "spreadsheet" {
        add_roots(state,ns,1,"spreadsheet.options spreadsheet.sheets spreadsheet.named-ranges spreadsheet.print-areas spreadsheet.print-titles spreadsheet.page-breaks spreadsheet.page-setups");
        add_roots(state,ns,0,"spreadsheet.sheet-order spreadsheet.named-range-order spreadsheet.record-claims");
    } else if kind == "presentation" {
        add_roots(state,ns,1,"presentation.options presentation.slides presentation.masters presentation.layouts");
        add_roots(state,ns,0,"presentation.slide-order presentation.master-order presentation.layout-order presentation.record-claims");
    } else if kind == "pdf" {
        add_roots(state,ns,1,"pdf.source");
        add_roots(state,ns,0,"pdf.source-identities pdf.record-claims");
        for collection in split("annotations form-values signature-placements redaction-proposals page-operations review-decisions",' ') {
            let prefix = str(ns,".pdf.",collection);
            add_roots(state,prefix[..],1,"presence fields");
            add_roots(state,prefix[..],0,"order");
        }
    }
}

fn state_bucket(name: const u8[:], client: i64, clock: i64, n: i64) -> i64 {
    if client < 0 { return (hash(name)%(n as u64)) as i64; }
    return (client%n+clock%n)%n;
}

fn index_state(doc: const ycrdt::YDoc&, ns: const u8[:], kind: const u8[:], state: StateIndex&) {
    office_roots(state,ns,kind);
    let n = doc.items.len+1;
    state.heads.resize(n,-1);
    state.links.resize(doc.items.len,-1);
    var names: i64[>..] = [];
    var i = doc.items.len;
    while i > 0 {
        i--;
        let it = doc.items[i];
        if it.tag == yjs::TAG_GC { continue; }
        if it.parent_client < 0 && it.parent_name.len > 0 { names.push(i); }
        let slot = state_bucket(it.parent_name[..],it.parent_client,it.parent_clock,n);
        state.links[i] = state.heads[slot];
        state.heads[slot] = i;
    }
    let registered = state.roots.len;
    sort(names[..]) { a,b => compare(doc.items[a].parent_name[..],doc.items[b].parent_name[..]) < 0 }
    for index,j in names {
        let name = doc.items[index].parent_name[..];
        if j > 0 && doc.items[names[j-1]].parent_name[..] == name { continue; }
        var known = false;
        for k in registered {
            if state.roots[k].name[..] == name { known = true; break; }
        }
        if known { continue; }
        var extra = OfficeRoot { .. };
        extra.name.append(name);
        state.roots.push(extra);
    }
    sort(state.roots[..]) { a,b => compare(a.name[..],b.name[..]) < 0 }
}

fn state_children(doc: const ycrdt::YDoc&, index: const StateIndex&, owner: ycrdt::Container,
                  attrs: i64[>..]&, sequence: i64[>..]&) {
    let slot = state_bucket(owner.name[..],owner.client,owner.clock,index.heads.len);
    var i = index.heads[slot];
    while i >= 0 {
        let it = doc.items[i];
        if ycrdt::belongs(it,owner) {
            if it.has_sub { attrs.push(i); }
            else if !it.deleted { sequence.push(i); }
        }
        i = index.links[i];
    }
    sort(attrs[..]) { a,b =>
        let cmp = compare(ycrdt::map_key(doc,doc.items[a]),ycrdt::map_key(doc,doc.items[b]));
        cmp < 0 || (cmp == 0 && a > b)
    }
    // A map key resolves to the last integrated item, including a deletion.
    var count = 0;
    for j in attrs.len {
        let current = doc.items[attrs[j]];
        if j > 0 && ycrdt::map_key(doc,current) == ycrdt::map_key(doc,doc.items[attrs[j-1]]) { continue; }
        if !current.deleted { attrs[count] = attrs[j]; count++; }
    }
    attrs.resize(count,0);
}

fn state_number(out: u8[>..]&, value: f64) {
    out.push(4);
    binary::write_f64le(out,if value == 0.0 { 0.0 } else { value });
}

struct ValueRange {
    start: i64 = 0,
    key_start: i64 = 0,
    key_end: i64 = 0,
    end: i64 = 0,
}

fn sort_state_values(out: u8[>..]&, entries: ValueRange[>..]&, base: i64, count: i64, mark: i64) {
    if count < 2 { return; }
    sort(entries[base..base+count]) { a,b => compare(out[a.key_start..a.key_end],out[b.key_start..b.key_end]) < 0 }
    var ordered: u8[>..] = [];
    for part in entries[base..base+count] { ordered.append(out[part.start..part.end]); }
    for v,i in ordered { out[mark+i] = v; }
}

recursive fn state_value(value: json::Node?, out: u8[>..]&, depth: i64, entries: ValueRange[>..]&) -> bool {
    guard value else { return false; }
    if depth > 64 || out.len > MAX_MESSAGE { return false; }
    match value.val {
        Null => { out.push(0); },
        Bool b => { out.push(if b.v { 3 } else { 2 }); },
        Str s => { out.push(6); yjs::write_var_bytes(out,s.s); },
        Int n => { state_number(out,n.v); },
        Num n => { state_number(out,n.v); },
        Arr a => {
            out.push(8);
            yjs::write_var_uint(out,a.count);
            var part = value.first;
            while part {
                if !state_value(part,out,depth+1,entries) { return false; }
                part .= part.next;
            }
        },
        Obj obj => {
            out.push(9);
            yjs::write_var_uint(out,obj.count);
            let mark = out.len;
            let base = entries.len;
            for _ in obj.count { entries.push(ValueRange { .. }); }
            var field = value.first;
            var slot = base;
            while field {
                let start = out.len;
                yjs::write_var_bytes(out,field.key);
                let end = out.len;
                if !state_value(field,out,depth+1,entries) { return false; }
                entries[slot] = ValueRange { start:start,key_start:end-field.key.len,key_end:end,end:out.len };
                slot++;
                field .= field.next;
            }
            sort_state_values(out,entries,base,obj.count,mark);
        },
    }
    return true;
}

fn state_json(raw: const u8[:], out: u8[>..]&) -> bool {
    var nodes: json::Node[>..] = [];
    var pool: u8[>..] = [];
    let root,issue = json::parse(raw,nodes,pool);
    var entries: ValueRange[>..] = [];
    return issue.len == 0 && state_value(root,out,0,entries);
}

fn state_any(doc: const ycrdt::YDoc&, it: ycrdt::YItem, out: u8[>..]&) -> bool {
    if it.tag == yjs::TAG_EMBED { return state_json(doc.val_pool[it.val_off..it.val_off+it.val_len],out); }
    if it.tag != yjs::TAG_ANY { return false; }
    if it.any_kind == 126 { out.push(0); }
    else if it.any_kind == 127 { out.push(1); }
    else if it.any_kind == 121 { out.push(2); }
    else if it.any_kind == 120 { out.push(3); }
    else if it.any_kind == 125 { state_number(out,it.int_val); }
    else if it.any_kind == 119 {
        out.push(6);
        yjs::write_var_bytes(out,doc.val_pool[it.val_off..it.val_off+it.val_len]);
    } else {
        var data: u8[>..] = [];
        return ycrdt::any_json(doc,it,data) && state_json(data[..],out);
    }
    return true;
}

fn text_attributes(doc: const ycrdt::YDoc&, active: i64[>..]&, out: u8[>..]&) -> bool {
    if active.len == 0 { out.push(0); return true; }
    out.push(1);
    sort(active[..]) { a,b => compare(ycrdt::map_key(doc,doc.items[a]),ycrdt::map_key(doc,doc.items[b])) < 0 }
    yjs::write_var_uint(out,active.len);
    for i in active {
        let it = doc.items[i];
        yjs::write_var_bytes(out,ycrdt::map_key(doc,it));
        if !state_json(doc.val_pool[it.val_off..it.val_off+it.val_len],out) { return false; }
    }
    return true;
}

fn state_xml_text(doc: const ycrdt::YDoc&, items: const i64[:], out: u8[>..]&) -> bool {
    var active: i64[>..] = [];
    var chunks: u8[>..] = [];
    var text: u8[>..] = [];
    var count = 0;
    var work = MAX_MESSAGE;
    for index in items {
        let it = doc.items[index];
        let data = doc.val_pool[it.val_off..it.val_off+it.val_len];
        if it.tag == yjs::TAG_STRING { text.append(data); continue; }
        if text.len > 0 {
            chunks.push(0);
            chunks.push(6);
            yjs::write_var_bytes(chunks,text[..]);
            text.clear();
            if !text_attributes(doc,active,chunks) { return false; }
            count++;
        }
        if it.tag == yjs::TAG_FORMAT {
            work -= active.len;
            if work < 0 { return false; }
            let key = ycrdt::map_key(doc,it);
            for old,j in active {
                if ycrdt::map_key(doc,doc.items[old]) == key {
                    active[j] = active[active.len-1];
                    active.pop();
                    break;
                }
            }
            if trim(data) != "null" { active.push(index); }
        } else {
            chunks.push(0);
            if !state_any(doc,it,chunks) || !text_attributes(doc,active,chunks) { return false; }
            count++;
        }
        if chunks.len > MAX_MESSAGE { return false; }
    }
    if text.len > 0 {
        chunks.push(0);
        chunks.push(6);
        yjs::write_var_bytes(chunks,text[..]);
        if !text_attributes(doc,active,chunks) { return false; }
        count++;
    }
    yjs::write_var_uint(out,count);
    out.append(chunks[..]);
    return true;
}

fn branch_members(doc: const ycrdt::YDoc&, index: const StateIndex&, owner: ycrdt::Container,
                  order: i64[>..]&) -> i64 {
    var attrs: i64[>..] = [];
    var items: i64[>..] = [];
    state_children(doc,index,owner,attrs,items);
    order.append(attrs[..]);
    let split_at = order.len;
    order.append(items[..]);
    return split_at;
}

// XML children and attributes carry an Out type tag. Y.Map and Y.Array
// instead serialize their children as recursively tagged JSON-like values.
recursive fn state_branch(doc: const ycrdt::YDoc&, index: const StateIndex&, owner: ycrdt::Container,
                          kind: i64, node: i64, tagged: bool, depth: i64, order: i64[>..]&, out: u8[>..]&) -> bool {
    if depth > 64 || out.len > MAX_MESSAGE { return false; }
    if kind < 0 {
        if node < 0 { out.push(9); out.push(1); return true; }
        if tagged { out.push(0); }
        return state_any(doc,doc.items[node],out);
    }
    if tagged {
        if kind == 0 { out.push(2); }
        else if kind == 1 { out.push(3); }
        else if kind == 2 { out.push(1); }
        else if kind == 3 { out.push(4); }
        else if kind == 4 { out.push(5); }
        else if kind == 6 { out.push(6); }
        else { return false; }
    }
    let begin = order.len;
    let split_at = branch_members(doc,index,owner,order);
    let end = order.len;
    if kind == 2 {
        var text: u8[>..] = [];
        for slot in split_at..end {
            let i = order[slot];
            let it = doc.items[i];
            if it.tag == yjs::TAG_STRING { text.append(doc.val_pool[it.val_off..it.val_off+it.val_len]); }
        }
        out.push(6);
        yjs::write_var_bytes(out,text[..]);
        return true;
    }
    if kind == 3 {
        let it = doc.items[node];
        yjs::write_var_bytes(out,doc.val_pool[it.val_off..it.val_off+it.val_len]);
    }
    if kind == 1 || kind == 3 || kind == 6 {
        if kind == 1 { out.push(9); }
        yjs::write_var_uint(out,split_at-begin);
        for slot in begin..split_at {
            let i = order[slot];
            let it = doc.items[i];
            yjs::write_var_bytes(out,ycrdt::map_key(doc,it));
            if !state_branch(doc,index,ycrdt::child(it),it.type_kind,i,kind != 1,depth+1,order,out) { return false; }
        }
        if kind == 1 { return true; }
    }
    if kind == 6 { return state_xml_text(doc,order[split_at..end],out); }
    if kind == 0 { out.push(8); }
    yjs::write_var_uint(out,end-split_at);
    for slot in split_at..end {
        let i = order[slot];
        let it = doc.items[i];
        if !state_branch(doc,index,ycrdt::child(it),it.type_kind,i,kind != 0,depth+1,order,out) { return false; }
    }
    return true;
}

fn document_state_hash(doc: const ycrdt::YDoc&, state: const StateIndex&, sv: const u8[:],
                       digest: u8[>..]&) -> bool {
    var bytes = str("aster.office.document-state.v1");
    bytes.push(0);
    yjs::write_var_bytes(bytes,sv);
    yjs::write_var_uint(bytes,state.roots.len);
    var order: i64[>..] = [];
    for entry in state.roots {
        yjs::write_var_bytes(bytes,entry.name[..]);
        var owner = ycrdt::Container { .. };
        // Registered names longer than the v1 adapter can admit have no
        // live items, but still participate as empty protocol roots.
        if entry.name.len <= 96 { owner.name.append(entry.name[..]); }
        if !state_branch(doc,state,owner,entry.kind,-1,true,0,order,bytes) { return false; }
    }
    digest.append(sha256_hex_bytes(bytes[..])[..]);
    return true;
}
