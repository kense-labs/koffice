// Coordinate and formula transformations share the same one-based interval
// semantics. A zero coordinate is deleted, a negative coordinate overflowed.
namespace xlsx_ops;
import std;
import koffice_docx;
import koffice_formula;
import .ops;
import .tables_refs;
import .sheet_reference;

const STRUCTURE_INVALID: const u8[:] = "use.office.spreadsheet_structure_invalid";
const STRUCTURE_OVERFLOW: const u8[:] = "use.office.spreadsheet_structure_overflow";
const STRUCTURE_UNSUPPORTED: const u8[:] = "use.office.spreadsheet_structure_unsupported";
const STRUCTURE_FORMULA: const u8[:] = "use.office.spreadsheet_reference_rewrite_failed";
const STRUCTURE_SHEET: const u8[:] = "use.office.spreadsheet_sheet_invalid";

struct AxisShift {
    rows: bool,
    start: i64,
    count: i64,
    insert: bool,
}

fn axis_limit(edit: AxisShift) -> i64 {
    return if edit.rows { formula::MAX_ROWS } else { formula::MAX_COLS };
}

fn axis_interval(low: i64, high: i64, edit: AxisShift) -> i64, i64 {
    if low < 1 || high < low || high > axis_limit(edit) { return -1,-1; }
    if high < edit.start { return low,high; }
    if edit.insert {
        if high+edit.count > axis_limit(edit) { return -1,-1; }
        return if low < edit.start { low } else { low+edit.count },high+edit.count;
    }
    let after = edit.start+edit.count;
    if low >= after { return low-edit.count,high-edit.count; }
    let first = min(low,edit.start);
    let last = if high < after { edit.start-1 } else { high-edit.count };
    if last < first { return 0,0; }
    return first,last;
}

fn axis_coordinate(value: i64, edit: AxisShift) -> i64 {
    let n,_ = axis_interval(value,value,edit);
    return n;
}

struct AxisReference {
    row: i64 = 0,
    col: i64 = 0,
    abs_row: bool = false,
    abs_col: bool = false,
}

fn axis_reference(raw: const u8[:], ref: AxisReference&, whole: bool) -> bool {
    if raw.len == 0 { return false; }
    let r,c,ok = formula::parse_a1(raw);
    let fixed = raw[0] == '$';
    if ok {
        ref.row = r+1;
        ref.col = c+1;
        ref.abs_row = contains(raw[1..],'$');
        ref.abs_col = fixed;
        return true;
    }
    if !whole { return false; }
    let word = if fixed { raw[1..] } else { raw };
    if ooxml::named_digits(word) {
        let n,valid = parse_int(word);
        if !valid || n < 1 || n > formula::MAX_ROWS { return false; }
        ref.row = n;
        ref.abs_row = fixed;
        return true;
    }
    if word.len == 0 || word.len > 3 { return false; }
    for ch in word { if !ascii::is_alpha(ch) { return false; } }
    let _,column,valid = formula::parse_a1(str(word,"1")[..]);
    if !valid { return false; }
    ref.col = column+1;
    ref.abs_col = fixed;
    return true;
}

fn write_axis_reference(ref: AxisReference, out: u8[>..]&) {
    if ref.col > 0 {
        if ref.abs_col { out.push('$'); }
        col_to_letters(ref.col-1,out);
    }
    if ref.row > 0 {
        if ref.abs_row { out.push('$'); }
        format(out,ref.row);
    }
}

// A fixed marker controls filling, not insertion. Preserve each endpoint's
// original markers and direction, including reversed and whole-axis ranges.
fn shift_area(raw: const u8[:], edit: AxisShift, out: u8[>..]&) -> bool {
    let colon = find(raw,":");
    var a = AxisReference { .. };
    var b = AxisReference { .. };
    if colon < 0 {
        if !axis_reference(raw,a,false) { return false; }
        b = a;
    } else {
        if !axis_reference(raw[..colon],a,true) || !axis_reference(raw[colon+1..],b,true) ||
           (a.row == 0) != (b.row == 0) || (a.col == 0) != (b.col == 0) { return false; }
    }
    let first = if edit.rows { a.row } else { a.col };
    let second = if edit.rows { b.row } else { b.col };
    if first == 0 { out.append(raw); return true; }
    let low,high = axis_interval(min(first,second),max(first,second),edit);
    if low < 0 { return false; }
    if low == 0 { out.append("#REF!"); return true; }
    let x = if first > second { high } else { low };
    let y = if first > second { low } else { high };
    if x == first && y == second { out.append(raw); return true; }
    if edit.rows { a.row = x; b.row = y; } else { a.col = x; b.col = y; }
    write_axis_reference(a,out);
    if colon >= 0 { out.push(':'); write_axis_reference(b,out); }
    return true;
}

fn structure_formula(src: const u8[:], target: const u8[:], local: bool, edit: AxisShift, out: u8[>..]&) -> bool {
    var cursor = formula::Syntax { .. };
    var last = 0;
    while cursor.pos < src.len {
        let start = cursor.pos;
        let ch = src[start];
        if ch == '"' {
            if !formula::quoted_token(src,cursor,ch) { return false; }
            continue;
        }
        if ch == ']' { return false; }
        if ch != '\'' && ch != '[' && ch != '$' && !formula::name_start(ch) && !ascii::is_digit(ch) {
            cursor.pos++;
            continue;
        }
        var qualifier: u8[>..] = [];
        if !table_qualifier(src,cursor,qualifier) { return false; }
        let external = contains(qualifier[..],'[');
        if !external && contains(qualifier[..],':') { return false; }
        let token = cursor.pos;
        formula::identifier(src,cursor);
        if cursor.pos < src.len && src[cursor.pos] == '[' {
            if !skip_table_selector(src,cursor) { return false; }
            continue;
        }
        if cursor.pos == start { return false; }
        let split_at = cursor.pos;
        let range = cursor.pos < src.len && src[cursor.pos] == ':';
        if range {
            cursor.pos++;
            formula::identifier(src,cursor);
        }
        if (cursor.pos < src.len && src[cursor.pos] == '(') || external { continue; }
        if qualifier.len == 0 {
            if !local { continue; }
        } else if !ooxml::sheet_equal(qualifier[..],target) { continue; }
        var parsed = AxisReference { .. };
        if !axis_reference(src[token..split_at],parsed,range) { continue; }
        var edited: u8[>..] = [];
        if !shift_area(src[token..cursor.pos],edit,edited) { return false; }
        if edited[..] == src[token..cursor.pos] { continue; }
        out.append(src[last..token]);
        out.append(edited[..]);
        last = cursor.pos;
    }
    out.append(src[last..]);
    return true;
}
