// Serialize the same filter model for worksheet and table parts. Only the
// worksheet editor owns selection, overlap checks and surgical part changes.
namespace xlsx_ops;
import std;
import encoding.xml;
import koffice_docx;
import koffice_opc;
import koffice_xml;
import .ops;
import .sheet_io;
import .merges;

fn filter_custom_xml(prefix: const u8[:], operator: const u8[:], value: const u8[:], out: u8[>..]&) {
    format(out,"<",prefix,"customFilter operator=\"",operator,"\" val=\"");
    xml::escape_attr(value,out);
    out.append("\"/>");
}

fn filter_criteria_xml(filter: const ooxml::AutoFilter&, col: ooxml::FilterColumn, prefix: const u8[:], out: u8[>..]&) {
    let kind = col.kind[..];
    if kind == "values" {
        format(out,"<",prefix,"filters",if col.blanks { " blank=\"1\"" } else { "" },">");
        for j in col.count {
            format(out,"<",prefix,"filter val=\"");
            xml::escape_attr(ooxml::filter_value(filter,col.first+j),out);
            out.append("\"/>");
        }
        format(out,"</",prefix,"filters>");
    } else if kind == "blanks" {
        format(out,"<",prefix,"filters blank=\"1\"/>");
    } else if kind == "dynamic" {
        format(out,"<",prefix,"dynamicFilter type=\"",col.dynamic[..],"\"/>");
    } else if kind == "top" || kind == "bottom" || kind == "top-percent" || kind == "bottom-percent" {
        format(out,"<",prefix,"top10 percent=\"",if ends_with(kind,"-percent") { 1 } else { 0 },
               "\" top=\"",if starts_with(kind,"top") { 1 } else { 0 },"\" val=\"",col.amount,"\"/>");
    } else if kind == "between" || kind == "not-between" {
        let both = kind == "between";
        format(out,"<",prefix,"customFilters and=\"",if both { 1 } else { 0 },"\">");
        filter_custom_xml(prefix,if both { "greaterThanOrEqual" } else { "lessThan" },ooxml::filter_value(filter,col.first),out);
        filter_custom_xml(prefix,if both { "lessThanOrEqual" } else { "greaterThan" },ooxml::filter_value(filter,col.first+1),out);
        format(out,"</",prefix,"customFilters>");
    } else {
        format(out,"<",prefix,"customFilters>");
        if kind == "non-blanks" { filter_custom_xml(prefix,"notEqual","",out); }
        else if starts_with(kind,"greater-") || starts_with(kind,"less-") {
            let op = if kind == "greater-than" { "greaterThan" } else if kind == "less-than" { "lessThan" }
                     else if kind == "greater-than-or-equal" { "greaterThanOrEqual" } else { "lessThanOrEqual" };
            filter_custom_xml(prefix,op,ooxml::filter_value(filter,col.first),out);
        } else {
            let contains = kind == "contains" || kind == "does-not-contain";
            let negative = kind == "not-equals" || kind == "does-not-contain";
            var pattern: u8[>..] = [];
            if contains || kind == "ends-with" { pattern.push('*'); }
            for ch in ooxml::filter_value(filter,col.first) {
                if ch == '*' || ch == '?' || ch == '~' { pattern.push('~'); }
                pattern.push(ch);
            }
            if contains || kind == "begins-with" { pattern.push('*'); }
            filter_custom_xml(prefix,if negative { "notEqual" } else { "equal" },pattern[..],out);
        }
        format(out,"</",prefix,"customFilters>");
    }
}

fn filter_xml(filter: const ooxml::AutoFilter&, prefix: const u8[:], out: u8[>..]&) {
    var area = ooxml::CellRect { .. };
    if !ooxml::parse_rect(filter.refs[..],area) { return; }
    format(out,"<",prefix,"autoFilter ref=\"",ooxml::rect_ref(area)[..],"\"");
    if filter.columns.len == 0 { out.append("/>"); return; }
    out.push('>');
    var order: i64[>..] = [];
    for i in filter.columns.len { order.push(i); }
    sort(order[..]) { a,b => filter.columns[a].column < filter.columns[b].column }
    for i in order {
        let col = filter.columns[i];
        format(out,"<",prefix,"filterColumn colId=\"",col.column,"\">");
        filter_criteria_xml(filter,col,prefix,out);
        format(out,"</",prefix,"filterColumn>");
    }
    format(out,"</",prefix,"autoFilter>");
}

