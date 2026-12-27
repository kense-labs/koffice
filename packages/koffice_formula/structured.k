// Structured reference syntax is separate from binding to an XLSX table.
// A balanced but unknown selector can be saved and diagnosed at calculation.
namespace formula;
import std;
import .syntax;
import .types;

fn table_token(src: const u8[:], s: Syntax&, value: Operand&) -> bool {
    var depth = 0;
    while s.pos < src.len {
        let ch = src[s.pos];
        s.pos++;
        if ch == '\'' && s.pos < src.len { s.pos++; continue; }
        if ch == '[' { depth++; }
        if ch == ']' {
            depth--;
            if depth == 0 { value.reference = true; return true; }
        }
    }
    return syntax_error(s,s.pos,"Structured reference is not closed.");
}

root struct Structured {
    headers: bool = false,
    data: bool = false,
    totals: bool = false,
    all: bool = false,
    current: bool = false,
    first: u8[>..] = [],
    last: u8[>..] = [],
}

fn table_selector(text: const u8[:], range: bool, sel: Structured&) -> bool {
    if text.len == 0 { return false; }
    if text[0] == '#' {
        if range || sel.first.len > 0 { return false; }
        let item = lower_ascii(text);
        if item[..] == "#all" { sel.all = true; }
        else if item[..] == "#headers" { sel.headers = true; }
        else if item[..] == "#data" { sel.data = true; }
        else if item[..] == "#totals" { sel.totals = true; }
        else if item[..] == "#this row" { sel.current = true; }
        else { return false; }
        return true;
    }
    if range != (sel.first.len > 0) || sel.last.len > 0 { return false; }
    var pos = 0;
    while pos < text.len {
        if text[pos] == '\'' { pos++; }
        if pos == text.len { return false; }
        if range { sel.last.push(text[pos]); } else { sel.first.push(text[pos]); }
        pos++;
    }
    return true;
}

// Input excludes the outer brackets. Nested brackets protect commas and
// colons in column labels, and an apostrophe quotes the following byte.
fn structured_selector(text: const u8[:], sel: Structured&) -> bool {
    var i = 0;
    if starts_with(text,"@") { i++; sel.current = true; }
    if i == text.len { return false; }
    if text[i] != '[' { return table_selector(text[i..],false,sel); }
    var range = false;
    loop {
        if i >= text.len || text[i] != '[' { return false; }
        i++;
        let start = i;
        while i < text.len && text[i] != ']' {
            if text[i] == '[' { return false; }
            if text[i] == '\'' { i++; }
            i++;
        }
        if i >= text.len || !table_selector(text[start..i],range,sel) { return false; }
        i++;
        if i == text.len { return true; }
        if text[i] != ',' && text[i] != ':' { return false; }
        range = text[i] == ':';
        i++;
    }
}

fn structured_rows(sel: const Structured&, top: i64, bottom: i64, header: bool, totals: bool, row: i64) -> i64,i64,bool {
    let first = if header { top+1 } else { top };
    let last = if totals { bottom-1 } else { bottom };
    if (sel.headers && !header) || (sel.totals && !totals) { return 0,0,false; }
    if sel.current {
        if row < first || row > last || sel.headers || sel.data || sel.totals || sel.all { return 0,0,false; }
        return row,row,true;
    }
    if sel.all { return top,bottom,true; }
    if !sel.data && (sel.headers || sel.totals) {
        if sel.headers && sel.totals { return 0,0,false; }
        let one = if sel.headers { top } else { bottom };
        return one,one,true;
    }
    if first > last { return 0,0,false; }
    return if sel.headers { top } else { first },if sel.totals { bottom } else { last },true;
}
