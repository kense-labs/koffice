// Legacy SpreadsheetML visual rules encode thresholds and colors as parallel
// sequences. Their order is significant even when the endpoint types coincide.
namespace ooxml;
import std;
import koffice_xml;
import .conditional_model;
import .conditional_dxf;
import .validation;

const CF_ICON_SETS: const u8[:] = "3Arrows|3ArrowsGray|3Flags|3TrafficLights1|3TrafficLights2|3Signs|3Symbols|3Symbols2|4Arrows|4ArrowsGray|4RedToBlack|4Rating|4TrafficLights|5Arrows|5ArrowsGray|5Rating|5Quarters";

fn conditional_token(choices: const u8[:], value: const u8[:]) -> bool {
    for token in split(choices,'|') { if token == value { return true; } }
    return false;
}

fn read_threshold(src: const u8[:], out: u8[>..]&) -> bool {
    let attrs = validation_attrs(src);
    let kind = xml_dom::get_attr(attrs,"type");
    if !conditional_token("min|max|num|percent|percentile|formula",kind[..]) { return false; }
    let value = xml_dom::get_attr(attrs,"val");
    out.append(if kind[..] == "num" { "number" } else { kind[..] });
    if value.len > 0 { format(out,":",value[..]); }
    return true;
}

fn read_icons(src: const u8[:], thresholds: const xml_dom::Span[:], rule: ConditionalRule&) -> bool {
    let attrs = validation_attrs(src);
    let icons = xml_dom::get_attr(attrs,"iconSet","3TrafficLights1");
    if !conditional_token(CF_ICON_SETS,icons[..]) || thresholds.len != icons[0]-'0' { return false; }
    if !validation_bool(xml_dom::get_attr(attrs,"reverse","0")[..],rule.reverse) ||
       !validation_bool(xml_dom::get_attr(attrs,"showValue","1")[..],rule.show_value) { return false; }
    var tokens: u8[>..] = [];
    for sp,i in thresholds {
        if i > 0 { tokens.push(';'); }
        let start = tokens.len;
        if !read_threshold(src[sp.start..sp.end],tokens) { return false; }
        // A formula containing the separator cannot be round-tripped as
        // the CLI's semicolon-separated list without changing the formula.
        if contains(tokens[start..],';') { rule.mutable = false; }
    }
    rule.icon_set.append(icons[..]);
    rule.thresholds.append(tokens[..]);
    return true;
}

fn read_visual(src: const u8[:], rule: ConditionalRule&) -> bool {
    var parts: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,rule.kind[..],2,parts) || parts.len != 1 { return false; }
    let visual = src[parts[0].start..parts[0].end];
    var stops: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(visual,"cfvo",2,stops) { return false; }
    if rule.kind[..] == "iconSet" { return read_icons(visual,stops[..],rule); }
    let bar = rule.kind[..] == "dataBar";
    if stops.len != 2 && (bar || stops.len != 3) { return false; }
    if !xml_dom::find_spans_at_depth(visual,"color",2,parts) || parts.len != (if bar { 1 } else { stops.len }) { return false; }
    for sp,i in parts {
        let rgb = xml_dom::get_attr(validation_attrs(visual[sp.start..sp.end]),"rgb");
        if bar {
            if !conditional_rgb(rgb[..],rule.color) { return false; }
        } else if i == 0 {
            if !conditional_rgb(rgb[..],rule.min_color) { return false; }
        } else if i == parts.len-1 {
            if !conditional_rgb(rgb[..],rule.max_color) { return false; }
        } else if !conditional_rgb(rgb[..],rule.mid_color) { return false; }
    }
    let last = stops[stops.len-1];
    if !read_threshold(visual[stops[0].start..stops[0].end],rule.min_value) ||
       !read_threshold(visual[last.start..last.end],rule.max_value) { return false; }
    if stops.len == 3 && !read_threshold(visual[stops[1].start..stops[1].end],rule.mid_value) { return false; }
    if bar {
        let attrs = validation_attrs(visual);
        if !validation_bool(xml_dom::get_attr(attrs,"showValue","1")[..],rule.show_value) { return false; }
        let low = xml_dom::get_attr(attrs,"minLength");
        let high = xml_dom::get_attr(attrs,"maxLength");
        if low.len > 0 {
            rule.min_length = conditional_uint(low[..],100);
            if rule.min_length < 0 { rule.mutable = false; return true; }
        }
        if high.len > 0 {
            rule.max_length = conditional_uint(high[..],100);
            if rule.max_length < 0 { rule.mutable = false; }
        }
    }
    return true;
}
