// Inclusive, zero-based SpreadsheetML coordinates. Paths retain endpoint order,
// while membership checks and merge references use normalized bounds.
namespace ooxml;
import std;
import koffice_formula;
import koffice_xml;
import encoding.xml;

struct CellRect {
    top: i64 = 0,
    left: i64 = 0,
    bottom: i64 = 0,
    right: i64 = 0,
}

fn parse_rect(value: const u8[:], rect: CellRect&) -> bool {
    if find(value,"$") >= 0 { return false; }
    let colon = find(value,":");
    let a = if colon >= 0 { value[..colon] } else { value };
    let b = if colon >= 0 { value[colon+1..] } else { value };
    let r,c,ok = formula::parse_a1(a);
    let y,x,valid = formula::parse_a1(b);
    if !ok || !valid { return false; }
    rect.top = min(r,y);
    rect.left = min(c,x);
    rect.bottom = max(r,y);
    rect.right = max(c,x);
    return true;
}

fn contains_cell(rect: CellRect, r: i64, c: i64) -> bool {
    return r >= rect.top && r <= rect.bottom && c >= rect.left && c <= rect.right;
}

fn overlaps(a: CellRect, b: CellRect) -> bool {
    return a.top <= b.bottom && a.bottom >= b.top && a.left <= b.right && a.right >= b.left;
}

fn same_rect(a: CellRect, b: CellRect) -> bool {
    return a.top == b.top && a.left == b.left && a.bottom == b.bottom && a.right == b.right;
}

fn col_to_letters(col_in: i64, out: u8[>..]&) {
    var c = col_in;
    var tmp: u8[..8] = [];
    loop {
        tmp.push(('A' + (c % 26)) as! u8);
        c = c / 26 - 1;
        if c < 0 { break; }
    }
    var i = tmp.len - 1;
    while i >= 0 {
        out.push(tmp[i]);
        i--;
    }
}

fn rect_ref(rect: CellRect, force_range: bool = false) -> u8[>..] {
    var result: u8[>..] = [];
    col_to_letters(rect.left,result);
    format(result,rect.top+1);
    if force_range || rect.bottom != rect.top || rect.left != rect.right {
        result.push(':');
        col_to_letters(rect.right,result);
        format(result,rect.bottom+1);
    }
    return result;
}

fn read_merges(src: const u8[:], ranges: CellRect[>..]&) -> bool {
    ranges.clear();
    var parts: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"mergeCells",2,parts) || parts.len > 1 { return false; }
    if parts.len == 0 { return true; }
    let group = src[parts[0].start..parts[0].end];
    if !xml_dom::find_spans_at_depth(group,"mergeCell",2,parts) { return false; }
    for part in parts {
        let item = group[part.start..part.end];
        var parser = xml::parser_new(item);
        let t = xml::next_token(parser);
        let ref = xml_dom::get_attr(item[t.data_start..t.data_start+t.data_len],"ref");
        var rect = CellRect { .. };
        if !parse_rect(ref[..],rect) { return false; }
        ranges.push(rect);
    }
    return true;
}
