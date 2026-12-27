// The replay wire format stores RGB channels and thresholds as structured
// values, and omits fields whose defaults are implied by the rule type.
namespace office_dump;
import std;
import json;
import hex;
import koffice_xml;
import koffice_opc;
import .semantic;

fn ranges(out: u8[>..]&, refs: const u8[:]) {
    if out[out.len-1] != '{' { out.push(','); }
    out.append("\"ranges\":[");
    for item in split(refs,' ') {
        if item.len == 0 { continue; }
        if out[out.len-1] != '[' { out.push(','); }
        json::format_string(out,item);
    }
    out.push(']');
}

fn validation(out: u8[>..]&, value: const ooxml::ValidationRule&) {
    out.append(",\"validation\":{");
    field(out,"type",value.kind[..]);
    ranges(out,value.refs[..]);
    optional(out,"operator",value.op[..]);
    optional(out,"formula1",value.first[..]);
    optional(out,"formula2",value.second[..]);
    if !value.blank { out.append(",\"allowBlank\":false"); }
    if !value.input { out.append(",\"showInput\":false"); }
    if !value.alert { out.append(",\"showError\":false"); }
    if !value.dropdown { out.append(",\"inCellDropdown\":false"); }
    optional(out,"promptTitle",value.prompt_title[..]);
    optional(out,"prompt",value.prompt[..]);
    optional(out,"errorTitle",value.error_title[..]);
    optional(out,"error",value.message[..]);
    if value.style[..] != "stop" { field(out,"errorStyle",value.style[..]); }
    out.append("}}");
}

fn color(out: u8[>..]&, key: const u8[:], rgb: const u8[:]) -> bool {
    var raw: u8[>..] = [];
    if rgb.len != 6 || !hex::decode(raw,rgb) { return false; }
    if out[out.len-1] != '{' { out.push(','); }
    format(out,"\"",key,"\":{\"red\":",raw[0] as i64,",\"green\":",raw[1] as i64,",\"blue\":",raw[2] as i64,"}");
    return true;
}

fn threshold(out: u8[>..]&, token: const u8[:]) {
    let colon = find(token,":");
    out.push('{');
    field(out,"kind",if colon < 0 { token } else { token[..colon] });
    if colon >= 0 { field(out,"value",token[colon+1..]); }
    out.push('}');
}

fn conditional(out: u8[>..]&, rule: const ooxml::ConditionalRule&) -> bool {
    out.append(",\"conditionalFormat\":{");
    ranges(out,rule.refs[..]);
    if rule.stop { out.append(",\"stopIfTrue\":true"); }
    out.append(",\"rule\":{");
    let kind = rule.kind[..];
    field(out,"type",if kind == "expression" { "formula" } else if kind == "top10" { "top" } else { kind });
    optional(out,"operator",rule.op[..]);
    if kind == "expression" { field(out,"formula",rule.first[..]); }
    if kind == "cellIs" {
        field(out,"formula1",rule.first[..]);
        optional(out,"formula2",rule.second[..]);
    }
    optional(out,"text",rule.text[..]);
    optional(out,"period",rule.period[..]);
    if kind == "top10" {
        format(out,",\"rank\":",rule.rank);
        if rule.percent { out.append(",\"percent\":true"); }
        if rule.bottom { out.append(",\"bottom\":true"); }
    }
    if kind == "aboveAverage" {
        if !rule.above { out.append(",\"above\":false"); }
        if rule.equal { out.append(",\"equal\":true"); }
        if rule.std_dev >= 0 { format(out,",\"standardDeviations\":",rule.std_dev); }
    }
    if kind == "dataBar" && !color(out,"color",rule.color[..]) { return false; }
    if kind == "dataBar" || kind == "colorScale" {
        out.append(",\"min\":");
        threshold(out,rule.min_value[..]);
        if kind == "colorScale" && !color(out,"minColor",rule.min_color[..]) { return false; }
        if rule.mid_value.len > 0 {
            out.append(",\"mid\":");
            threshold(out,rule.mid_value[..]);
            if !color(out,"midColor",rule.mid_color[..]) { return false; }
        }
        out.append(",\"max\":");
        threshold(out,rule.max_value[..]);
        if kind == "colorScale" && !color(out,"maxColor",rule.max_color[..]) { return false; }
    }
    if kind == "iconSet" {
        field(out,"iconSet",rule.icon_set[..]);
        out.append(",\"thresholds\":[");
        for token in split(rule.thresholds[..],';') {
            if out[out.len-1] != '[' { out.push(','); }
            threshold(out,token);
        }
        out.push(']');
        if rule.reverse { out.append(",\"reverse\":true"); }
    }
    if !rule.show_value { out.append(",\"showValue\":false"); }
    if rule.min_length >= 0 { format(out,",\"minLength\":",rule.min_length); }
    if rule.max_length >= 0 { format(out,",\"maxLength\":",rule.max_length); }
    if rule.fill.len > 0 || rule.font_color.len > 0 || rule.bold >= 0 {
        out.append(",\"format\":{");
        if rule.fill.len > 0 && !color(out,"fill",rule.fill[..]) { return false; }
        if rule.font_color.len > 0 && !color(out,"fontColor",rule.font_color[..]) { return false; }
        if rule.bold >= 0 {
            if out[out.len-1] != '{' { out.push(','); }
            format(out,"\"bold\":",rule.bold == 1);
        }
        out.push('}');
    }
    out.append("}}}");
    return true;
}

fn sheet_rules(book: const opc::Book&, src: const u8[:], sheet: const u8[:], plan: Plan&) -> bool {
    var groups: xml_dom::Span[>..] = [];
    var rules: xml_dom::Span[>..] = [];
    var styles = ooxml::DifferentialStyles { .. };
    if !ooxml::conditional_spans(src,groups,rules) { return false; }
    var g = 0;
    for item,i in rules {
        while g < groups.len && groups[g].end <= item.start { g++; }
        var rule = ooxml::ConditionalRule { .. };
        if g >= groups.len || !ooxml::read_conditional_cached(book,src,groups[g],item,styles,rule) ||
           !rule.mutable || rule.priority != i+1 {
            format(plan.path,sheet,"/cf[",i+1,"]");
            return false;
        }
        if !start(plan,"add-conditional-format") { return false; }
        field(plan.mutations,"sheet",sheet);
        if !conditional(plan.mutations,rule) { return false; }
    }
    if !ooxml::validation_spans(src,groups,rules) { return false; }
    for item,i in rules {
        var rule = ooxml::ValidationRule { .. };
        if !ooxml::read_validation(src[item.start..item.end],rule) {
            format(plan.path,sheet,"/dataValidation[",i+1,"]");
            return false;
        }
        if !start(plan,"add-data-validation") { return false; }
        field(plan.mutations,"sheet",sheet);
        validation(plan.mutations,rule);
    }
    return true;
}
