// The collaboration table format uses inclusive zero-based ranges and
// browser table options, unlike an OOXML table definition.
namespace collab;
import std;
import json;
import .replica;
import .session_model;
import .replica_sheet;
import .replica_sheet_patch;

fn sheet_table_spec(mutation: json::Node?) -> json::Node? {
    let kind = session_text(mutation,"type");
    if kind == "spreadsheet-create-table" { return json::member(mutation,"table"); }
    if kind == "spreadsheet-update-table" { return json::member(mutation,"nextTable"); }
    return json::member(mutation,"expectedTable");
}

fn table_axis(region: json::Node?, key: const u8[:], limit: i64) -> i64,i64 {
    let pair = json::member(region,key);
    guard pair else { return -1,-1; }
    match pair.val { Arr a => { if a.count != 2 { return -1,-1; } }, _ => { return -1,-1; }, }
    let first = pair.first;
    guard first else { return -1,-1; }
    let start,ok = json::as_i64(first);
    let end,valid = json::as_i64(first.next);
    if !ok || !valid || start < 0 || end < start || end >= limit { return -1,-1; }
    return start,end;
}

fn sheet_table_origin(mutation: json::Node?) -> i64,i64 {
    let span = json::member(sheet_table_spec(mutation),"range");
    let row,_ = table_axis(span,"row",SHEET_ROWS);
    let column,_ = table_axis(span,"column",SHEET_COLS);
    return row,column;
}

fn table_fold(s: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    for c in s { out.push(if c >= 'A' && c <= 'Z' { c+32 } else { c }); }
    return out;
}

fn table_label(s: const u8[:], column: bool) -> bool {
    if !record_identifier(s,255) { return false; }
    var first = true;
    each_utf8(s) { cp =>
        let han = (cp >= 0x3400 && cp <= 0x4dbf) || (cp >= 0x4e00 && cp <= 0x9fff);
        if !han {
            if cp < 32 || cp > 126 { return false; }
            if !column && cp != '_' && cp != '\\' && !ascii::is_alpha(cp as u8) &&
               (first || (cp != '.' && !ascii::is_digit(cp as u8))) { return false; }
        }
        first = false;
    }
    if column { return true; }
    let lower = table_fold(s);
    if lower[..] == "r" || lower[..] == "c" || starts_with(lower[..],"_xlnm.") { return false; }
    var i = 0;
    while i < s.len && ascii::is_alpha(s[i]) { i++; }
    if i > 0 && i <= 3 && i < s.len && s[i] != '0' && table_digits(s[i..]) { return false; }
    let c = find(lower[..],"c");
    if lower[0] == 'r' && c > 1 && table_digits(s[1..c]) && table_digits(s[c+1..]) { return false; }
    return true;
}

fn table_digits(s: const u8[:]) -> bool {
    if s.len == 0 { return false; }
    for c in s { if !ascii::is_digit(c) { return false; } }
    return true;
}

fn valid_sheet_table(table: json::Node?, id: const u8[:]) -> bool {
    if !session_members(table,"id name displayName ooxmlId range columns filters headerRow totalsRow style showFirstColumn showLastColumn showRowStripes showColumnStripes") ||
       session_text(table,"id") != id || !record_identifier(id,256) ||
       !table_label(session_text(table,"name"),false) { return false; }
    if json::member(table,"displayName") && !table_label(session_text(table,"displayName"),false) { return false; }
    let ooxml_id = json::member(table,"ooxmlId");
    if ooxml_id {
        let number,ok = json::as_i64(ooxml_id);
        if !ok || number < 1 || number > 9007199254740991 { return false; }
    }
    let region = json::member(table,"range");
    if !session_members(region,"row column") { return false; }
    let top,bottom = table_axis(region,"row",SHEET_ROWS);
    let left,right = table_axis(region,"column",SHEET_COLS);
    if top < 0 || left < 0 { return false; }
    var rows = bottom-top+1;
    for flag in split("headerRow totalsRow showFirstColumn showLastColumn showRowStripes showColumnStripes",' ') {
        let enabled,ok = json::as_bool(json::member(table,flag));
        if !ok { return false; }
        if enabled {
            if flag != "headerRow" && flag != "totalsRow" { return false; }
            rows--;
        }
    }
    if rows <= 0 { return false; }
    let style = json::member(table,"style");
    if !session_members(style,"family") || session_text(style,"family") != "none" { return false; }
    let filters = json::member(table,"filters");
    guard filters else { return false; }
    match filters.val { Arr a => { if a.count != 0 { return false; } }, _ => { return false; }, }
    let columns = json::member(table,"columns");
    guard columns else { return false; }
    match columns.val { Arr a => { if a.count != right-left+1 { return false; } }, _ => { return false; }, }
    var keys: u8[>..] = [];
    var offsets: i64[>..] = [];
    var indices: i64[>..] = [];
    json::each(columns) { column =>
        let name = session_text(column,"name");
        if !session_members(column,"name") || !table_label(name,true) { return false; }
        indices.push(offsets.len);
        offsets.push(keys.len);
        keys.append(table_fold(name)[..]);
    }
    offsets.push(keys.len);
    sort(indices[..]) { a,b => compare(keys[offsets[a]..offsets[a+1]],keys[offsets[b]..offsets[b+1]]) < 0 }
    for i in 1..indices.len {
        let a = indices[i-1];
        let b = indices[i];
        if keys[offsets[a]..offsets[a+1]] == keys[offsets[b]..offsets[b+1]] { return false; }
    }
    return true;
}

// The creation claim is canonical JSON. These are precisely the ASCII keys
// admitted above, in ordinal order, including the nested range and style.
recursive fn table_fingerprint(node: json::Node?, out: u8[>..]&) {
    guard node else { return; }
    match node.val {
        Str s => { json::format_string(out,s.s); },
        Int x => { format(out,x.v); },
        Bool b => { format(out,b.v); },
        Arr => {
            out.push('[');
            var item = node.first;
            while item {
                table_fingerprint(item,out);
                item .= item.next;
                if item { out.push(','); }
            }
            out.push(']');
        },
        Obj => {
            out.push('{');
            var first = true;
            let names: const u8[:][17] = ["column","columns","displayName","family","filters","headerRow","id","name","ooxmlId","range","row","showColumnStripes","showFirstColumn","showLastColumn","showRowStripes","style","totalsRow"];
            for key in names {
                let value = json::member(node,key);
                if value {
                    if !first { out.push(','); }
                    first = false;
                    json::format_key(out,key);
                    table_fingerprint(value,out);
                }
            }
            out.push('}');
        },
        _ => {},
    }
}
