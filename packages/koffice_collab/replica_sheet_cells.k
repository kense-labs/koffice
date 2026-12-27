namespace collab;
import std;
import json;
import .crdt;
import .yjs_v1;
import .replica;
import .markdown_mutation;
import .replica_sheet;
import .replica_sheet_patch;
import .replica_sheet_text;

struct SheetCell {
    pos: i64,
    begin: i64 = 0,
    end: i64 = 0,
    overlay: i64 = -1,
}

root struct SheetData {
    record: ycrdt::Container = ycrdt::Container { .. },
    fields: ycrdt::Container = ycrdt::Container { .. },
    presence: ycrdt::Container = ycrdt::Container { .. },
    texts: ycrdt::Container = ycrdt::Container { .. },
    rows: ycrdt::Container = ycrdt::Container { .. },
    mode: i64 = 0,
    extended: bool = false,
    lengths: i64[>..] = [],
    cells: SheetCell[>..] = [],
    bytes: u8[>..] = [],
}

struct SheetLeaf {
    pos: i64,
    begin: i64,
    key: i64,
    end: i64,
    item: i64,
    object: bool,
}

fn sheet_coordinate(row: i64, col: i64) -> bool {
    return row >= 0 && col >= 0 && row < SHEET_ROWS && col < SHEET_COLS;
}

fn sheet_field_name(key: const u8[:]) -> bool {
    return key.len > 0 && key != "__proto__" && key != "prototype" && key != "constructor";
}

fn sheet_field_key(pos: i64, path: const u8[:], object: bool) -> u8[>..] {
    let field = str(if object { "[\"object\"," } else { "[\"value\"," },path,"]");
    // Table records use the same paths without a cell coordinate wrapper.
    var key: u8[>..] = [];
    if pos < 0 { key.append(field[..]); return key; }
    format(key,"[",pos/SHEET_COLS,",",pos%SHEET_COLS,",");
    json::format_string(key,field[..]);
    key.push(']');
    return key;
}

// A cell key contains a second JSON string for the path. Check the canonical
// form so a later update cannot write a second spelling of the same field.
fn sheet_leaf(key: const u8[:], item: i64, paths: u8[>..]&, leaves: SheetLeaf[>..]&) -> bool {
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let triple,err = json::parse(key,nodes,buf);
    guard triple else { return false; }
    match triple.val { Arr a => { if a.count != 3 { return false; } }, _ => { return false; }, }
    let a = triple.first;
    guard a else { return false; }
    let b = a.next;
    guard b else { return false; }
    let row,ok = json::as_i64(a);
    let col,valid = json::as_i64(b);
    let raw,text = json::as_string(b.next);
    if !ok || !valid || !text || !sheet_coordinate(row,col) { return false; }
    return sheet_flat_leaf(raw,key,row*SHEET_COLS+col,item,paths,leaves);
}

fn sheet_flat_leaf(raw: const u8[:], key: const u8[:], pos: i64, item: i64,
                   paths: u8[>..]&, leaves: SheetLeaf[>..]&) -> bool {
    var parts: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let field,issue = json::parse(raw,parts,decoded);
    guard field else { return false; }
    match field.val { Arr count => { if count.count < 2 || count.count > 129 { return false; } }, _ => { return false; }, }
    let head = field.first;
    guard head else { return false; }
    let kind,_ = json::as_string(head);
    if kind != "value" && kind != "object" { return false; }
    let start = paths.len;
    var last = start;
    var part = head.next;
    while part {
        let key_text,is_text = json::as_string(part);
        if !is_text || !sheet_field_name(key_text) { return false; }
        if paths.len > start { paths.push(','); }
        last = paths.len;
        json::format_string(paths,key_text);
        part .= part.next;
    }
    if key != sheet_field_key(pos,paths[start..],kind == "object")[..] { return false; }
    leaves.push(SheetLeaf { pos: pos, begin: start, key: last, end: paths.len, item: item, object: kind == "object" });
    return true;
}

fn sheet_position(key: const u8[:]) -> i64 {
    let split_at = find(key,":");
    if split_at <= 0 { return -1; }
    let r,rok = parse_int(key[..split_at]);
    let c,cok = parse_int(key[split_at+1..]);
    if !rok || !cok || !sheet_coordinate(r,c) || key != str(r,":",c)[..] { return -1; }
    return r*SHEET_COLS+c;
}

