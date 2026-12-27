// Recognize supported criteria while retaining unsupported filter columns as
// read-only nodes. Unknown child markup must never be lost on set or remove.
namespace ooxml;
import std;
import encoding.xml;
import koffice_xml;
import .validation;

fn filter_attrs(attrs: const u8[:], allowed: const u8[:]) -> bool {
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    var pos = 0;
    while xml::next_attr(attrs,pos,key,value) {
        if key[..] == "xmlns" || starts_with(key[..],"xmlns:") { continue; }
        var found = false;
        for item in split(allowed,' ') { if item == key[..] { found = true; break; } }
        if !found { return false; }
    }
    return true;
}

fn filter_namespace(src: const u8[:], token: xml::Token, parents: const xml::Token[:], root: const u8[:]) -> u8[>..] {
    let name = src[token.name_start..token.name_start+token.name_len];
    let colon = find(name,":");
    var key = str("xmlns");
    if colon >= 0 { format(key,":",name[..colon]); }
    var current = token;
    var pos = parents.len;
    loop {
        let attr = src[current.data_start..current.data_start+current.data_len];
        let ns = xml_dom::get_attr(attr,key[..],"\x00");
        if ns[..] != "\x00" { return ns; }
        if pos == 0 { break; }
        pos--;
        current = parents[pos];
    }
    return xml_dom::get_attr(root,key[..]);
}

fn filter_pattern(filter: AutoFilter&, col: FilterColumn&, raw: const u8[:], negative: bool) -> bool {
    if negative && raw.len == 0 { col.kind.append("non-blanks"); return true; }
    var value: u8[>..] = [];
    var front = false;
    var back = false;
    var i = 0;
    while i < raw.len {
        let ch = raw[i];
        if ch == '~' && i+1 < raw.len { i++; value.push(raw[i]); }
        else if ch == '*' && raw.len > 1 && i == 0 { front = true; }
        else if ch == '*' && raw.len > 1 && i == raw.len-1 { back = true; }
        else if ch == '?' || (ch == '*' && raw.len > 1) { return false; }
        else { value.push(ch); }
        i++;
    }
    if front && back { col.kind.append(if negative { "does-not-contain" } else { "contains" }); }
    else if negative && (front || back) { return false; }
    else if front { col.kind.append("ends-with"); }
    else if back { col.kind.append("begins-with"); }
    else { col.kind.append(if negative { "not-equals" } else { "equals" }); }
    push_filter_value(filter,col,value[..]);
    return true;
}

fn filter_custom(filter: AutoFilter&, col: FilterColumn&, first: const u8[:], second: const u8[:], both: bool) -> bool {
    let op = xml_dom::get_attr(first,"operator","equal");
    let value = xml_dom::get_attr(first,"val","\x00");
    if value[..] == "\x00" { return false; }
    if second.len > 0 {
        let other = xml_dom::get_attr(second,"operator","equal");
        let upper = xml_dom::get_attr(second,"val","\x00");
        if upper[..] == "\x00" { return false; }
        if both && op[..] == "greaterThanOrEqual" && other[..] == "lessThanOrEqual" { col.kind.append("between"); }
        else if !both && op[..] == "lessThan" && other[..] == "greaterThan" { col.kind.append("not-between"); }
        else { return false; }
        push_filter_value(filter,col,value[..]);
        push_filter_value(filter,col,upper[..]);
        return true;
    }
    if op[..] == "equal" || op[..] == "notEqual" { return filter_pattern(filter,col,value[..],op[..] == "notEqual"); }
    if op[..] == "greaterThan" { col.kind.append("greater-than"); }
    else if op[..] == "greaterThanOrEqual" { col.kind.append("greater-than-or-equal"); }
    else if op[..] == "lessThan" { col.kind.append("less-than"); }
    else if op[..] == "lessThanOrEqual" { col.kind.append("less-than-or-equal"); }
    else { return false; }
    push_filter_value(filter,col,value[..]);
    return true;
}

struct FilterCriteria {
    name: u8[..20] = "",
    first: xml::Token = xml::Token { .. },
    second: xml::Token = xml::Token { .. },
    both: bool = false,
    supported: bool = true,
}

fn read_filter_criteria(name: const u8[:], attrs: const u8[:], col: FilterColumn&, state: FilterCriteria&) -> bool {
    if state.name.len > 0 || name.len > 20 { state.supported = false; return true; }
    state.name.append(name);
    if name == "filters" && filter_attrs(attrs,"blank") {
        return validation_bool(xml_dom::get_attr(attrs,"blank","0")[..],col.blanks);
    }
    if name == "customFilters" && filter_attrs(attrs,"and") {
        return validation_bool(xml_dom::get_attr(attrs,"and","0")[..],state.both);
    }
    if name == "dynamicFilter" && filter_attrs(attrs,"type") {
        state.supported = filter_dynamic(xml_dom::get_attr(attrs,"type")[..],col,true);
        col.kind.append("dynamic");
    } else if name == "top10" && filter_attrs(attrs,"top percent val") {
        var top = true;
        var percent = false;
        if !validation_bool(xml_dom::get_attr(attrs,"top","1")[..],top) ||
           !validation_bool(xml_dom::get_attr(attrs,"percent","0")[..],percent) { return false; }
        col.amount = conditional_uint(xml_dom::get_attr(attrs,"val")[..],65535);
        if col.amount < 0 { state.supported = false; }
        col.kind.append(if top { "top" } else { "bottom" });
        if percent { col.amount = min(col.amount,255); col.kind.append("-percent"); }
    } else { state.supported = false; }
    return true;
}

