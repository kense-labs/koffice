// Differential formats are independent of the cell's ordinary style index.
namespace ooxml;
import std;
import encoding.xml;
import koffice_formula;
import koffice_xml;
import koffice_opc;
import .conditional_model;

fn conditional_rgb(value: const u8[:], out: u8[>..]&) -> bool {
    if value.len != 6 && value.len != 8 { return false; }
    for ch in value {
        if !(ch >= '0' && ch <= '9') && !(ch >= 'a' && ch <= 'f') && !(ch >= 'A' && ch <= 'F') { return false; }
    }
    out.clear();
    out.append(formula::upper_ascii(value[value.len-6..])[..]);
    return true;
}

// The editor reuses only owned DXFs. A semantic read can still expose the
// recognizable subset of a record containing unsupported properties.
fn read_dxf(src: const u8[:], rule: ConditionalRule&, strict: bool = true) -> bool {
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var fill = false;
    var solid = false;
    var font = false;
    var prefix: u8[..256] = "";
    loop {
        let t = xml::next_token(parser);
        if !xml_dom::step_nest(nest,src,t) { return false; }
        if t.kind == xml::TOK_EOF {
            if fill && rule.fill.len == 0 { rule.mutable = false; }
            return true;
        }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let depth = nest.names.len + (if t.kind == xml::TOK_SELF_CLOSE { 1 } else { 0 });
        let full = src[t.name_start..t.name_start+t.name_len];
        let local = xml_dom::local_name(full);
        let ns = full[..full.len-local.len];
        let attrs = src[t.data_start..t.data_start+t.data_len];
        if depth == 1 {
            if local != "dxf" { return false; }
            prefix.append(ns);
        }
        if strict && (ns != prefix[..] || (depth <= 2 && trim(attrs).len > 0)) { rule.mutable = false; }
        if depth == 2 {
            if fill && rule.fill.len == 0 { rule.mutable = false; }
            font = local == "font";
            fill = local == "fill";
            if !fill && !font { rule.mutable = false; }
            if fill { rule.fill.clear(); }
        } else if depth == 3 && font {
            if local == "b" {
                let value = formula::lower_ascii(xml_dom::get_attr(attrs,"val","1")[..]);
                rule.bold = if value[..] == "0" || value[..] == "false" || value[..] == "no" || value[..] == "off" { 0 } else { 1 };
                if strict && value[..] != "0" && value[..] != "1" && value[..] != "true" && value[..] != "false" { rule.mutable = false; }
            } else if local == "color" {
                if !conditional_rgb(xml_dom::get_attr(attrs,"rgb")[..],rule.font_color) && strict { rule.mutable = false; }
            } else if strict || local == "i" || local == "strike" || local == "u" ||
                      local == "vertAlign" || local == "name" || local == "sz" { rule.mutable = false; }
        } else if depth == 3 && fill {
            solid = local == "patternFill" && xml_dom::get_attr(attrs,"patternType")[..] == "solid";
            if !solid { rule.mutable = false; }
        } else if depth == 4 && fill && solid && local == "fgColor" {
            if !conditional_rgb(xml_dom::get_attr(attrs,"rgb")[..],rule.fill) { rule.mutable = false; }
        }
    }
}

root struct DifferentialStyles {
    loaded: bool = false,
    offset: i64 = 0,
    items: xml_dom::Span[>..] = [],
}

fn resolve_dxf(book: const opc::Book&, styles: DifferentialStyles&, rule: ConditionalRule&) -> bool {
    let src = opc::read(book,"xl/styles.xml");
    if !styles.loaded {
        if src.len > 0 {
            var groups: xml_dom::Span[>..] = [];
            if !xml_dom::find_spans_at_depth(src,"dxfs",2,groups) || groups.len > 1 { return false; }
            if groups.len == 1 {
                let group = groups[0];
                styles.offset = group.start;
                if !xml_dom::find_spans_at_depth(src[group.start..group.end],"dxf",2,styles.items) ||
                   styles.items.len > 65000 { return false; }
            }
        }
        styles.loaded = true;
    }
    if rule.dxf_id < 0 || rule.dxf_id >= styles.items.len {
        rule.mutable = false;
        return true;
    }
    let span = styles.items[rule.dxf_id];
    return read_dxf(src[styles.offset+span.start..styles.offset+span.end],rule,false);
}