fn sheet_data(doc: const ycrdt::YDoc&, idx: i64, data: SheetData&) -> const u8[:] {
    if !sheet_type(doc,idx,1) { return SHEET_INVALID; }
    let record = ycrdt::child(doc.items[idx]);
    let id = ycrdt::map_index(doc,record,"id");
    let fields = ycrdt::map_index(doc,record,"cells");
    let presence = ycrdt::map_index(doc,record,"cellPresence");
    let lengths = ycrdt::map_index(doc,record,"dataRowLengths");
    let mode = ycrdt::map_index(doc,record,"cellMode");
    let texts = ycrdt::map_index(doc,record,"cellText");
    if id < 0 || sheet_string(doc,doc.items[id]) != sheet_key(doc,idx) ||
       !sheet_type(doc,fields,1) || !sheet_type(doc,presence,1) || !sheet_type(doc,lengths,0) ||
       (texts >= 0 && !sheet_type(doc,texts,1)) { return SHEET_INVALID; }
    if mode >= 0 {
        let name = sheet_string(doc,doc.items[mode]);
        if name == "data" { data.mode = 1; }
        else if name == "celldata" { data.mode = 2; }
        else { return SHEET_INVALID; }
    }
    data.record = record;
    data.fields = ycrdt::child(doc.items[fields]);
    data.presence = ycrdt::child(doc.items[presence]);
    data.rows = ycrdt::child(doc.items[lengths]);
    var paths: u8[>..] = [];
    var leaves: SheetLeaf[>..] = [];
    var size = 0;
    for it,i in doc.items {
        if it.deleted { continue; }
        if ycrdt::belongs(it,data.presence) {
            let pos = sheet_position(sheet_key(doc,i));
            if !it.has_sub || it.tag != yjs::TAG_ANY || it.any_kind != 120 || pos < 0 { return SHEET_INVALID; }
            data.cells.push(SheetCell { pos: pos, .. });
        } else if ycrdt::belongs(it,data.fields) {
            if !it.has_sub || it.tag != yjs::TAG_ANY || !sheet_leaf(sheet_key(doc,i),i,paths,leaves) { return SHEET_INVALID; }
        } else if ycrdt::belongs(it,data.rows) {
            if data.mode != 1 || it.has_sub || it.tag != yjs::TAG_ANY || it.any_kind != 125 ||
               it.int_val < 0 || it.int_val > SHEET_COLS { return SHEET_INVALID; }
            size += it.int_val;
            data.lengths.push(it.int_val);
        }
    }
    if data.cells.len > SHEET_CELLS || (data.mode == 0 && data.cells.len != 0) ||
       data.lengths.len > SHEET_ROWS || size > SHEET_CELLS { return SHEET_INVALID; }
    sort(data.cells[..]) { a,b => a.pos < b.pos }
    if texts >= 0 {
        data.texts = ycrdt::child(doc.items[texts]);
        let issue = sheet_text_positions(doc,data);
        if issue.len > 0 { return issue; }
    }
    sort(leaves[..]) { a,b => a.pos < b.pos || (a.pos == b.pos && compare(paths[a.begin..a.end],paths[b.begin..b.end]) < 0) }
    var cursor = 0;
    for i in data.cells.len {
        let pos = data.cells[i].pos;
        if i > 0 && data.cells[i-1].pos == pos { return SHEET_INVALID; }
        if data.mode == 1 && (pos/SHEET_COLS >= data.lengths.len || pos%SHEET_COLS >= data.lengths[pos/SHEET_COLS]) {
            return SHEET_INVALID;
        }
        let first = cursor;
        while cursor < leaves.len && leaves[cursor].pos == pos { cursor++; }
        let begin = data.bytes.len;
        var at = first;
        let overlay = data.cells[i].overlay;
        var plain: u8[>..] = [];
        if overlay >= 0 && !ycrdt::text_read(doc,ycrdt::child(doc.items[overlay]),plain) { return SHEET_INVALID; }
        if !sheet_object(doc,leaves[..cursor],paths[..],at,"",data.bytes,overlay >= 0,plain[..]) || at != cursor {
            return SHEET_INVALID;
        }
        if data.bytes.len-begin > 8388608 || data.bytes.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
        data.cells[i].begin = begin;
        data.cells[i].end = data.bytes.len;
    }
    if cursor != leaves.len { return SHEET_INVALID; }
    return "";
}

recursive fn sheet_object(doc: const ycrdt::YDoc&, leaves: const SheetLeaf[:], paths: const u8[:],
                          at: i64&, parent: const u8[:], out: u8[>..]&,
                          overlay: bool = false, plain: const u8[:] = "") -> bool {
    var value = false;
    var display = false;
    out.push('{');
    let first = at;
    while at < leaves.len {
        let f = leaves[at];
        let path = paths[f.begin..f.end];
        if parent.len > 0 && (!starts_with(path,parent) || path.len <= parent.len || path[parent.len] != ',') { break; }
        if f.key-f.begin != parent.len+(if parent.len == 0 { 0 } else { 1 }) { return false; }
        if at > first {
            let prev = leaves[at-1];
            if paths[prev.begin..prev.end] == path { return false; }
            out.push(',');
        }
        out.append(paths[f.key..f.end]);
        out.push(':');
        at++;
        if overlay && path == "\"f\"" { return false; }
        if overlay && (path == "\"v\"" || path == "\"m\"") {
            if doc.items[f.item].any_kind != 119 { return false; }
            if path == "\"v\"" { value = true; } else { display = true; }
            json::format_string(out,plain);
        } else if f.object {
            if doc.items[f.item].any_kind != 120 || !sheet_object(doc,leaves,paths,at,path,out) { return false; }
        } else {
            let start = out.len;
            let kind = doc.items[f.item].any_kind;
            // A map-valued leaf has no child field keys to patch safely.
            if kind == 118 || !ycrdt::any_json(doc,doc.items[f.item],out) { return false; }
            if kind == 117 {
                var nodes: json::Node[>..] = [];
                var decoded: u8[>..] = [];
                let compound,issue = json::parse(out[start..],nodes,decoded);
                var work = SheetWork { items: 0, .. };
                if issue.len > 0 || !sheet_keys(compound,work) { return false; }
            }
        }
    }
    if overlay && !value {
        if at > first { out.push(','); }
        json::format_key(out,"v"); json::format_string(out,plain);
    }
    if overlay && !display {
        out.push(',');
        json::format_key(out,"m"); json::format_string(out,plain);
    }
    out.push('}');
    return true;
}
