// Shared semantic lookup for get and office_get. An omitted path is resolved
// by the caller. Explicit empty input is never a request for the root.
namespace office_cli;
import std;
import json;
import koffice_opc;
import koffice_docx;
import koffice_formula;
import koffice_xlsx;

const GET_INVALID: const u8[:] = "use.office.path_invalid";
const GET_MISSING: const u8[:] = "use.office.node_not_found";
const COLUMN_INVALID: const u8[:] = "use.office.spreadsheet_column_invalid";

fn semantic_path(path: const u8[:]) -> bool {
    if !starts_with(path,"/") || path.len > 4096 || find(path,"\\") >= 0 { return false; }
    each_utf8(path) { cp =>
        if cp < 32 || (cp >= 127 && cp <= 159) { return false; }
    }
    for part in split(path,'/') {
        if part == "." || part == ".." { return false; }
    }
    return true;
}

// Placeholder types may be names. Only zero is invalid as a position, and
// the virtual placeholder lookup first requires an existing slide.
fn presentation_get_error(book: const opc::Book&, path: const u8[:]) -> const u8[:] {
    let col = rfind(path,"/col[");
    let placeholder = rfind(path,"/placeholder[");
    if col < 0 && placeholder < 0 { return ""; }
    if !ends_with(path,"]") { return GET_INVALID; }
    let start = if col >= 0 { col+5 } else { placeholder+13 };
    let token = path[start..path.len-1];
    let digits = if starts_with(token,"+") { token[1..] } else { token };
    if !ooxml::named_digits(digits) { return if col >= 0 { GET_INVALID } else { "" }; }
    var first = 0;
    while first < digits.len && digits[first] == '0' { first++; }
    let number = digits[first..];
    if col >= 0 {
        if number.len == 0 || number.len > 20 ||
           (number.len == 20 && compare(number,"18446744073709551615") > 0) { return GET_INVALID; }
        return "";
    }
    if number.len == 0 {
        let slide = ooxml::slide_table_ordinal(path[..placeholder],"/slide[");
        var slides = ooxml::SheetList { .. };
        if slide > 0 && ooxml::list_slides(book,slides) && slide <= slides.items.len { return GET_INVALID; }
    }
    return "";
}

fn get_detail(details: u8[>..]&, key: const u8[:], value: const u8[:]) {
    format(details,"{\"",key,"\":");
    json::format_string(details,value);
    details.push('}');
}

fn range_endpoint(ref: const u8[:], canonical: u8[>..]&, details: u8[>..]&) -> const u8[:] {
    let row,col,ok = formula::parse_a1(ref);
    if ok && find(ref,"$") < 0 {
        ooxml::col_to_letters(col,canonical);
        format(canonical,row+1);
        return "";
    }
    let upper = formula::upper_ascii(ref);
    var i = 0;
    while i < upper.len && upper[i] >= 'A' && upper[i] <= 'Z' { i++; }
    if i > 0 && ooxml::named_digits(upper[i..]) {
        let _,_,valid = formula::parse_a1(str(upper[..i],"1")[..]);
        if !valid {
            get_detail(details,"column",upper[..i]);
            return COLUMN_INVALID;
        }
    }
    get_detail(details,"reference",ref);
    return "use.office.spreadsheet_cell_reference_invalid";
}

fn spreadsheet_get(book: opc::Book&, path: const u8[:], depth: i64,
                   out: u8[>..]&, details: u8[>..]&) -> const u8[:] {
    if ooxml::named_target(path) {
        var sheets = ooxml::SheetList { .. };
        if !ooxml::list_sheets(book,sheets) { return GET_MISSING; }
        // A materialized worksheet wins over a virtual alias such as /Name.
        for i in sheets.items.len {
            if !ooxml::sheet_equal(ooxml::sheet_name(sheets,i),path[1..]) { continue; }
            var pool: u8[>..] = [];
            var offsets: i64[>..] = [];
            var lengths: i64[>..] = [];
            var text: u8[>..] = [];
            ooxml::parse_shared_strings(book,pool,offsets,lengths);
            if !ooxml::worksheet_node(book,sheets,i,depth,pool[..],offsets[..],lengths[..],text,out) { return GET_MISSING; }
            return "";
        }
        var selected = ooxml::NamedSelector { .. };
        let issue = ooxml::get_named_range(book,sheets,path,depth,selected,out);
        if issue == ooxml::NAME_AMBIGUOUS {
            format(details,"{\"matches\":",selected.matches,",\"name\":");
            json::format_string(details,selected.name[..]);
            details.push('}');
        }
        return issue;
    }
    let slash = find(path[1..],"/")+1;
    if slash == 0 { return ""; }
    let target = path[slash+1..];
    if target.len == 0 { return GET_MISSING; }
    if starts_with(target,"row[0") || starts_with(target,"row[+") {
        return GET_MISSING;
    }
    if target == "sort" {
        var plan = xlsx_ops::SortPlan { .. };
        if !xlsx_ops::sort_state_node(book,path[..slash],plan,false) { return GET_MISSING; }
        sort_node_json(path[..slash],plan,depth,out);
        return "";
    }
    let column = starts_with(target,"col[") && ends_with(target,"]");
    let colon = find(target,":");
    if !column && colon < 0 { return ""; }
    // Excel only interprets a range or virtual column under a real sheet.
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) { return GET_MISSING; }
    for i in sheets.items.len {
        let name = ooxml::sheet_name(sheets,i);
        if !ooxml::sheet_equal(name,path[1..slash]) { continue; }
        var canonical = str("/",name,"/");
        if column {
            let key = target[4..target.len-1];
            var first = 0;
            while first < key.len && key[first] == '0' { first++; }
            let request = if first > 0 && ooxml::named_digits(key) { str("col[",key[first..],"]") } else { str(target) };
            var area = ooxml::CellRect { .. };
            var letters: u8[>..] = [];
            if !ooxml::column_request(request[..],area,letters) { return COLUMN_INVALID; }
            format(canonical,"col[",letters[..],"]");
        } else {
            let a = range_endpoint(target[..colon],canonical,details);
            if a.len > 0 { return a; }
            canonical.push(':');
            let b = range_endpoint(target[colon+1..],canonical,details);
            if b.len > 0 { return b; }
        }
        if !ooxml::get_node_json(book,canonical[..],depth,out) { return GET_MISSING; }
        return "";
    }
    return GET_MISSING;
}

fn read_node(book: opc::Book&, path: const u8[:], depth: i64, out: u8[>..]&, details: u8[>..]&) -> const u8[:] {
    var issue: const u8[:] = "";
    if !semantic_path(path) { issue = GET_INVALID; }
    else {
        let kind = opc::detect_kind(book);
        if kind == opc::KIND_PRESENTATION { issue = presentation_get_error(book,path); }
        else if kind == opc::KIND_SPREADSHEET { issue = spreadsheet_get(book,path,depth,out,details); }
        if issue.len == 0 && out.len == 0 && !ooxml::get_node_json(book,path,depth,out) { issue = GET_MISSING; }
    }
    if issue == GET_MISSING { get_detail(details,"path",path); }
    if issue.len > 0 && details.len == 0 { details.append("{}"); }
    return issue;
}
