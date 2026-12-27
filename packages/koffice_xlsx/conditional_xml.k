// The first normalized coordinate anchors relative text and predicate formulas.
// All remaining coordinates reuse that expression through SpreadsheetML sqref.
namespace xlsx_ops;
import std;
import koffice_docx;
import .ops;
import .delimited;
import .validation;

fn conditional_predicate(rule: const ooxml::ConditionalRule&) -> u8[>..] {
    var end = 0;
    while end < rule.refs.len && rule.refs[end] != ':' && rule.refs[end] != ' ' { end++; }
    let cell = rule.refs[..end];
    let kind = rule.kind[..];
    if kind == "containsBlanks" { return str("LEN(TRIM(",cell,"))=0"); }
    if kind == "notContainsBlanks" { return str("LEN(TRIM(",cell,"))>0"); }
    if kind == "containsErrors" { return str("ISERROR(",cell,")"); }
    if kind == "notContainsErrors" { return str("NOT(ISERROR(",cell,"))"); }
    var literal: u8[>..] = [];
    var count = 0;
    for byte in rule.text {
        if byte == '"' { literal.push(byte); count++; }
        if byte < 128 || byte >= 192 { count++; }
        literal.push(byte);
    }
    if kind == "containsText" { return str("NOT(ISERROR(SEARCH(\"",literal[..],"\",",cell,")))"); }
    if kind == "notContainsText" { return str("ISERROR(SEARCH(\"",literal[..],"\",",cell,"))"); }
    let side = if kind == "beginsWith" { "LEFT" } else { "RIGHT" };
    return str(side,"(",cell,",",count,")=\"",literal[..],"\"");
}

fn cf_write_formula(out: u8[>..]&, p: const u8[:], formula: const u8[:], native: bool) {
    format(out,"<",p,"formula>");
    ooxml_rich::escape_xml(formula,out,native);
    format(out,"</",p,"formula>");
}

fn cf_write_threshold(out: u8[>..]&, p: const u8[:], token: const u8[:], native: bool) {
    let colon = find(token,":");
    let kind = if colon < 0 { token } else { token[..colon] };
    format(out,"<",p,"cfvo");
    validation_attr(out,"type",if kind == "number" { "num" } else { kind });
    if colon >= 0 {
        out.append(" val=\"");
        ooxml_rich::escape_xml(token[colon+1..],out,native);
        out.push('"');
    }
    out.append("/>");
}

fn cf_write_color(out: u8[>..]&, p: const u8[:], color: const u8[:]) {
    format(out,"<",p,"color rgb=\"FF",color,"\"/>");
}

fn cf_write_visual(out: u8[>..]&, p: const u8[:], rule: const ooxml::ConditionalRule&, native: bool) {
    let kind = rule.kind[..];
    format(out,"<",p,kind);
    if kind == "dataBar" {
        if !rule.show_value { out.append(" showValue=\"0\""); }
        if rule.min_length >= 0 { format(out," minLength=\"",rule.min_length,"\""); }
        if rule.max_length >= 0 { format(out," maxLength=\"",rule.max_length,"\""); }
    } else if kind == "iconSet" {
        validation_attr(out,"iconSet",rule.icon_set[..]);
        if rule.reverse { out.append(" reverse=\"1\""); }
        if !rule.show_value { out.append(" showValue=\"0\""); }
    }
    out.push('>');
    if kind == "iconSet" {
        for token in split(rule.thresholds[..],';') { cf_write_threshold(out,p,token,native); }
    } else {
        cf_write_threshold(out,p,rule.min_value[..],native);
        if kind == "colorScale" && rule.mid_value.len > 0 { cf_write_threshold(out,p,rule.mid_value[..],native); }
        cf_write_threshold(out,p,rule.max_value[..],native);
        if kind == "dataBar" { cf_write_color(out,p,rule.color[..]); }
        else {
            cf_write_color(out,p,rule.min_color[..]);
            if rule.mid_color.len > 0 { cf_write_color(out,p,rule.mid_color[..]); }
            cf_write_color(out,p,rule.max_color[..]);
        }
    }
    format(out,"</",p,kind,">");
}

fn conditional_xml(p: const u8[:], old: const u8[:], rule: const ooxml::ConditionalRule&, out: u8[>..]&, native: bool = false) {
    let kind = rule.kind[..];
    let text = kind == "containsText" || kind == "notContainsText" || kind == "beginsWith" || kind == "endsWith";
    format(out,"<",p,"cfRule");
    let start = out.len;
    if old.len > 0 {
        copy_import_attrs(old," type dxfId priority stopIfTrue aboveAverage percent bottom operator text timePeriod rank stdDev equalAverage ",out);
    }
    validation_attr(out,"type",kind);
    format(out," priority=\"",rule.priority,"\"");
    if rule.stop { out.append(" stopIfTrue=\"1\""); }
    if rule.dxf_id >= 0 { format(out," dxfId=\"",rule.dxf_id,"\""); }
    if kind == "cellIs" { validation_attr(out,"operator",rule.op[..]); }
    else if text {
        validation_attr(out,"operator",if kind == "notContainsText" { "notContains" } else { kind });
        validation_attr(out,"text",rule.text[..]);
    } else if kind == "top10" {
        format(out," rank=\"",rule.rank,"\"");
        if rule.percent { out.append(" percent=\"1\""); }
        if rule.bottom { out.append(" bottom=\"1\""); }
    } else if kind == "aboveAverage" {
        validation_attr(out,"aboveAverage",if rule.above { "1" } else { "0" });
        if rule.equal { out.append(" equalAverage=\"1\""); }
        if rule.std_dev >= 0 { format(out," stdDev=\"",rule.std_dev,"\""); }
    } else if kind == "timePeriod" { validation_attr(out,"timePeriod",rule.period[..]); }
    if native { native_rule_fields(out,start); }
    out.push('>');
    if kind == "cellIs" || kind == "expression" {
        cf_write_formula(out,p,rule.first[..],native);
        if kind == "cellIs" && rule.second.len > 0 { cf_write_formula(out,p,rule.second[..],native); }
    } else if text || kind == "containsBlanks" || kind == "notContainsBlanks" || kind == "containsErrors" || kind == "notContainsErrors" {
        cf_write_formula(out,p,conditional_predicate(rule)[..],native);
    } else if kind == "dataBar" || kind == "colorScale" || kind == "iconSet" {
        cf_write_visual(out,p,rule,native);
    }
    format(out,"</",p,"cfRule>");
}
