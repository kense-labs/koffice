// Collaborative cell text is authoritative. Keep the materialized m/v
// fields in sync so peers without an active text editor see the same value.
namespace collab;
import std;
import json;
import koffice_grapheme;
import .crdt;
import .containers;
import .replica;
import .session_model;
import .markdown_mutation;
import .replica_sheet;
import .replica_sheet_cells;
import .replica_sheet_change;

fn sheet_plain(cell: json::Node?) -> const u8[:],bool {
    if json::member(cell,"f") { return "",false; }
    let value = json::member(cell,"v");
    let display = json::member(cell,"m");
    let v,ok = json::as_string(value);
    let m,valid = json::as_string(display);
    if !value { return m,valid; }
    if !display { return v,ok; }
    return v,ok && valid && v == m;
}

fn sheet_text_positions(doc: const ycrdt::YDoc&, data: SheetData&) -> const u8[:] {
    var count = 0;
    for it,i in doc.items {
        if it.deleted || !ycrdt::belongs(it,data.texts) { continue; }
        if !it.has_sub || !sheet_type(doc,i,2) { return SHEET_INVALID; }
        let pos = sheet_position(sheet_key(doc,i));
        let idx = sheet_lookup(data,pos);
        if pos < 0 || idx < 0 || data.cells[idx].overlay >= 0 { return SHEET_INVALID; }
        data.cells[idx].overlay = i;
        count++;
    }
    if count*doc.items.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
    return "";
}

fn require_sheet_child(doc: ycrdt::YDoc&, parent: ycrdt::Container, key: const u8[:], kind: i64) -> ycrdt::Container,bool {
    let i = ycrdt::map_index(doc,parent,key);
    if i < 0 { return ycrdt::map_type(doc,parent,key,kind); }
    return ycrdt::child(doc.items[i]),sheet_type(doc,i,kind);
}

fn splice_sheet(doc: ycrdt::YDoc&, data: const SheetData&, change: json::Node?) -> const u8[:] {
    let pos,error = sheet_change_pos(change);
    if error.len > 0 { return error; }
    let expected = session_text(change,"expectedSlice");
    let insert = session_text(change,"insert");
    let start,_ = json::as_i64(json::member(change,"indexUtf16"));
    let remove,_ = json::as_i64(json::member(change,"deleteUtf16"));
    if grapheme::utf16_len(expected) != remove { return INVALID_MUTATION; }
    let idx = sheet_lookup(data,pos);
    if idx < 0 { return MATCH_CONFLICT; }
    let cell = data.cells[idx];
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let current,err = json::parse(data.bytes[cell.begin..cell.end],nodes,buf);
    if err.len > 0 { return SHEET_INVALID; }
    let text,ok = sheet_plain(current);
    if !ok { return MATCH_CONFLICT; }
    if start+remove > 4294967295 { return MUTATION_TOO_LARGE; }
    let begin = grapheme::utf16_to_byte_offset(text,start);
    let end = grapheme::utf16_to_byte_offset(text,start+remove);
    if begin < 0 || end < 0 { return RANGE_INVALID; }
    if text[begin..end] != expected { return MATCH_CONFLICT; }
    let next = str(text[..begin],insert,text[end..]);
    if next.len > 4194304 { return INVALID_MUTATION; }
    let coordinate = str(pos/SHEET_COLS,":",pos%SHEET_COLS);
    let texts,created = require_sheet_child(doc,data.record,"cellText",1);
    if !created { return SHEET_INVALID; }
    let target,valid = require_sheet_child(doc,texts,coordinate[..],2);
    if !valid { return SHEET_INVALID; }
    if cell.overlay < 0 && text.len > 0 && !ycrdt::text_splice(doc,target,0,0,text) { return SHEET_INVALID; }
    if !ycrdt::text_splice(doc,target,start,remove,insert) { return SHEET_INVALID; }
    var verified: u8[>..] = [];
    if !ycrdt::text_read(doc,target,verified) || verified[..] != next[..] { return SHEET_INVALID; }
    var encoded: u8[>..] = [];
    json::format_string(encoded,next[..]);
    var values: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let value,issue = json::parse(encoded[..],values,decoded);
    if issue.len > 0 || !ycrdt::map_json(doc,data.fields,sheet_field_key(pos,"\"v\"",false)[..],value) ||
       !ycrdt::map_json(doc,data.fields,sheet_field_key(pos,"\"m\"",false)[..],value) { return SHEET_INVALID; }
    return "";
}

fn reconcile_sheet_text(doc: ycrdt::YDoc&, texts: ycrdt::Container, key: const u8[:],
                        before: json::Node?, after: json::Node?, current: json::Node?) -> const u8[:] {
    let next,plain = sheet_plain(after);
    if !plain {
        if !ycrdt::map_delete(doc,texts,key) { return SHEET_INVALID; }
        return "";
    }
    let previous,known = sheet_plain(before);
    let prior,valid = sheet_plain(current);
    if !valid { return SHEET_INVALID; }
    if prior == next || (known && previous == next) { return ""; }
    let idx = ycrdt::map_index(doc,texts,key);
    if !sheet_type(doc,idx,2) { return SHEET_INVALID; }
    let target = ycrdt::child(doc.items[idx]);
    if !ycrdt::text_splice(doc,target,0,grapheme::utf16_len(prior),next) { return SHEET_INVALID; }
    var verified: u8[>..] = [];
    if !ycrdt::text_read(doc,target,verified) || verified[..] != next { return SHEET_INVALID; }
    return "";
}
