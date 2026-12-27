// AutoFilter ranges contain zero-based column offsets. Criterion strings are
// pooled so columns can be ordered without copying large value lists.
namespace ooxml;
import std;
import koffice_xml;
import .cell_range;
import .replace_runs;
import .filters_json;
import .filters_read;
import .filters_nodes;

struct FilterValue {
    offset: i64,
    length: i64,
}

struct FilterColumn {
    column: i64 = 0,
    kind: u8[..24] = "",
    dynamic: u8[..20] = "",
    blanks: bool = false,
    amount: i64 = 0,
    first: i64 = 0,
    count: i64 = 0,
}

root struct AutoFilter {
    refs: u8[>..] = [],
    columns: FilterColumn[>..] = [],
    values: FilterValue[>..] = [],
    pool: u8[>..] = [],
    mutable: bool = true,
    unknown: bool = false,
    span: xml_dom::Span = xml_dom::Span { .. },
}

const FILTER_INVALID: const u8[:] = "use.office.spreadsheet_filter_invalid";
const FILTER_UNKNOWN: const u8[:] = "use.office.spreadsheet_filter_unknown_content";
const FILTER_USAGE: const u8[:] = "use.cli.invalid_usage";
const FILTER_DYNAMIC: const u8[:] = "above-average:aboveAverage below-average:belowAverage tomorrow:tomorrow today:today yesterday:yesterday next-week:nextWeek this-week:thisWeek last-week:lastWeek next-month:nextMonth this-month:thisMonth last-month:lastMonth next-quarter:nextQuarter this-quarter:thisQuarter last-quarter:lastQuarter next-year:nextYear this-year:thisYear last-year:lastYear year-to-date:yearToDate quarter1:Q1 quarter2:Q2 quarter3:Q3 quarter4:Q4 month1:M1 month2:M2 month3:M3 month4:M4 month5:M5 month6:M6 month7:M7 month8:M8 month9:M9 month10:M10 month11:M11 month12:M12";
const FILTER_COMPARISONS: const u8[:] = "equals not-equals contains does-not-contain begins-with ends-with greater-than greater-than-or-equal less-than less-than-or-equal";

fn clear_filter_columns(filter: AutoFilter&) {
    filter.columns.clear();
    filter.values.clear();
    filter.pool.clear();
}

fn filter_dynamic(value: const u8[:], column: FilterColumn&, xml: bool) -> bool {
    for pair in split(FILTER_DYNAMIC,' ') {
        let colon = find(pair,":");
        let key = if xml { pair[colon+1..] } else { pair[..colon] };
        if key == value { column.dynamic.append(pair[colon+1..]); return true; }
    }
    return false;
}

fn filter_comparison(kind: const u8[:]) -> bool {
    for item in split(FILTER_COMPARISONS,' ') { if kind == item { return true; } }
    return false;
}

fn filter_value(filter: const AutoFilter&, index: i64) -> const u8[:] {
    let item = filter.values[index];
    return filter.pool[item.offset..item.offset+item.length];
}

fn push_filter_value(filter: AutoFilter&, column: FilterColumn&, text: const u8[:]) {
    if column.count == 0 { column.first = filter.values.len; }
    filter.values.push(FilterValue { offset: filter.pool.len, length: text.len });
    filter.pool.append(text);
    column.count++;
}

fn validate_filter_column(filter: const AutoFilter&, column: FilterColumn) -> const u8[:] {
    let kind = column.kind[..];
    if kind == "values" {
        if column.count > 10000 { return "use.office.spreadsheet_filter_value_limit"; }
        if column.count == 0 && !column.blanks { return "use.office.spreadsheet_filter_values_empty"; }
    } else if kind == "top" || kind == "bottom" {
        if column.amount < 1 || column.amount > 500 { return "use.office.spreadsheet_filter_top_count_invalid"; }
    } else if kind == "top-percent" || kind == "bottom-percent" {
        if column.amount < 1 || column.amount > 100 { return "use.office.spreadsheet_filter_percent_invalid"; }
    } else if kind == "unsupported" { return FILTER_UNKNOWN; }
    var order: i64[>..] = [];
    for j in column.count {
        let index = column.first+j;
        let text = filter_value(filter,index);
        if text.len == 0 || text.len > 131068 || !docx_search::valid_text(text) {
            return "use.office.spreadsheet_filter_value_invalid";
        }
        var n = 0;
        each_utf8(text) { _ => n++; }
        if n > 32767 { return "use.office.spreadsheet_filter_value_invalid"; }
        if kind == "values" { order.push(index); }
    }
    if order.len > 1 {
        sort(order[..]) { a,b => compare(filter_value(filter,a),filter_value(filter,b)) < 0 }
        for j in 1..order.len {
            if filter_value(filter,order[j-1]) == filter_value(filter,order[j]) {
                return "use.office.spreadsheet_filter_value_duplicate";
            }
        }
    }
    return "";
}

fn validate_filter(filter: const AutoFilter&) -> const u8[:] {
    var area = CellRect { .. };
    if !parse_rect(filter.refs[..],area) { return "use.office.spreadsheet_filter_range_invalid"; }
    if filter.columns.len > 16384 { return "use.office.spreadsheet_filter_column_limit"; }
    var seen: bool[>..] = [];
    seen.resize(area.right-area.left+1,false);
    for column in filter.columns {
        let id = column.column;
        if id < 0 || id >= seen.len { return "use.office.spreadsheet_filter_column_invalid"; }
        if seen[id] { return "use.office.spreadsheet_filter_column_duplicate"; }
        seen[id] = true;
        let issue = validate_filter_column(filter,column);
        if issue.len > 0 { return issue; }
    }
    if filter.pool.len > 1048576 { return "use.office.spreadsheet_filter_text_limit"; }
    return "";
}
