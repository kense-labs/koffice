// Normalize validation formulas without evaluating workbook expressions.
namespace xlsx_ops;
import std;
import koffice_docx;
import koffice_formula;
import .delimited;

const VALIDATION_TEXT: const u8[:] = "use.office.spreadsheet_validation_text_invalid";
const VALIDATION_LIST: const u8[:] = "use.office.spreadsheet_validation_list_invalid";
const VALIDATION_FORMULA: const u8[:] = "use.office.spreadsheet_validation_formula_required";
const VALIDATION_OVERLAP: const u8[:] = "use.office.spreadsheet_validation_overlap";
const VALIDATION_INVALID: const u8[:] = "use.office.spreadsheet_validation_invalid";

fn validation_text(value: const u8[:], limit: i64) -> bool {
    if value.len > limit*4 || !docx_search::valid_text(value) { return false; }
    var count = 0;
    each_utf8(value) { cp => count++; }
    return count <= limit;
}

fn list_expression(value: const u8[:]) -> bool {
    var name = true;
    var ref: u8[>..] = [];
    for ch,i in value {
        if ch == ':' || ch == '!' || ch == '(' { return true; }
        if !((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || ch == '_' || ch == '\\' ||
             (i > 0 && (ch == '.' || (ch >= '0' && ch <= '9')))) { name = false; }
        if ch != '$' && !(ch == '#' && i == value.len-1) { ref.push(ch); }
    }
    var rect = ooxml::CellRect { .. };
    return name || ooxml::parse_rect(ref[..],rect);
}

fn clock_fraction(value: const u8[:], out: u8[>..]&) -> const u8[:] {
    var parts: i64[..3] = [];
    for field in split(value,':') {
        if parts.len == 3 || field.len < 1 || field.len > 2 { return ""; }
        for ch in field { if ch < '0' || ch > '9' { return ""; } }
        let n,ok = parse_int(field);
        if !ok { return ""; }
        parts.push(n);
    }
    if parts.len < 2 { return ""; }
    if parts.len == 2 { parts.push(0); }
    if parts[0] >= 24 || parts[1] >= 60 || parts[2] >= 60 { return "use.office.spreadsheet_validation_time_invalid"; }
    let seconds = parts[0]*3600+parts[1]*60+parts[2];
    format_flt(out,seconds/86400.0,15);
    while out.len > 3 && out[out.len-1] == '0' { out.resize(out.len-1,0); }
    return "";
}

fn normalize_formula(kind: const u8[:], text: u8[>..]&, date1904: bool) -> const u8[:] {
    let value = if starts_with(text[..],"=") { text[1..] } else { text[..] };
    if value.len == 0 { return VALIDATION_FORMULA; }
    var result: u8[>..] = [];
    if kind == "list" {
        if value[0] == '"' || value[value.len-1] == '"' {
            if value.len <= 2 || value[0] != '"' || value[value.len-1] != '"' || find(value[1..value.len-1],"\"") >= 0 {
                return VALIDATION_LIST;
            }
        } else if !list_expression(value) {
            if find(value,"\"") >= 0 { return VALIDATION_LIST; }
            format(result,"\"",value,"\"");
        }
    } else if kind == "date" && value.len == 10 && value[4] == '-' && value[7] == '-' {
        var iso = true;
        for ch,i in value { if i != 4 && i != 7 && (ch < '0' || ch > '9') { iso = false; } }
        if iso {
            let serial,ok = import_date(value,date1904);
            let year,valid = parse_int(value[..4]);
            if !ok || !valid || year < 1900 { return "use.office.spreadsheet_validation_date_invalid"; }
            format(result,serial);
        }
    } else if kind == "time" {
        let error = clock_fraction(value,result);
        if error.len > 0 { return error; }
    }
    if result.len == 0 { result.append(value); }
    if !validation_text(result[..],255) { return VALIDATION_TEXT; }
    text.clear();
    text.append(result[..]);
    return "";
}

fn normalize_validation(rule: ooxml::ValidationRule&, date1904: bool) -> const u8[:] {
    if rule.first.len == 0 { return VALIDATION_FORMULA; }
    if !validation_text(rule.first[..],255) || !validation_text(rule.second[..],255) { return VALIDATION_TEXT; }
    let compare = rule.kind[..] != "list" && rule.kind[..] != "custom";
    if compare && rule.op.len == 0 { return "use.office.spreadsheet_validation_operator_required"; }
    if !compare && rule.op.len > 0 { return "use.office.spreadsheet_validation_operator_unsupported"; }
    let between = rule.op[..] == "between" || rule.op[..] == "notBetween";
    if between && rule.second.len == 0 { return "use.office.spreadsheet_validation_formula2_required"; }
    if !between && rule.second.len > 0 { return "use.office.spreadsheet_validation_formula2_unsupported"; }
    let first = normalize_formula(rule.kind[..],rule.first,date1904);
    if first.len > 0 { return first; }
    if between {
        let second = normalize_formula(rule.kind[..],rule.second,date1904);
        if second.len > 0 { return second; }
    }
    if rule.kind[..] != "list" && !rule.dropdown { return "use.office.spreadsheet_validation_dropdown_unsupported"; }
    if !validation_text(rule.prompt_title[..],32) || !validation_text(rule.prompt[..],255) ||
       !validation_text(rule.error_title[..],32) || !validation_text(rule.message[..],225) { return VALIDATION_TEXT; }
    return "";
}
