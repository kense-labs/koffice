// Read existing rules without evaluating predicates or changing source XML.
namespace ooxml;
import std;
import encoding.xml;
import koffice_xml;
import koffice_opc;
import .cell_range;
import .validation;
import .conditional_model;
import .conditional_visual;
import .conditional_dxf;

const CF_OPERATORS: const u8[:] = "between|notBetween|equal|notEqual|greaterThan|greaterThanOrEqual|lessThan|lessThanOrEqual";
const CF_PERIODS: const u8[:] = "today|yesterday|tomorrow|last7Days|thisWeek|lastWeek|nextWeek|thisMonth|lastMonth|nextMonth";

fn conditional_details(src: const u8[:], rule: ConditionalRule&) -> bool {
    let attrs = validation_attrs(src);
    let kind = rule.kind[..];
    if kind == "cellIs" || kind == "expression" {
        if kind == "cellIs" {
            let op = xml_dom::get_attr(attrs,"operator");
            if !conditional_token(CF_OPERATORS,op[..]) { return false; }
            rule.op.append(op[..]);
        }
        var formulas: xml_dom::Span[>..] = [];
        let pair = rule.op[..] == "between" || rule.op[..] == "notBetween";
        if !xml_dom::find_spans_at_depth(src,"formula",2,formulas) || formulas.len != (if pair { 2 } else { 1 }) {
            return false;
        }
        if !direct_xml_text(src[formulas[0].inner_start..formulas[0].inner_end],rule.first) { return false; }
        return !pair || direct_xml_text(src[formulas[1].inner_start..formulas[1].inner_end],rule.second);
    }
    if conditional_token("containsText|notContainsText|beginsWith|endsWith",kind) {
        rule.text.append(xml_dom::get_attr(attrs,"text")[..]);
        return rule.text.len > 0;
    }
    if kind == "top10" {
        rule.rank = conditional_uint(xml_dom::get_attr(attrs,"rank")[..],4294967295);
        return rule.rank > 0 && validation_bool(xml_dom::get_attr(attrs,"percent","0")[..],rule.percent) &&
               validation_bool(xml_dom::get_attr(attrs,"bottom","0")[..],rule.bottom);
    }
    if kind == "aboveAverage" {
        if !validation_bool(xml_dom::get_attr(attrs,"aboveAverage","1")[..],rule.above) ||
           !validation_bool(xml_dom::get_attr(attrs,"equalAverage","0")[..],rule.equal) { return false; }
        let dev = xml_dom::get_attr(attrs,"stdDev");
        if dev.len > 0 {
            rule.std_dev = conditional_uint(dev[..],3);
            if rule.std_dev < 0 { rule.mutable = false; }
        }
        return true;
    }
    if kind == "timePeriod" {
        let period = xml_dom::get_attr(attrs,"timePeriod");
        if !conditional_token(CF_PERIODS,period[..]) { return false; }
        rule.period.append(period[..]);
        return true;
    }
    if kind == "dataBar" || kind == "colorScale" || kind == "iconSet" { return read_visual(src,rule); }
    return conditional_token("duplicateValues|uniqueValues|containsBlanks|notContainsBlanks|containsErrors|notContainsErrors",kind);
}

fn conditional_reference(value: const u8[:], out: u8[>..]&) -> bool {
    var valid = true;
    var count = 0;
    var i = 0;
    while i < value.len {
        if value[i] == ' ' || (value[i] >= 9 && value[i] <= 13) { i++; continue; }
        let start = i;
        while i < value.len && value[i] != ' ' && (value[i] < 9 || value[i] > 13) { i++; }
        if count == 1024 { out.clear(); out.append(value); return false; }
        var rect = CellRect { .. };
        if count > 0 { out.push(' '); }
        if parse_rect(value[start..i],rect) { out.append(rect_ref(rect)[..]); }
        else { out.append(value[start..i]); valid = false; }
        count++;
    }
    if count == 0 { out.append(value); return false; }
    return valid;
}

fn read_conditional_cached(book: const opc::Book&, src: const u8[:], group: xml_dom::Span, item: xml_dom::Span,
                           styles: DifferentialStyles&, rule: ConditionalRule&) -> bool {
    let scope = validation_attrs(src[group.start..group.end]);
    rule.mutable = conditional_reference(xml_dom::get_attr(scope,"sqref")[..],rule.refs);
    let target = src[item.start..item.end];
    let attrs = validation_attrs(target);
    rule.kind.append(xml_dom::get_attr(attrs,"type","unknown")[..]);
    rule.priority = conditional_uint(xml_dom::get_attr(attrs,"priority")[..],4294967295);
    if rule.priority <= 0 { rule.mutable = false; }
    if !validation_bool(xml_dom::get_attr(attrs,"stopIfTrue","0")[..],rule.stop) {
        rule.mutable = false;
        rule.invalid_stop = true;
    }
    let dxf = xml_dom::get_attr(attrs,"dxfId");
    if dxf.len > 0 {
        rule.dxf_id = conditional_uint(dxf[..],9223372036854775807);
        if rule.dxf_id < 0 { rule.invalid_dxf.append(dxf[..]); }
        if !resolve_dxf(book,styles,rule) { return false; }
    }
    if !conditional_details(target,rule) {
        rule.mutable = false;
        rule.invalid_details = true;
    }
    return true;
}

fn read_conditional(book: const opc::Book&, src: const u8[:], group: xml_dom::Span, item: xml_dom::Span,
                    rule: ConditionalRule&) -> bool {
    var styles = DifferentialStyles { .. };
    return read_conditional_cached(book,src,group,item,styles,rule);
}
