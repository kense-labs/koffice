// Semantic properties are shared by the query predicates and emitted nodes.
namespace ooxml;
import std;
import json;
import koffice_formula;
import koffice_xml;
import koffice_opc;
import .conditional;

const CONDITIONAL_FIELDS: const u8[:] = "type ref priority stopIfTrue dxfId nativeMutable fill fontBold fontColor operator formula formula1 formula2 text rank percent bottom above equal standardDeviations period min mid max minColor midColor maxColor color showValue minLength maxLength iconSet thresholds reverse";

fn conditional_field(rule: const ConditionalRule&, key: const u8[:], value: u8[>..]&) -> bool {
    value.clear();
    let kind = rule.kind[..];
    if key == "type" { value.append(kind); }
    else if key == "ref" { value.append(rule.refs[..]); }
    else if key == "priority" && rule.priority > 0 { format(value,rule.priority); }
    else if key == "stopIfTrue" && !rule.invalid_stop { format(value,rule.stop); }
    else if key == "dxfId" {
        if rule.dxf_id >= 0 { format(value,rule.dxf_id); }
        else { value.append(rule.invalid_dxf[..]); }
    } else if key == "nativeMutable" { format(value,rule.mutable); }
    else if key == "fill" { value.append(rule.fill[..]); }
    else if key == "fontBold" && rule.bold >= 0 { format(value,rule.bold == 1); }
    else if key == "fontColor" { value.append(rule.font_color[..]); }
    else if key == "operator" { value.append(rule.op[..]); }
    else if key == "rank" && rule.rank > 0 { format(value,rule.rank); }
    else if rule.invalid_details { return false; }
    else if key == "formula" && kind == "expression" { value.append(rule.first[..]); }
    else if key == "formula1" && kind == "cellIs" { value.append(rule.first[..]); }
    else if key == "formula2" { value.append(rule.second[..]); }
    else if key == "text" { value.append(rule.text[..]); }
    else if key == "percent" && kind == "top10" { format(value,rule.percent); }
    else if key == "bottom" && kind == "top10" { format(value,rule.bottom); }
    else if key == "above" && kind == "aboveAverage" { format(value,rule.above); }
    else if key == "equal" && kind == "aboveAverage" { format(value,rule.equal); }
    else if key == "standardDeviations" && rule.std_dev >= 0 { format(value,rule.std_dev); }
    else if key == "period" { value.append(rule.period[..]); }
    else if key == "min" { value.append(rule.min_value[..]); }
    else if key == "mid" { value.append(rule.mid_value[..]); }
    else if key == "max" { value.append(rule.max_value[..]); }
    else if key == "minColor" { value.append(rule.min_color[..]); }
    else if key == "midColor" { value.append(rule.mid_color[..]); }
    else if key == "maxColor" { value.append(rule.max_color[..]); }
    else if key == "color" { value.append(rule.color[..]); }
    else if key == "showValue" && (kind == "dataBar" || kind == "iconSet") { format(value,rule.show_value); }
    else if key == "minLength" && rule.min_length >= 0 { format(value,rule.min_length); }
    else if key == "maxLength" && rule.max_length >= 0 { format(value,rule.max_length); }
    else if key == "iconSet" { value.append(rule.icon_set[..]); }
    else if key == "thresholds" { value.append(rule.thresholds[..]); }
    else if key == "reverse" && kind == "iconSet" { format(value,rule.reverse); }
    return value.len > 0 || key == "ref" || key == "type";
}

fn conditional_node(sheet: const u8[:], index: i64, rule: const ConditionalRule&, out: u8[>..]&) {
    var info: u8[>..] = [];
    var value: u8[>..] = [];
    for key in split(CONDITIONAL_FIELDS,' ') {
        if !conditional_field(rule,key,value) { continue; }
        info.push(if info.len == 0 { '{' } else { ',' });
        format(info,"\"",key,"\":");
        json::format_string(info,value[..]);
    }
    info.push('}');
    append_node_json(out,str("/",sheet,"/cf[",index,"]"),"conditionalFormatting","conditional-formatting",
                     rule.refs[..],0,"",info[..],str(rule.kind[..]," (",rule.refs[..],")"));
}

fn get_conditional(book: const opc::Book&, sheet: const u8[:], src: const u8[:], index: i64, out: u8[>..]&) -> bool {
    var groups: xml_dom::Span[>..] = [];
    var rules: xml_dom::Span[>..] = [];
    if !conditional_spans(src,groups,rules,false) || index < 1 || index > rules.len { return false; }
    let item = rules[index-1];
    for group in groups {
        if item.start < group.inner_start || item.end > group.inner_end { continue; }
        var rule = ConditionalRule { .. };
        if !read_conditional(book,src,group,item,rule) { return false; }
        conditional_node(sheet,index,rule,out);
        return true;
    }
    return false;
}

fn conditional_matches(sheet: const u8[:], index: i64, rule: const ConditionalRule&, filters: const u8[:]) -> bool {
    var cursor = 0;
    var key: u8[>..] = [];
    var expected: u8[>..] = [];
    var value: u8[>..] = [];
    var presence = false;
    while cursor < filters.len {
        if !next_sheet_filter(filters,cursor,key,expected,presence) { return false; }
        value.clear();
        if sheet_equal(key[..],"text") || sheet_equal(key[..],"value") { value.append(rule.refs[..]); }
        else if sheet_equal(key[..],"path") { format(value,"/",sheet,"/cf[",index,"]"); }
        else {
            for field in split(CONDITIONAL_FIELDS,' ') {
                if !sheet_equal(key[..],field) { continue; }
                if !conditional_field(rule,field,value) { return false; }
                break;
            }
        }
        if value.len == 0 { return false; }
        if presence {
            if value[..] == "false" { return false; }
        } else {
            var start = 0;
            while start < expected.len && expected[start] == '#' { start++; }
            if !sheet_equal(value[..],expected[start..]) { return false; }
        }
    }
    return true;
}

fn query_conditional(book: const opc::Book&, sheets: const SheetList&, filters: const u8[:], limit: i64,
                     out: u8[>..]&, total: i64&) -> bool {
    var groups: xml_dom::Span[>..] = [];
    var rules: xml_dom::Span[>..] = [];
    var styles = DifferentialStyles { .. };
    for i in sheets.items.len {
        let sheet = sheet_name(sheets,i);
        let src = opc::read(book,sheet_part(sheets,i));
        if !conditional_spans(src,groups,rules,false) { return false; }
        if !append_conditional_rules(book,sheet,src,groups[..],rules[..],styles,filters,limit,out,total) { return false; }
    }
    return true;
}

fn append_conditional_rules(book: const opc::Book&, sheet: const u8[:], src: const u8[:],
                            groups: const xml_dom::Span[:], rules: const xml_dom::Span[:],
                            styles: DifferentialStyles&, filters: const u8[:], limit: i64,
                            out: u8[>..]&, total: i64&) -> bool {
    var g = 0;
    for item,j in rules {
        if total >= limit && filters.len == 0 { total += rules.len-j; break; }
        while g < groups.len && item.start >= groups[g].end { g++; }
        if g == groups.len { return false; }
        var rule = ConditionalRule { .. };
        if !read_conditional_cached(book,src,groups[g],item,styles,rule) { return false; }
        if !conditional_matches(sheet,j+1,rule,filters) { continue; }
        total++;
        if total > limit { continue; }
        if out.len > 0 { out.push(','); }
        conditional_node(sheet,j+1,rule,out);
    }
    return true;
}
