// Yjs distinguishes a named root from a shared type stored in another
// item. Child maps can use the same key without sharing any values.
namespace ycrdt;
import std;
import json;
import text.unicode;
import .crdt;
import .yjs_v1;
import .yjs_any;

struct Container {
    name: u8[..96] = "",
    client: i64 = -1,
    clock: i64 = 0,
}

fn named(ns: const u8[:], suffix: const u8[:]) -> Container {
    var result = Container { .. };
    result.name.append(ns);
    result.name.push('.');
    result.name.append(suffix);
    return result;
}

fn child(it: YItem) -> Container {
    return Container { client:it.client,clock:it.clock,.. };
}

fn belongs(it: YItem, parent: Container) -> bool {
    if parent.client < 0 { return it.parent_client < 0 && it.parent_name[..] == parent.name[..]; }
    return it.parent_client == parent.client && it.parent_clock == parent.clock;
}

fn map_key(d: const YDoc&, it: const YItem&) -> const u8[:] {
    if it.key_len > 0 { return d.val_pool[it.key_off..it.key_off+it.key_len]; }
    return it.parent_sub[..];
}

fn set_key(d: YDoc&, it: YItem&, key: const u8[:]) {
    it.has_sub = true;
    if key.len <= 64 { it.parent_sub.append(key); }
    else {
        it.key_off = d.val_pool.len;
        it.key_len = key.len;
        d.val_pool.append(key);
    }
}

fn same_branch(d: const YDoc&, a: const YItem&, b: const YItem&) -> bool {
    if a.parent_client != b.parent_client || a.parent_clock != b.parent_clock ||
       a.parent_name[..] != b.parent_name[..] || a.has_sub != b.has_sub { return false; }
    return !a.has_sub || map_key(d,a) == map_key(d,b);
}

fn map_index(d: const YDoc&, parent: Container, key: const u8[:]) -> i64 {
    var i = d.items.len;
    while i > 0 {
        i--;
        let it = d.items[i];
        if it.has_sub && belongs(it,parent) && map_key(d,it) == key {
            return if it.deleted { -1 } else { i };
        }
    }
    return -1;
}

fn any_json(d: const YDoc&, it: YItem, out: u8[>..]&) -> bool {
    if it.tag != yjs::TAG_ANY || it.deleted { return false; }
    if it.any_kind == 119 { json::format_string(out,d.val_pool[it.val_off..it.val_off+it.val_len]); }
    else if it.any_kind == 125 && it.raw_len == 0 { format(out,it.int_val); }
    else if it.any_kind == 120 || it.any_kind == 121 { format(out,it.any_kind == 120); }
    else if it.any_kind == 126 { out.append("null"); }
    else if it.raw_len > 0 {
        var pos = 0;
        let wire = d.val_pool[it.raw_off..it.raw_off+it.raw_len];
        return yjs::read_any(wire,pos,out) && pos == wire.len;
    } else { return false; }
    return true;
}

// Keep the original lib0 bytes of numbers and compound values. Converting
// through JSON during forwarding could round numeric values or reorder keys.
fn decode_any(d: YDoc&, it: YItem&, data: const u8[:], pos: i64&) -> bool {
    if pos >= data.len { return false; }
    it.any_kind = data[pos];
    if it.any_kind == 119 {
        pos++;
        let off,len,ok = yjs::read_var_bytes_range(data,pos);
        if !ok || !unicode::valid_utf8(data[off..off+len]) { return false; }
        it.val_off = d.val_pool.len;
        it.val_len = len;
        d.val_pool.append(data[off..off+len]);
    } else if it.any_kind == 120 || it.any_kind == 121 || it.any_kind == 126 || it.any_kind == 127 {
        pos++;
        it.int_val = if it.any_kind == 120 { 1 } else { 0 };
    } else {
        let start = pos;
        var decoded: u8[>..] = [];
        if !yjs::read_any(data,pos,decoded) { return false; }
        if it.any_kind == 125 && decoded[..] != "-0.0" {
            let number,ok = parse_int(decoded[..]);
            if !ok { return false; }
            it.int_val = number;
        }
        it.raw_off = d.val_pool.len;
        it.raw_len = pos-start;
        d.val_pool.append(data[start..pos]);
    }
    return true;
}

