// Read the typed spreadsheet roots without mixing metadata or other sheet
// records into the text users see.
namespace collab;
import std;
import json;
import koffice_grapheme;
import .crdt;
import .yjs_v1;
import .replica;
import .markdown_mutation;
import .session_model;
import .replica_sheet_cells;
import .replica_sheet_change;

const SHEET_INVALID: const u8[:] = "office.collaboration.content_invalid";
const SHEET_ROWS: i64 = 1048576;
const SHEET_COLS: i64 = 16384;
const SHEET_CELLS: i64 = 1000000;

fn sheet_string(doc: const ycrdt::YDoc&, it: ycrdt::YItem) -> const u8[:] {
    if it.tag != yjs::TAG_ANY || it.any_kind != 119 { return ""; }
    return doc.val_pool[it.val_off..it.val_off+it.val_len];
}

fn sheet_type(doc: const ycrdt::YDoc&, idx: i64, kind: i64) -> bool {
    return idx >= 0 && doc.items[idx].tag == yjs::TAG_TYPE && doc.items[idx].type_kind == kind;
}

fn sheet_key(doc: const ycrdt::YDoc&, idx: i64) -> const u8[:] {
    return ycrdt::map_key(doc,doc.items[idx]);
}

fn ordered_sheets(doc: const ycrdt::YDoc&, ns: const u8[:], order: i64[>..]&) -> bool {
    let sheets = ycrdt::named(ns,"spreadsheet.sheets");
    let names = ycrdt::named(ns,"spreadsheet.sheet-order");
    var records: i64[>..] = [];
    for it,i in doc.items {
        if it.deleted || !ycrdt::belongs(it,sheets) { continue; }
        if !it.has_sub || !sheet_type(doc,i,1) || sheet_key(doc,i).len == 0 { return false; }
        records.push(i);
    }
    sort(records[..]) { a,b => compare(sheet_key(doc,a),sheet_key(doc,b)) < 0 }
    var used: bool[>..] = [];
    used.resize(records.len,false);
    for it in doc.items {
        if it.deleted || !ycrdt::belongs(it,names) { continue; }
        let id = sheet_string(doc,it);
        var lo = 0;
        var hi = records.len;
        while lo < hi {
            let mid = (lo+hi)/2;
            if compare(sheet_key(doc,records[mid]),id) < 0 { lo = mid+1; }
            else { hi = mid; }
        }
        if lo < records.len && !used[lo] && sheet_key(doc,records[lo]) == id {
            order.push(records[lo]);
            used[lo] = true;
        }
    }
    for idx,i in records {
        if i > 0 && sheet_key(doc,records[i-1]) == sheet_key(doc,idx) { return false; }
        if !used[i] { order.push(idx); }
    }
    return true;
}

fn project_sheet(doc: const ycrdt::YDoc&, ns: const u8[:], out: u8[>..]&) -> const u8[:] {
    var total = 0;
    return walk_sheets(doc,ns,"",0,out,total);
}

fn find_sheet(doc: const ycrdt::YDoc&, ns: const u8[:], needle: const u8[:], limit: i64,
              out: u8[>..]&, total: i64&) -> const u8[:] {
    if needle.len == 0 { return INVALID_MUTATION; }
    if limit <= 0 { return "office.collaboration.find_limit_invalid"; }
    return walk_sheets(doc,ns,needle,limit,out,total);
}

fn walk_sheets(doc: const ycrdt::YDoc&, ns: const u8[:], needle: const u8[:], limit: i64,
               out: u8[>..]&, total: i64&) -> const u8[:] {
    var order: i64[>..] = [];
    if !ordered_sheets(doc,ns,order) { return SHEET_INVALID; }
    if order.len*doc.items.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
    var rows: u8[>..] = [];
    total = 0;
    for index,n in order {
        let id = sheet_key(doc,index);
        var data = SheetData { .. };
        let issue = sheet_data(doc,index,data);
        if issue.len > 0 { return issue; }
        if limit == 0 {
            if n > 0 { rows.push(','); }
            rows.append("{\"sheetId\":"); json::format_string(rows,id);
            rows.append(",\"cells\":[");
        }
        for item,i in data.cells {
            let row = item.pos/SHEET_COLS;
            let col = item.pos%SHEET_COLS;
            let payload = data.bytes[item.begin..item.end];
            if limit == 0 {
                if i > 0 { rows.push(','); }
                format(rows,"{\"row\":",row,",\"column\":",col,",\"cell\":",payload,"}");
            } else {
                var nodes: json::Node[>..] = [];
                var buf: u8[>..] = [];
                let cell,err = json::parse(payload,nodes,buf);
                if err.len > 0 { return SHEET_INVALID; }
                let display,valid = json::as_string(json::member(cell,"m"));
                let text = if valid { display } else { session_text(cell,"v") };
                let at = find(text,needle);
                if at < 0 { continue; }
                total++;
                if total <= limit {
                    if total > 1 { rows.push(','); }
                    format(rows,"{\"occurrence\":",total,",\"text\":");
                    json::format_string(rows,needle);
                    rows.append(",\"sheetId\":"); json::format_string(rows,id);
                    format(rows,",\"row\":",row,",\"column\":",col,",\"indexUtf16\":",grapheme::utf16_len(text[..at]),"}");
                }
                if total >= MAX_MATCHES { break; }
            }
            if rows.len > MAX_MESSAGE { return MUTATION_TOO_LARGE; }
        }
        if limit == 0 { rows.append("]}"); }
        if total >= MAX_MATCHES { break; }
    }
    if limit == 0 { out.append("{\"kind\":\"spreadsheet\",\"sheets\":["); }
    else {
        out.append("{\"search\":"); json::format_string(out,needle);
        format(out,",\"matchCount\":",total,",\"truncated\":",total > limit,",\"matches\":[");
    }
    out.append(rows[..]);
    out.append("]}");
    return "";
}
