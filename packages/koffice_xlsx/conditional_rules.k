// SpreadsheetML conditional rules operate on normalized A1 ranges. Different
// rules can overlap, but a single rule cannot cover the same cell twice.
namespace xlsx_ops;
import std;
import koffice_docx;
import koffice_formula;
import .validation_rules;

const CF_INVALID: const u8[:] = "use.office.spreadsheet_conditional_format_invalid";
const CF_UNKNOWN: const u8[:] = "use.office.spreadsheet_conditional_format_unknown_content";
const CF_LIMIT: const u8[:] = "use.office.spreadsheet_conditional_format_limit";
const CF_FORMULA: const u8[:] = "use.office.spreadsheet_conditional_format_formula_invalid";
const CF_TEXT: const u8[:] = "use.office.spreadsheet_conditional_format_text_invalid";
const CF_THRESHOLD: const u8[:] = "use.office.spreadsheet_conditional_format_threshold_invalid";

fn conditional_formula(value: const u8[:]) -> const u8[:] {
    if value.len == 0 || value.len > 32768 || value[0] == '=' { return CF_FORMULA; }
    if !docx_search::valid_text(value) { return CF_TEXT; }
    var count = 0;
    var space = false;
    each_utf8(value) { cp =>
        space = (cp >= 9 && cp <= 13) || cp == 32 || cp == 0x85 || cp == 160 || cp == 0x1680 ||
                (cp >= 0x2000 && cp <= 0x200a) || cp == 0x2028 || cp == 0x2029 || cp == 0x202f ||
                cp == 0x205f || cp == 0x3000;
        if count == 0 && space { return CF_FORMULA; }
        count++;
        if count > 8192 { return CF_FORMULA; }
    }
    return if space { CF_FORMULA } else { "" };
}

fn conditional_threshold(token: const u8[:]) -> const u8[:] {
    if token == "min" || token == "max" { return ""; }
    let colon = find(token,":");
    if colon <= 0 || colon == token.len-1 { return CF_THRESHOLD; }
    let kind = token[..colon];
    let value = token[colon+1..];
    if kind == "formula" { return conditional_formula(value); }
    if kind != "number" && kind != "percent" && kind != "percentile" { return CF_THRESHOLD; }
    let n,valid = formula::parse_f64_strict(value);
    if !valid || (kind != "number" && (n < 0.0 || n > 100.0)) { return CF_THRESHOLD; }
    return "";
}

fn conditional_icons(rule: ooxml::ConditionalRule&) -> const u8[:] {
    if rule.icon_set.len == 0 { rule.icon_set.append("3TrafficLights1"); }
    if !ooxml::conditional_token(ooxml::CF_ICON_SETS,rule.icon_set[..]) { return CF_INVALID; }
    let size: i64 = rule.icon_set[0]-'0';
    if rule.thresholds.len == 0 {
        for i in size {
            if i > 0 { rule.thresholds.push(';'); }
            format(rule.thresholds,"percent:",i*100/size);
        }
        return "";
    }
    let invalid = "use.office.spreadsheet_conditional_format_icon_threshold_invalid";
    var count = 1;
    for ch in rule.thresholds { if ch == ';' { count++; } }
    if count != size { return invalid; }
    for token in split(rule.thresholds[..],';') {
        let issue = conditional_threshold(token);
        if issue.len > 0 { return issue; }
    }
    return "";
}

fn conditional_scale(rule: const ooxml::ConditionalRule&) -> const u8[:] {
    let low = conditional_threshold(rule.min_value[..]);
    if low.len > 0 { return low; }
    let high = conditional_threshold(rule.max_value[..]);
    if high.len > 0 { return high; }
    if rule.kind[..] == "dataBar" {
        if rule.min_length > 100 || rule.max_length > 100 ||
           (rule.max_length >= 0 && rule.min_length > rule.max_length) {
            return "use.office.spreadsheet_conditional_format_bar_length_invalid";
        }
    } else {
        if (rule.mid_value.len > 0) != (rule.mid_color.len > 0) {
            return "use.office.spreadsheet_conditional_format_midpoint_invalid";
        }
        if rule.mid_value.len > 0 { return conditional_threshold(rule.mid_value[..]); }
    }
    return "";
}

fn normalize_conditional(rule: ooxml::ConditionalRule&) -> const u8[:] {
    var areas: ooxml::ValidationArea[>..] = [];
    let ranges = ooxml::validation_refs(rule.refs[..],1,areas);
    if ranges == "use.office.spreadsheet_validation_range_invalid" {
        return "use.office.spreadsheet_conditional_format_range_invalid";
    }
    if ranges.len > 0 { return ranges; }
    for a,i in areas {
        for j in i {
            if ooxml::overlaps(a.rect,areas[j].rect) {
                return "use.office.spreadsheet_conditional_format_range_overlap";
            }
        }
    }
    ooxml::canonical_refs(areas[..],rule.refs);
    let kind = rule.kind[..];
    if kind == "cellIs" {
        let issue = conditional_formula(rule.first[..]);
        if issue.len > 0 { return issue; }
        let between = rule.op[..] == "between" || rule.op[..] == "notBetween";
        if between && rule.second.len == 0 { return "use.office.spreadsheet_conditional_format_formula2_required"; }
        if !between && rule.second.len > 0 { return "use.office.spreadsheet_conditional_format_formula2_unsupported"; }
        if between { return conditional_formula(rule.second[..]); }
    } else if kind == "expression" { return conditional_formula(rule.first[..]); }
    else if kind == "containsText" || kind == "notContainsText" || kind == "beginsWith" || kind == "endsWith" {
        if rule.text.len == 0 || !validation_text(rule.text[..],255) { return CF_TEXT; }
    } else if kind == "top10" {
        if rule.rank < 1 || rule.rank > 1000 || (rule.percent && rule.rank > 100) {
            return "use.office.spreadsheet_conditional_format_rank_invalid";
        }
    } else if kind == "aboveAverage" {
        if rule.std_dev > 3 { return "use.office.spreadsheet_conditional_format_std_dev_invalid"; }
    } else if kind == "iconSet" { return conditional_icons(rule); }
    else if kind == "dataBar" || kind == "colorScale" { return conditional_scale(rule); }
    else if kind != "duplicateValues" && kind != "uniqueValues" && kind != "containsBlanks" && kind != "notContainsBlanks" &&
            kind != "containsErrors" && kind != "notContainsErrors" && kind != "timePeriod" {
        return "use.office.spreadsheet_conditional_format_type_invalid";
    }
    return "";
}