// Resolve list coordinates before inserting. Deleted items still provide
// YATA origins, but only live children contribute to the visible index.
fn list_position(d: const YDoc&, parent: Container, index: i64, it: YItem&) -> bool {
    var count = 0;
    for prior in d.items {
        if prior.has_sub || !belongs(prior,parent) { continue; }
        if !prior.deleted {
            if count == index {
                it.has_right = true;
                it.right_client = prior.client;
                it.right_clock = prior.clock;
                return true;
            }
            count++;
        }
        it.has_origin = true;
        it.origin_client = prior.client;
        it.origin_clock = prior.clock+prior.len_u16-1;
    }
    return index == count || index == -1;
}

fn array_insert(d: YDoc&, parent: Container, index: i64, value: const u8[:]) -> bool {
    var it = YItem { client:d.client_id,clock:ydoc_clock(d,d.client_id),
        parent_name:parent.name,parent_client:parent.client,parent_clock:parent.clock,
        tag:yjs::TAG_ANY,any_kind:119,val_off:d.val_pool.len,val_len:value.len,.. };
    if !list_position(d,parent,index,it) { return false; }
    d.val_pool.append(value);
    integrate_item(d,it);
    return true;
}

fn array_push(d: YDoc&, parent: Container, value: const u8[:]) -> bool {
    return array_insert(d,parent,-1,value);
}

fn array_remove_string(d: YDoc&, parent: Container, id: const u8[:]) -> bool {
    var spans: DelSpan[>..] = [];
    for it in d.items {
        if it.deleted || !belongs(it,parent) { continue; }
        if it.has_sub || it.tag != yjs::TAG_ANY || it.any_kind != 119 { return false; }
        if d.val_pool[it.val_off..it.val_off+it.val_len] == id {
            spans.push(DelSpan { client:it.client,clock:it.clock,len:it.len_u16 });
        }
    }
    for span in spans { apply_delete_span(d,span.client,span.clock,span.len); }
    return true;
}

fn map_string(d: YDoc&, parent: Container, key: const u8[:], value: const u8[:]) -> bool {
    let it = YItem { client:d.client_id,clock:ydoc_clock(d,d.client_id),
        parent_name:parent.name,parent_client:parent.client,parent_clock:parent.clock,
        tag:yjs::TAG_ANY,any_kind:119,val_off:d.val_pool.len,val_len:value.len,.. };
    d.val_pool.append(value);
    return write_map_item(d,it,key);
}

fn append_xml_text(d: YDoc&, parent: Container) -> Container {
    var item = YItem { client:d.client_id,clock:ydoc_clock(d,d.client_id),
        parent_name:parent.name,parent_client:parent.client,parent_clock:parent.clock,
        tag:yjs::TAG_TYPE,type_kind:6,.. };
    list_position(d,parent,-1,item);
    integrate_item(d,item);
    return child(item);
}

fn text_read(d: const YDoc&, parent: Container, out: u8[>..]&) -> bool {
    out.clear();
    for it in d.items {
        if it.deleted || !belongs(it,parent) { continue; }
        if it.tag != yjs::TAG_STRING || it.has_sub { out.clear(); return false; }
        out.append(d.val_pool[it.val_off..it.val_off+it.val_len]);
    }
    return true;
}