fn open_filter(book: const opc::Book&, target: const u8[:], add: bool,
               sheet: u8[>..]&, filter: ooxml::AutoFilter&) -> const u8[:] {
    let unsupported = "use.office.mutation_path_unsupported";
    if target.len < 2 || target[0] != '/' { return unsupported; }
    let rest = target[1..];
    let slash = find(rest,"/");
    if add && slash >= 0 { return unsupported; }
    if !add {
        if slash <= 0 { return unsupported; }
        let suffix = rest[slash+1..];
        if !ooxml::sheet_equal(suffix,"autofilter") && !ooxml::sheet_equal(suffix,"auto-filter") &&
           !ooxml::sheet_equal(suffix,"filter") { return unsupported; }
    }
    let requested = if add { rest } else { rest[..slash] };
    var sheets = ooxml::SheetList { .. };
    if !ooxml::list_sheets(book,sheets) { return "use.office.spreadsheet_sheet_invalid"; }
    for i in sheets.items.len {
        let name = ooxml::sheet_name(sheets,i);
        if !ooxml::sheet_equal(requested,name) { continue; }
        sheet.clear();
        sheet.append(name);
        if add { return ""; }
        if !ooxml::read_filter(opc::read(book,ooxml::sheet_part(sheets,i)),filter) { return ooxml::FILTER_INVALID; }
        if filter.refs.len == 0 { return "use.office.node_not_found"; }
        if !filter.mutable || filter.unknown { return ooxml::FILTER_UNKNOWN; }
        return "";
    }
    return "use.office.node_not_found";
}

fn filter_geometry(book: const opc::Book&, part: const u8[:], src: const u8[:], area: ooxml::CellRect) -> const u8[:] {
    let issue = check_table_overlap(book,part,area);
    if issue == "use.office.spreadsheet_merge_table_overlap" { return "use.office.spreadsheet_filter_table_overlap"; }
    if issue.len > 0 { return issue; }
    var ranges: ooxml::CellRect[>..] = [];
    if !ooxml::read_merges(src,ranges) || !disjoint_merges(ranges[..]) { return MERGE_INVALID; }
    for rect in ranges {
        if ooxml::overlaps(area,rect) { return "use.office.spreadsheet_filter_merge_overlap"; }
    }
    return "";
}

fn write_filter(book: opc::Book&, sheet_sel: const u8[:], action: const u8[:], filter: const ooxml::AutoFilter&) -> const u8[:] {
    let add = action == "add";
    let remove = action == "remove";
    if !add && !remove && action != "set" { return ooxml::FILTER_USAGE; }
    var part: u8[>..] = [];
    if sheet_sel.len == 0 || find_sheet_part(book,sheet_sel,part) < 0 { return "use.office.node_not_found"; }
    let src = opc::read(book,part[..]);
    var previous = ooxml::AutoFilter { .. };
    if !ooxml::read_filter(src,previous) { return ooxml::FILTER_INVALID; }
    if !remove {
        let invalid = ooxml::validate_filter(filter);
        if invalid.len > 0 { return invalid; }
    }
    if add {
        if previous.refs.len > 0 { return "use.office.spreadsheet_filter_exists"; }
    } else {
        if previous.refs.len == 0 { return "use.office.node_not_found"; }
        if !previous.mutable || previous.unknown { return ooxml::FILTER_UNKNOWN; }
    }
    var out: u8[>..] = [];
    let span = previous.span;
    if remove { format(out,src[..span.start],src[span.end..]); }
    else {
        var area = ooxml::CellRect { .. };
        if !ooxml::parse_rect(filter.refs[..],area) { return "use.office.spreadsheet_filter_range_invalid"; }
        let issue = filter_geometry(book,part[..],src,area);
        if issue.len > 0 { return issue; }
        var roots: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(src,"worksheet",1,roots) || roots.len != 1 { return ooxml::FILTER_INVALID; }
        let root = roots[0];
        let prefix = xlsx_io::prefix(src[root.start..root.end]);
        var entry: u8[>..] = [];
        filter_xml(filter,prefix,entry);
        if add { xlsx_io::insert_child(src,root,worksheet_position(src,root,true,true),entry[..],out); }
        else { format(out,src[..span.start],entry[..],src[span.end..]); }
    }
    if !xml_dom::validate(out[..]) || !opc::set_part(book,part[..],out[..]) { return ooxml::FILTER_INVALID; }
    return "";
}
