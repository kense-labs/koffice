// A SpreadsheetML defined name is identified by its name and workbook or sheet scope.
namespace ooxml;
import std;
import hex;
import text.unicode;
import koffice_formula;
import koffice_grapheme;
import .named_chars;
import .replace_runs;

const NAME_LIMIT: i64 = 65536;
const NAME_INVALID: const u8[:] = "use.office.spreadsheet_named_range_invalid";
const NAME_LIMIT_ERROR: const u8[:] = "use.office.spreadsheet_named_range_limit";
const NAME_DUPLICATE: const u8[:] = "use.office.spreadsheet_named_range_duplicate";
const NAME_RESERVED: const u8[:] = "use.office.spreadsheet_named_range_reserved";
const NAME_UNKNOWN: const u8[:] = "use.office.spreadsheet_named_range_unknown_content";
const NAME_REF_INVALID: const u8[:] = "use.office.spreadsheet_named_range_ref_invalid";
const NAME_AMBIGUOUS: const u8[:] = "use.office.spreadsheet_named_range_ambiguous";
const NAME_MISSING: const u8[:] = "use.office.node_not_found";

fn sheet_equal(a: const u8[:], b: const u8[:]) -> bool {
    if a.len != b.len { return false; }
    for ch,i in a {
        if formula::ascii_lower_byte(ch) != formula::ascii_lower_byte(b[i]) { return false; }
    }
    return true;
}

fn named_reserved(name: const u8[:]) -> bool {
    let lower = formula::lower_ascii(name);
    return starts_with(lower[..],"_xlnm.") || starts_with(lower[..],"slicer_");
}

fn named_lookup(ranges: const i32[:], cp: i64) -> i64 {
    var low = 0;
    var high = ranges.len/3;
    while low < high {
        let i = (low+high)/2;
        if cp < ranges[i*3] { high = i; }
        else if cp > ranges[i*3+1] { low = i+1; }
        else { return ranges[i*3+2]; }
    }
    return 0;
}

fn named_digits(value: const u8[:]) -> bool {
    for ch in value { if !ascii::is_digit(ch) { return false; } }
    return value.len > 0;
}

fn valid_defined_name(name: const u8[:], table: bool = false) -> bool {
    if name.len == 0 || name.len > 1020 || !unicode::valid_utf8(name) { return false; }
    var count = 0;
    each_utf8(name) { cp =>
        let kind = named_lookup(named_chars::RANGES[..],cp);
        let letter_number = kind == 3 && (!table || count > 0);
        if kind != 1 && !letter_number && cp != '_' && cp != '\\' && !(count > 0 && (kind == 2 || cp == '.')) { return false; }
        count++;
    }
    if count > 255 { return false; }
    let _,_,cell = formula::parse_a1(name);
    if cell { return false; }
    let upper = formula::upper_ascii(name);
    if upper[..] == "R" || upper[..] == "C" { return false; }
    let c = find(upper[..],"C");
    if table && c > 1 && c+1 < upper.len && (upper[1] == '0' || upper[c+1] == '0') { return true; }
    return !(upper[0] == 'R' && c > 1 && named_digits(upper[1..c]) && named_digits(upper[c+1..]));
}

fn valid_named_text(value: const u8[:], reference: bool) -> bool {
    let limit = if reference { 8192 } else { 255 };
    if value.len > limit*4 || !docx_search::valid_text(value) { return false; }
    var count = 0;
    var space = false;
    each_utf8(value) { cp =>
        if cp < 32 || (cp >= 127 && cp <= 159) { return false; }
        space = (grapheme::traits(cp) & 128) != 0;
        if reference && count == 0 && (space || cp == '=') { return false; }
        count++;
    }
    if count > limit { return false; }
    if !reference { return true; }
    if count == 0 || space { return false; }
    // Structured table refs also use brackets. Only a workbook qualifier is external.
    var start = 0;
    while start < value.len && value[start] == '\'' { start++; }
    if start < value.len && value[start] == '[' {
        let end = find(value[start+1..],"]");
        if end >= 0 {
            let key = formula::lower_ascii(value[start+1..start+1+end]);
            if key.len == 0 || named_digits(key[..]) || ends_with(key[..],".xls") || ends_with(key[..],".xlsx") ||
               ends_with(key[..],".xlsm") || ends_with(key[..],".xlsb") { return false; }
        }
    }
    return true;
}

fn named_encode(value: const u8[:], out: u8[>..]&) {
    let digits = "0123456789ABCDEF";
    for ch in value {
        if ascii::is_alnum(ch) || ch == '-' || ch == '.' || ch == '_' { out.push(ch); }
        else {
            out.push('%');
            out.push(digits[ch >> 4]);
            out.push(digits[ch & 15]);
        }
    }
}

fn named_path(name: const u8[:], scope: const u8[:]) -> u8[>..] {
    var out = str("/namedrange[@name=");
    named_encode(name,out);
    out.append("][@scope=");
    named_encode(scope,out);
    out.push(']');
    return out;
}

fn named_decode(value: const u8[:], out: u8[>..]&) -> bool {
    if out.len > 0 || value.len == 0 { return false; }
    var i = 0;
    while i < value.len {
        if value[i] != '%' { out.push(value[i]); i++; continue; }
        if i+3 > value.len || !hex::decode(out,value[i+1..i+3]) { return false; }
        i += 3;
    }
    return unicode::valid_utf8(out[..]);
}

root struct NamedSelector {
    name: u8[>..] = [],
    scope: u8[>..] = [],
    position: i64 = 0,
    matches: i64 = 0,
}

fn named_base(value: const u8[:]) -> const u8[:] {
    let bracket = find(value,"[");
    return if bracket < 0 { value } else { value[..bracket] };
}

fn named_target(path: const u8[:]) -> bool {
    let segment = if starts_with(path,"/") { path[1..] } else { path };
    if find(segment,"/") >= 0 { return false; }
    let base = named_base(segment);
    return sheet_equal(base,"namedrange") || sheet_equal(base,"definedname") || sheet_equal(base,"name");
}

fn named_selector(path: const u8[:], selected: NamedSelector&) -> bool {
    if !starts_with(path,"/") || !named_target(path) { return false; }
    var cursor = named_base(path).len;
    if cursor == path.len { return true; }
    while cursor < path.len {
        let rest = path[cursor..];
        let end = find(rest,"]");
        if rest[0] != '[' || end <= 1 { return false; }
        let token = rest[1..end];
        cursor += end+1;
        if token[0] != '@' {
            if cursor < path.len || selected.name.len > 0 || selected.scope.len > 0 { return false; }
            if !named_digits(token) { return named_decode(token,selected.name); }
            let n,ok = parse_int(token);
            if !ok || n < 1 { return false; }
            selected.position = n;
            return true;
        }
        let eq = find(token,"=");
        if eq < 2 { return false; }
        let key = token[1..eq];
        if sheet_equal(key,"name") {
            if !named_decode(token[eq+1..],selected.name) { return false; }
        } else if sheet_equal(key,"scope") {
            if !named_decode(token[eq+1..],selected.scope) { return false; }
        } else { return false; }
    }
    return selected.name.len > 0;
}
