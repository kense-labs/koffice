// Flatten template data once into a bounded, sorted index. An explicit root
// key has priority over a path inferred from a nested object or array.
namespace office_text;
import std;
import json;
import koffice_grapheme;
import .named_identity;

const DATA_INVALID: const u8[:] = "use.office.template_data_invalid";
const DATA_LIMIT: const u8[:] = "use.office.template_data_limit";
const VALUE_INVALID: const u8[:] = "use.office.template_value_invalid";

struct TemplateEntry {
    start: i64, value: i64, end: i64, used: bool = false,
}

fn template_position(data: const Changes&, key: const u8[:]) -> i64, bool {
    var low = 0;
    var high = data.template_entries.len;
    while low < high {
        let mid = (low+high)/2;
        let item = data.template_entries[mid];
        let order = compare(data.template_pool[item.start..item.value],key);
        if order == 0 { return mid,true; }
        if order < 0 { low = mid+1; } else { high = mid; }
    }
    return low,false;
}

fn insert_template_value(data: Changes&, key: const u8[:], value: const u8[:]) -> bool {
    if key.len > 1024 { return false; }
    let pos,found = template_position(data,key);
    if found { return true; }
    if data.template_entries.len >= 10000 || data.template_pool.len+key.len+value.len > 16777216 { return false; }
    let start = data.template_pool.len;
    data.template_pool.append(key);
    data.template_pool.append(value);
    let entry = TemplateEntry { start:start,value:start+key.len,end:data.template_pool.len,.. };
    var i = data.template_entries.len;
    data.template_entries.push(entry);
    while i > pos {
        data.template_entries[i] = data.template_entries[i-1];
        i--;
    }
    data.template_entries[pos] = entry;
    return true;
}

fn write_template_keys(data: const Changes&, used_only: bool, out: u8[>..]&) {
    out.push('[');
    var comma = false;
    for item in data.template_entries {
        if used_only && !item.used { continue; }
        if comma { out.push(','); }
        json::format_string(out,data.template_pool[item.start..item.value]);
        comma = true;
    }
    out.push(']');
}

recursive fn template_json_text(node: const json::Node&, out: u8[>..]&, depth: i64) -> bool {
    var object = false;
    var group = false;
    match node.val {
        Null => { if depth > 0 { out.append("null"); } },
        Str s => { if depth == 0 { out.append(s.s); } else { json::format_string(out,s.s); } },
        Int n => { format(out,n.v); },
        Num n => { json::format_number(out,n.v); },
        Bool b => { json::format_bool(out,b.v); },
        Obj => { group = true; object = true; },
        Arr => { group = true; },
    }
    if group {
        if depth >= 64 { return false; }
        out.push(if object { '{' } else { '[' });
        var c = node.first;
        while c {
            if object { json::format_key(out,c.key); }
            if !template_json_text(c,out,depth+1) { return false; }
            c .= c.next;
            if c { out.push(','); }
        }
        out.push(if object { '}' } else { ']' });
    }
    return out.len <= 16777216;
}

fn store_template_value(child: const json::Node&, path: const u8[:], data: Changes&) -> bool {
    var text: u8[>..] = [];
    return template_json_text(child,text,0) && insert_template_value(data,path,text[..]);
}

recursive fn flatten_template(node: const json::Node&, depth: i64, prefix: const u8[:], data: Changes&) -> bool {
    var object = false;
    match node.val {
        Obj => { object = true; },
        Arr => {},
        _ => { return true; },
    }
    if depth > 64 { return false; }
    var child = node.first;
    var i = 0;
    while child {
        var path: u8[..1048] = [];
        if object && prefix.len+1+child.key.len > 1024 { return false; }
        path.append(prefix);
        if object { format(path,".",child.key); }
        else { format(path,"[",i,"]"); }
        if path.len > 1024 || !flatten_template(child,depth+1,path[..],data) { return false; }
        var array = false;
        match child.val { Arr => { array = true; }, _ => {}, }
        if !array && !store_template_value(child,path[..],data) { return false; }
        child .= child.next;
        i++;
    }
    return true;
}

// JSON objects retain the first position of a repeated key and the last
// value. Normalize before flattening so shadowed nested paths cannot leak.
struct TemplateMember { node: json::Node&, skip: bool = false }

fn normalize_members(node: json::Node&) {
    match node.val { Obj o => { if o.count < 2 { return; } }, _ => { return; }, }
    var members: TemplateMember[>..<] = [];
    var order: i64[>..] = [];
    json::each(node) { child =>
        order.push(members.len);
        members.push(TemplateMember { node:child,.. });
    };
    sort(order[..]) { a,b =>
        let cmp = compare(members[a].node.key,members[b].node.key);
        cmp < 0 || (cmp == 0 && a < b)
    }
    var dest = order[0];
    var kept = members.len;
    for i in order[1..] {
        let first .= members[dest].node;
        let last .= members[i].node;
        if first.key != last.key { dest = i; continue; }
        first.val = last.val;
        first.first .= last.first;
        members[i].skip = true;
        kept--;
    }
    if kept == members.len { return; }
    node.val = json::Value.Obj { count:kept };
    var prev .= members[0].node;
    for i in 1..members.len {
        if members[i].skip { prev.next .= members[i].node.next; }
        else { prev .= members[i].node; }
    }
}

fn template_data(raw: const u8[:], data: Changes&) -> const u8[:] {
    if raw.len > 8388608 { return DATA_LIMIT; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root,err = json::parse(raw,nodes,decoded);
    if err.len != 0 { return DATA_INVALID; }
    guard root else { return DATA_INVALID; }
    match root.val { Obj => {}, _ => { return DATA_INVALID; }, }
    for i in nodes.len { normalize_members(nodes[i]); }
    json::each(root) { item =>
        if !store_template_value(item,item.key,data) { return DATA_LIMIT; }
    };
    json::each(root) { item =>
        if !flatten_template(item,1,item.key,data) { return DATA_LIMIT; }
    };
    return "";
}

fn template_key(raw: const u8[:]) -> const u8[:] {
    var first = -1;
    var end = 0;
    var pos = 0;
    each_utf8(raw) { cp =>
        let start = pos;
        pos += if cp < 128 { 1 } else if cp < 2048 { 2 } else if cp < 65536 { 3 } else { 4 };
        if (grapheme::traits(cp) & 128) == 0 {
            if first >= 0 && start > end {
                for ch in raw[end..start] { if ch != ' ' { return ""; } }
            }
            if cp != '_' && ooxml::named_lookup(named_chars::RANGES[..],cp) == 0 &&
               (first < 0 || (cp != '.' && cp != '-' && cp != '[' && cp != ']')) { return ""; }
            if first < 0 { first = start; }
            end = pos;
        }
    }
    if first < 0 || end-first > 1024 { return ""; }
    return raw[first..end];
}
