// OOXML .xlsx Live Mutation Operations over opc::Book:
// recalculate, import (CSV/TSV), insert-rows, delete-rows,
// insert-columns, delete-columns, rename-sheet, copy-sheet, set-formula.
namespace xlsx_ops;
import std;
import fmt;
import koffice_policy;
import koffice_opc;
import koffice_formula;
import koffice_docx;
import .shared_strings;
import .workbook;
import .structure;
import .sheet_rename;

fn tag_attr(tag: const u8[:], key: const u8[:]) -> const u8[:] {
    var pat: u8[..64] = "";
    pat.append(" ");
    pat.append(key[..min(key.len, 60)]);
    pat.append("=\"");
    let p = find(tag, pat[..]);
    if p < 0 { return ""; }
    let v0 = p + pat.len;
    let q = find(tag[v0..], "\"");
    if q < 0 { return ""; }
    return tag[v0..v0 + q];
}

fn escape_xml_into(s: const u8[:], out: u8[>..]&) {
    for ch in s {
        if ch == '&' { out.append("&amp;"); }
        else if ch == '<' { out.append("&lt;"); }
        else if ch == '>' { out.append("&gt;"); }
        else if ch == '"' { out.append("&quot;"); }
        else { out.push(ch); }
    }
}

fn unescape_xml_into(s: const u8[:], out: u8[>..]&) {
    out.clear();
    var i = 0;
    while i < s.len {
        if s[i] == '&' {
            if starts_with(s[i..], "&lt;") { out.push('<'); i += 4; continue; }
            if starts_with(s[i..], "&gt;") { out.push('>'); i += 4; continue; }
            if starts_with(s[i..], "&quot;") { out.push('"'); i += 6; continue; }
            if starts_with(s[i..], "&apos;") { out.push('\''); i += 6; continue; }
            if starts_with(s[i..], "&amp;") { out.push('&'); i += 5; continue; }
        }
        out.push(s[i]);
        i++;
    }
}

fn col_to_letters(col_in: i64, out: u8[>..]&) {
    ooxml::col_to_letters(col_in,out);
}

fn make_a1(row0: i64, col0: i64, out: u8[>..]&) {
    col_to_letters(col0, out);
    format(out, row0 + 1);
}

// Resolve a sheet name (with or without leading '/') to its worksheet XML part path and 0-based index.
fn find_sheet_part(book: const opc::Book&, sheet_selector: const u8[:], part_out: u8[>..]&) -> i64 {
    part_out.clear();
    var target = sheet_selector;
    if starts_with(target, "/") { target = target[1..]; }
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) { return -1; }
    let wanted = formula::lower_ascii(target);
    for i in sheets.items.len {
        if target.len == 0 || formula::lower_ascii(ooxml::sheet_name(sheets,i))[..] == wanted[..] {
            let path = ooxml::sheet_part(sheets,i);
            if opc::index(book,path) < 0 { return -1; }
            part_out.append(path);
            return i;
        }
    }
    return -1;
}

fn rename_sheet(book: opc::Book&, old_sel: const u8[:], new_name: const u8[:]) -> bool {
    return rename_sheet_error(book,old_sel,new_name).len == 0;
}

// Keep the existing signed-delta API. The column selector here is zero-based.
fn shift_rows(book: opc::Book&, sheet_sel: const u8[:], start_row1: i64, delta: i64) -> bool {
    return shift_signed(book,sheet_sel,true,start_row1,delta);
}

fn shift_columns(book: opc::Book&, sheet_sel: const u8[:], start_col0: i64, delta: i64) -> bool {
    if start_col0 < 0 || start_col0 >= formula::MAX_COLS { return false; }
    return shift_signed(book,sheet_sel,false,start_col0+1,delta);
}

fn shift_signed(book: opc::Book&, selector: const u8[:], rows: bool, start: i64, delta: i64) -> bool {
    if delta < -10000 || delta > 10000 || delta == 0 { return false; }
    var path: u8[>..] = [];
    var normalized: u8[>..] = [];
    if selector.len == 0 || selector == "/" {
        var sheets = ooxml::SheetList { .. };
        if !ooxml::list_sheets(book,sheets) || sheets.items.len == 0 { return false; }
        format(normalized,"/",ooxml::sheet_name(sheets,0));
    } else {
        if selector[0] != '/' { normalized.push('/'); }
        normalized.append(selector);
    }
    let count = if delta > 0 { delta } else { -delta };
    return shift_structure(book,normalized[..],rows,start,count,delta > 0,path) == "";
}

// Add a workbook-scoped <definedName> into xl/workbook.xml.
fn add_named_range(book: opc::Book&, name: const u8[:], ref_expr: const u8[:]) -> bool {
    if name.len == 0 || name.len > 64 || ref_expr.len == 0 { return false; }
    let wb_xml = opc::read(book, "xl/workbook.xml");
    if wb_xml.len == 0 { return false; }
    var entry: u8[>..] = [];
    entry.append("<definedName name=\""); escape_xml_into(name, entry);
    entry.append("\">"); escape_xml_into(ref_expr, entry); entry.append("</definedName>");
    let dn_end = find(wb_xml, "</definedNames>");
    var out: u8[>..] = [];
    if dn_end >= 0 {
        out.append(wb_xml[..dn_end]);
        out.append(entry[..]);
        out.append(wb_xml[dn_end..]);
    } else {
        let sh_end = find(wb_xml, "</sheets>");
        if sh_end < 0 { return false; }
        out.append(wb_xml[..sh_end + 9]);
        out.append("<definedNames>"); out.append(entry[..]); out.append("</definedNames>");
        out.append(wb_xml[sh_end + 9..]);
    }
    return opc::set_part(book, "xl/workbook.xml", out[..]);
}