fn clear_children(d: YDoc&, parent: Container, tag: i64, attributes: bool = false) -> bool {
    var spans: DelSpan[>..] = [];
    for it in d.items {
        if it.deleted || !belongs(it,parent) { continue; }
        if it.has_sub != attributes || it.tag != tag { return false; }
        if spans.len > 0 {
            let last = spans[spans.len-1];
            if last.client == it.client && last.clock+last.len == it.clock {
                spans[spans.len-1].len += it.len_u16;
                continue;
            }
        }
        spans.push(DelSpan { client:it.client,clock:it.clock,len:it.len_u16 });
    }
    for span in spans { apply_delete_span(d,span.client,span.clock,span.len); }
    return true;
}

// The spreadsheet projection replaces its full dense row-length array in
// one transaction. Insertions are consecutive and anchored to the prior end.
fn array_replace_numbers(d: YDoc&, parent: Container, values: const i64[:]) -> bool {
    if values.len > yjs::MAX_CLIENT_STRUCTS || !clear_children(d,parent,yjs::TAG_ANY) { return false; }
    var item = YItem { client:d.client_id,clock:ydoc_clock(d,d.client_id),
        parent_name:parent.name,parent_client:parent.client,parent_clock:parent.clock,
        tag:yjs::TAG_ANY,any_kind:125,.. };
    for it in d.items {
        if belongs(it,parent) && !it.has_sub {
            item.has_origin = true;
            item.origin_client = it.client;
            item.origin_clock = it.clock+it.len_u16-1;
        }
    }
    for n in values {
        item.int_val = n;
        d.items.push(item);
        item.has_origin = true;
        item.origin_client = item.client;
        item.origin_clock = item.clock;
        item.clock++;
    }
    return true;
}

fn map_delete(d: YDoc&, parent: Container, key: const u8[:]) -> bool {
    let i = map_index(d,parent,key);
    if i < 0 { return true; }
    let prior = d.items[i];
    if prior.tag == yjs::TAG_TYPE && prior.type_kind == 2 {
        if !clear_children(d,child(prior),yjs::TAG_STRING) { return false; }
    } else if prior.tag == yjs::TAG_TYPE && prior.type_kind == 1 {
        if !clear_children(d,child(prior),yjs::TAG_ANY,true) { return false; }
    } else if prior.tag != yjs::TAG_ANY { return false; }
    apply_delete_span(d,prior.client,prior.clock,prior.len_u16);
    return true;
}

fn map_json(d: YDoc&, parent: Container, key: const u8[:], value: json::Node?) -> bool {
    var bytes: u8[>..] = [];
    if !yjs::write_any(value,bytes) { return false; }
    var it = YItem { client:d.client_id,clock:ydoc_clock(d,d.client_id),
        parent_name:parent.name,parent_client:parent.client,parent_clock:parent.clock,
        tag:yjs::TAG_ANY,.. };
    var pos = 0;
    if !decode_any(d,it,bytes[..],pos) || pos != bytes.len { return false; }
    return write_map_item(d,it,key);
}

fn map_type(d: YDoc&, parent: Container, key: const u8[:], kind: i64) -> Container,bool {
    if kind < 0 || kind > 2 || map_index(d,parent,key) >= 0 { return Container { .. },false; }
    let it = YItem { client:d.client_id,clock:ydoc_clock(d,d.client_id),
        parent_name:parent.name,parent_client:parent.client,parent_clock:parent.clock,
        tag:yjs::TAG_TYPE,type_kind:kind,.. };
    let ok = write_map_item(d,it,key);
    return child(it),ok;
}

fn write_map_item(d: YDoc&, source: YItem, key: const u8[:]) -> bool {
    var it = source;
    set_key(d,it,key);
    var i = d.items.len;
    while i > 0 {
        i--;
        let prior = d.items[i];
        if !same_branch(d,it,prior) { continue; }
        if !prior.deleted && prior.tag != yjs::TAG_ANY { return false; }
        it.has_origin = true;
        it.origin_client = prior.client;
        it.origin_clock = prior.clock+prior.len_u16-1;
        if !prior.deleted { apply_delete_span(d,prior.client,prior.clock,prior.len_u16); }
        break;
    }
    integrate_item(d,it);
    return true;
}
