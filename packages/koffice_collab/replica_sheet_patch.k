// Compare only the fields touched by an optimistic edit. Removing an object
// requires its entire old value to match, including nested fields.
namespace collab;
import std;
import json;
import .replica_value;
import .replica;
import .crdt;
import .yjs_v1;
import .yjs_any;
import .markdown_mutation;
import .replica_sheet_cells;

struct SheetWork {
    remaining: i64 = MAX_MESSAGE,
    items: i64,
}

// A map update walks existing YItems. Include earlier writes in the batch
// so a large batch on an initially empty sheet cannot evade the work limit.
fn reserve_sheet_write(work: SheetWork&, key_bytes: i64) -> bool {
    work.remaining -= work.items+key_bytes;
    work.items++;
    return work.remaining >= 0;
}

fn sheet_object_node(n: json::Node?) -> bool {
    guard n else { return false; }
    match n.val { Obj => { return true; }, _ => { return false; }, }
}

recursive fn sheet_keys(n: json::Node?, work: SheetWork&) -> bool {
    guard n else { return false; }
    let object = sheet_object_node(n);
    match n.val {
        // json::member walks siblings. Bound that work for wide objects.
        Obj a => { work.remaining -= a.count*a.count; if work.remaining < 0 { return false; } },
        _ => {},
    }
    json::each(n) { entry =>
        if (object && !sheet_field_name(entry.key)) || !sheet_keys(entry,work) { return false; }
    }
    return true;
}

fn valid_sheet_cell(n: json::Node?, work: SheetWork&) -> bool {
    if !sheet_object_node(n) { return false; }
    var bytes: u8[>..] = [];
    return yjs::write_any(n,bytes) && bytes.len <= 8388608 && sheet_keys(n,work);
}

recursive fn sheet_patch(doc: ycrdt::YDoc&, fields: ycrdt::Container, pos: i64, path: u8[>..]&,
                         before: json::Node?, after: json::Node?, current: json::Node?, yes: json::Node?,
                         work: SheetWork&, write: bool) -> const u8[:] {
    if json_equal(before,after) || json_equal(current,after) { return ""; }
    let old_obj = sheet_object_node(before);
    let new_obj = sheet_object_node(after);
    let merge = old_obj && new_obj && sheet_object_node(current);
    if !merge && !json_equal(before,current) { return MATCH_CONFLICT; }
    if !merge && path.len > 0 {
        if !write {
            if !reserve_sheet_write(work,path.len) { return MUTATION_TOO_LARGE; }
        } else {
            if before && (!after || old_obj != new_obj) {
                let key = sheet_field_key(pos,path[..],old_obj);
                if !ycrdt::map_delete(doc,fields,key[..]) { return INVALID_MUTATION; }
            }
            if after {
                let key = sheet_field_key(pos,path[..],new_obj);
                let value = if new_obj { yes } else { after };
                if !ycrdt::map_json(doc,fields,key[..],value) { return INVALID_MUTATION; }
            }
        }
    }
    if old_obj && before {
        json::each(before) { prior =>
            if !merge || !json::member(after,prior.key) {
                let base = path.len;
                if base > 0 { path.push(','); }
                json::format_string(path,prior.key);
                let error = sheet_patch(doc,fields,pos,path,prior,null,json::member(current,prior.key),yes,work,write);
                if error.len > 0 { return error; }
                path.resize(base,0);
            }
        }
    }
    if new_obj && after {
        json::each(after) { next =>
            let base = path.len;
            if base > 0 { path.push(','); }
            json::format_string(path,next.key);
            let old = if merge { json::member(before,next.key) } else { null };
            let actual = if merge { json::member(current,next.key) } else { null };
            let error = sheet_patch(doc,fields,pos,path,old,next,actual,yes,work,write);
            if error.len > 0 { return error; }
            path.resize(base,0);
        }
    }
    return "";
}
