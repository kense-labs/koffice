// XML elements, text formatting and recursive removal share the v1 item
// clock with arrays and maps. Only text content advances a UTF-16 offset.
namespace ycrdt;
import std;
import json;
import koffice_grapheme;
import .containers;
import .crdt;
import .yjs_v1;

fn insert_xml_element(d: YDoc&, parent: Container, index: i64, tag: const u8[:]) -> Container,bool {
    var it = YItem { client:d.client_id,clock:ydoc_clock(d,d.client_id),
        parent_name:parent.name,parent_client:parent.client,parent_clock:parent.clock,
        tag:yjs::TAG_TYPE,type_kind:3,val_off:d.val_pool.len,val_len:tag.len,.. };
    if tag.len == 0 || index < 0 || !list_position(d,parent,index,it) { return Container { .. },false; }
    d.val_pool.append(tag);
    integrate_item(d,it);
    return child(it),true;
}

fn insert_text_format(d: YDoc&, parent: Container, offset: i64, key: const u8[:], value: const u8[:]) -> bool {
    if offset < 0 || key.len == 0 { return false; }
    var check = json::reader(value);
    json::skip(check);
    if !json::finish(check) { return false; }
    var it = YItem { client:d.client_id,clock:ydoc_clock(d,d.client_id),
        parent_name:parent.name,parent_client:parent.client,parent_clock:parent.clock,
        tag:yjs::TAG_FORMAT,val_off:d.val_pool.len,val_len:value.len,.. };
    var cursor = 0;
    for prior in d.items {
        if !belongs(prior,parent) || prior.has_sub { continue; }
        if !prior.deleted && prior.tag != yjs::TAG_FORMAT {
            if prior.tag != yjs::TAG_STRING { return false; }
            if offset < cursor+prior.len_u16 {
                let cut = offset-cursor;
                if cut > 0 {
                    let text = d.val_pool[prior.val_off..prior.val_off+prior.val_len];
                    if grapheme::utf16_to_byte_offset(text,cut) < 0 { return false; }
                    it.has_origin = true;
                    it.origin_client = prior.client;
                    it.origin_clock = prior.clock+cut-1;
                }
                it.has_right = true;
                it.right_client = prior.client;
                it.right_clock = prior.clock+cut;
                break;
            }
            cursor += prior.len_u16;
        }
        it.has_origin = true;
        it.origin_client = prior.client;
        it.origin_clock = prior.clock+prior.len_u16-1;
    }
    if !it.has_right && cursor != offset { return false; }
    d.val_pool.append(value);
    set_key(d,it,key);
    it.has_sub = false;
    integrate_item(d,it);
    return true;
}

// Removing a shared type also removes its attributes, nested types and text.
// Bucket children by parent ID so interleaved writers need no ordering pass.
fn delete_shared_type(d: YDoc&, parent: Container) -> bool {
    if parent.client < 0 { return false; }
    let root = item_index(d,parent.client,parent.clock);
    if root < 0 || d.items[root].deleted || d.items[root].tag != yjs::TAG_TYPE { return false; }
    let n = d.items.len;
    var heads: i64[>..] = [];
    var next: i64[>..] = [];
    heads.resize(n,-1);
    next.resize(n,-1);
    for it,i in d.items {
        if it.deleted || it.parent_client < 0 { continue; }
        let slot = (it.parent_client%n+it.parent_clock%n)%n;
        next[i] = heads[slot];
        heads[slot] = i;
    }
    var stack: i64[>..] = [];
    stack.push(root);
    while stack.len > 0 {
        let index = stack[stack.len-1];
        stack.pop();
        let it = d.items[index];
        if it.deleted { continue; }
        d.items[index].deleted = true;
        record_delete(d,it.client,it.clock,it.len_u16);
        if it.tag != yjs::TAG_TYPE { continue; }
        let key = child(it);
        var i = heads[(it.client%n+it.clock%n)%n];
        while i >= 0 {
            if belongs(d.items[i],key) { stack.push(i); }
            i = next[i];
        }
    }
    return true;
}