fn finish_filter_column(src: const u8[:], filter: AutoFilter&, col: FilterColumn&, state: FilterCriteria&) {
    if state.supported && state.name[..] == "filters" {
        if col.count > 0 { col.kind.append("values"); }
        else if col.blanks { col.kind.append("blanks"); }
    } else if state.supported && state.name[..] == "customFilters" {
        let a = state.first;
        let b = state.second;
        let first = src[a.data_start..a.data_start+a.data_len];
        let second = src[b.data_start..b.data_start+b.data_len];
        state.supported = a.data_len > 0 && filter_custom(filter,col,first,second,state.both);
    }
    if !state.supported || col.kind.len == 0 {
        col.kind.clear();
        col.kind.append("unsupported");
        col.count = 0;
        filter.mutable = false;
    }
    filter.columns.push(col);
}

fn read_filter_body(src: const u8[:], root: const u8[:], ns: const u8[:], filter: AutoFilter&) -> bool {
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var reading = false;
    var col = FilterColumn { .. };
    var state = FilterCriteria { .. };
    loop {
        let t = xml::next_token(parser);
        let parents = nest.names.len;
        if !xml_dom::step_nest(nest,src,t) { return false; }
        if t.kind == xml::TOK_EOF { return true; }
        if t.kind == xml::TOK_END_ELEM {
            if parents == 2 && reading {
                finish_filter_column(src,filter,col,state);
                reading = false;
            }
            continue;
        }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE {
            if t.kind != xml::TOK_TEXT || trim(src[t.data_start..t.data_start+t.data_len]).len > 0 { filter.unknown = true; }
            continue;
        }
        let name = xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
        let attrs = src[t.data_start..t.data_start+t.data_len];
        // Namespace declarations do not change the reported criteria, but
        // rewriting this subtree would discard locally declared bindings.
        if find(attrs,"xmlns") >= 0 {
            var pos = 0;
            var attr: u8[>..] = [];
            var value: u8[>..] = [];
            while xml::next_attr(attrs,pos,attr,value) {
                if attr[..] == "xmlns" || starts_with(attr[..],"xmlns:") { filter.unknown = true; break; }
            }
        }
        if parents == 0 {
            var rect = CellRect { .. };
            if !parse_rect(xml_dom::get_attr(attrs,"ref")[..],rect) { return false; }
            filter.refs.append(rect_ref(rect)[..]);
            if !filter_attrs(attrs,"ref") { filter.mutable = false; }
            continue;
        }
        if filter_namespace(src,t,nest.names[..parents],root)[..] != ns {
            filter.mutable = false;
            if reading { state.supported = false; }
            continue;
        }
        if parents == 1 {
            if name != "filterColumn" { filter.mutable = false; continue; }
            let id = conditional_uint(xml_dom::get_attr(attrs,"colId")[..],4294967295);
            if id < 0 { return false; }
            if !filter_attrs(attrs,"colId") { filter.mutable = false; }
            col = FilterColumn { column: id, .. };
            state = FilterCriteria { .. };
            reading = t.kind == xml::TOK_START_ELEM;
            if !reading { finish_filter_column(src,filter,col,state); }
        } else if reading && state.supported {
            if parents == 2 {
                if !read_filter_criteria(name,attrs,col,state) { return false; }
            } else if parents == 3 && state.name[..] == "filters" && name == "filter" && filter_attrs(attrs,"val") {
                let value = xml_dom::get_attr(attrs,"val","\x00");
                if value[..] == "\x00" { state.supported = false; }
                else { push_filter_value(filter,col,value[..]); }
            } else if parents == 3 && state.name[..] == "customFilters" && name == "customFilter" &&
                      filter_attrs(attrs,"operator val") && t.data_len > 0 {
                if state.first.data_len == 0 { state.first = t; }
                else if state.second.data_len == 0 { state.second = t; }
                else { state.supported = false; }
            } else { state.supported = false; }
        }
    }
}

fn read_filter(src: const u8[:], filter: AutoFilter&) -> bool {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"autoFilter",2,spans) { return false; }
    if spans.len == 0 { return true; }
    var parser = xml::parser_new(src);
    var tag = xml::next_token(parser);
    while tag.kind != xml::TOK_START_ELEM {
        if tag.kind == xml::TOK_ERR || tag.kind == xml::TOK_EOF { return false; }
        tag = xml::next_token(parser);
    }
    let root = src[tag.data_start..tag.data_start+tag.data_len];
    let ns = validation_namespace(src,tag);
    for span in spans {
        let body = src[span.start..span.end];
        var child = xml::parser_new(body);
        if validation_namespace(body,xml::next_token(child),root)[..] != ns[..] { continue; }
        if filter.refs.len > 0 { return false; }
        filter.span = span;
        if !read_filter_body(body,root,ns[..],filter) { return false; }
        if validate_filter(filter).len > 0 { filter.mutable = false; }
    }
    return true;
}
