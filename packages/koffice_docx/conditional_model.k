// Shared read/edit representation. The kind and operator are SpreadsheetML
// tokens, while thresholds use the CLI's normalized type:value form.
namespace ooxml;
import std;
import encoding.xml;
import koffice_formula;
import koffice_xml;
import .validation;

root struct ConditionalRule {
    kind: u8[>..] = [],
    refs: u8[>..] = [],
    op: u8[>..] = [],
    first: u8[>..] = [],
    second: u8[>..] = [],
    text: u8[>..] = [],
    period: u8[>..] = [],
    fill: u8[>..] = [],
    font_color: u8[>..] = [],
    color: u8[>..] = [],
    min_color: u8[>..] = [],
    mid_color: u8[>..] = [],
    max_color: u8[>..] = [],
    min_value: u8[>..] = [],
    mid_value: u8[>..] = [],
    max_value: u8[>..] = [],
    icon_set: u8[>..] = [],
    thresholds: u8[>..] = [],
    priority: i64 = 0,
    dxf_id: i64 = -1,
    bold: i64 = -1,
    rank: i64 = -1,
    std_dev: i64 = -1,
    min_length: i64 = -1,
    max_length: i64 = -1,
    stop: bool = false,
    percent: bool = false,
    bottom: bool = false,
    equal: bool = false,
    reverse: bool = false,
    above: bool = true,
    show_value: bool = true,
    mutable: bool = true,
    invalid_stop: bool = false,
    invalid_details: bool = false,
    invalid_dxf: u8[>..] = [],
}

fn conditional_index(segment: const u8[:]) -> i64 {
    let bracket = find(segment,"[");
    if bracket <= 0 || !ends_with(segment,"]") { return -1; }
    var name: u8[>..] = [];
    for ch in formula::lower_ascii(segment[..bracket]) {
        if ch != '-' && ch != '_' { name.push(ch); }
    }
    if name[..] != "cf" && name[..] != "conditionalformat" && name[..] != "conditionalformatting" { return -1; }
    let n,ok = parse_int(segment[bracket+1..segment.len-1]);
    return if ok && n > 0 { n } else { -1 };
}

fn conditional_uint(value: const u8[:], upper: i64) -> i64 {
    let n,ok = parse_uint(value);
    if !ok || n > (upper as! u64) { return -1; }
    return n as! i64;
}

// Rules are numbered across containers in document order. Preserve both sets
// of absolute spans so replacing a rule never rewrites its siblings.
fn conditional_spans(src: const u8[:], groups: xml_dom::Span[>..]&, rules: xml_dom::Span[>..]&, strict: bool = true) -> bool {
    rules.clear();
    if !xml_dom::find_spans_at_depth(src,"conditionalFormatting",2,groups) { return false; }
    if groups.len == 0 { return true; }
    var parser = xml::parser_new(src);
    var root = xml::next_token(parser);
    while root.kind != xml::TOK_START_ELEM {
        if root.kind == xml::TOK_ERR || root.kind == xml::TOK_EOF { return false; }
        root = xml::next_token(parser);
    }
    let ns = validation_namespace(src,root);
    let attrs = src[root.data_start..root.data_start+root.data_len];
    var count = 0;
    var priorities: i64[>..] = [];
    var parts: xml_dom::Span[>..] = [];
    var refs: ValidationArea[>..] = [];
    for i in groups.len {
        let g = groups[i];
        let group = src[g.start..g.end];
        var container = xml::parser_new(group);
        let tag = xml::next_token(container);
        if validation_namespace(group,tag,attrs)[..] != ns[..] { continue; }
        let scope = group[tag.data_start..tag.data_start+tag.data_len];
        if strict {
            refs.clear();
            if validation_refs(xml_dom::get_attr(scope,"sqref")[..],1,refs).len > 0 { return false; }
        }
        groups[count] = g;
        count++;
        if !xml_dom::find_spans_at_depth(group,"cfRule",2,parts) { return false; }
        for part in parts {
            let rule = group[part.start..part.end];
            var child = xml::parser_new(rule);
            let t = xml::next_token(child);
            if validation_namespace(rule,t,attrs,scope)[..] != ns[..] { continue; }
            if rules.len >= 65534 { return false; }
            if strict {
                let value = xml_dom::get_attr(rule[t.data_start..t.data_start+t.data_len],"priority");
                let priority = conditional_uint(value[..],4294967295);
                if priority <= 0 { return false; }
                priorities.push(priority);
            }
            rules.push(xml_dom::Span { start: g.start+part.start, end: g.start+part.end,
                       inner_start: g.start+part.inner_start, inner_end: g.start+part.inner_end, depth: 3 });
        }
    }
    groups.resize(count,xml_dom::Span { .. });
    if priorities.len > 1 {
        sort(priorities[..]);
        for i in 1..priorities.len { if priorities[i] == priorities[i-1] { return false; } }
    }
    return true;
}
