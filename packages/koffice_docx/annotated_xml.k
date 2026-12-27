namespace ooxml;
import std;
import encoding.xml;
import koffice_xml;
import koffice_opc;

fn view_tag(src: const u8[:]) -> const u8[:] {
    var parser = xml::parser_new(src);
    let t = xml::next_token(parser);
    return xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
}

fn view_attr(src: const u8[:], key: const u8[:], fallback: const u8[:] = "") -> u8[>..] {
    if src.len == 0 { return str(fallback); }
    let attrs = validation_attrs(src);
    var pos = 0;
    var name: u8[>..] = [];
    var value: u8[>..] = [];
    while xml::next_attr(attrs,pos,name,value) {
        if xml_dom::local_name(name[..]) == key { return value; }
    }
    return str(fallback);
}

// Preserve sibling order across distinct element names (e.g. paragraphs,
// tables and hyperlinks). Offsets are relative to this fragment.
fn view_children(src: const u8[:], result: xml_dom::Span[>..]&) -> bool {
    result.clear();
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var child = xml_dom::Span { depth: 2, .. };
    loop {
        let before = parser.pos;
        let t = xml::next_token(parser);
        let depth = nest.names.len;
        if !xml_dom::step_nest(nest,src,t) { return false; }
        if t.kind == xml::TOK_EOF { return true; }
        if depth == 1 && (t.kind == xml::TOK_START_ELEM || t.kind == xml::TOK_SELF_CLOSE) {
            child.start = xml_dom::find_tag_open(src,before,t.name_start);
            child.inner_start = parser.pos;
            if t.kind == xml::TOK_SELF_CLOSE {
                child.inner_end = parser.pos;
                child.end = parser.pos;
                result.push(child);
            }
        } else if depth == 2 && t.kind == xml::TOK_END_ELEM {
            child.inner_end = xml_dom::find_tag_open(src,before,t.name_start);
            child.end = parser.pos;
            result.push(child);
        }
    }
}

fn view_first(src: const u8[:], tag: const u8[:], depth: i64 = 2) -> const u8[:] {
    if src.len == 0 { return ""; }
    var parser = xml::parser_new(src);
    var level = 0;
    var found = -1;
    var start = 0;
    loop {
        let before = parser.pos;
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_EOF || t.kind == xml::TOK_ERR { return ""; }
        if t.kind == xml::TOK_END_ELEM {
            level--;
            if level == found && found >= 0 { return src[start..parser.pos]; }
        }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        if found < 0 && (depth == 0 || level+1 == depth) && xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]) == tag {
            start = xml_dom::find_tag_open(src,before,t.name_start);
            if t.kind == xml::TOK_SELF_CLOSE { return src[start..parser.pos]; }
            found = level;
        }
        if t.kind == xml::TOK_START_ELEM { level++; }
    }
}

fn view_copy(props: ViewProperties&, src: const u8[:], name: const u8[:], key: const u8[:]) {
    let value = view_attr(src,name,"\x00");
    if value[..] != "\x00" { view_property(props,key,value[..],true); }
}

fn view_pixels(props: ViewProperties&, src: const u8[:], name: const u8[:], key: const u8[:]) {
    let emu,ok = parse_int(view_attr(src,name)[..]);
    if ok && emu >= 0 { view_property(props,key,str(emu/9525 + (if emu%9525 >= 4763 { 1 } else { 0 }))[..]); }
}

// Walk already validated fragments in constant space. A recursive descent
// retains only a cursor into the parent, never a list of all siblings.
fn view_cursor(src: const u8[:]) -> xml::Parser {
    var parser = xml::parser_new(src);
    loop {
        let tag = xml::next_token(parser);
        if tag.kind != xml::TOK_PI && tag.kind != xml::TOK_COMMENT && tag.kind != xml::TOK_TEXT { return parser; }
    }
}

fn view_next(parser: xml::Parser&) -> const u8[:] {
    var depth = 0;
    var start = 0;
    loop {
        let before = parser.pos;
        let token = xml::next_token(parser);
        if token.kind == xml::TOK_EOF || token.kind == xml::TOK_ERR { return ""; }
        if token.kind == xml::TOK_END_ELEM {
            if depth == 0 { return ""; }
            depth--;
            if depth == 0 { return parser.src[start..parser.pos]; }
        }
        if token.kind != xml::TOK_START_ELEM && token.kind != xml::TOK_SELF_CLOSE { continue; }
        if depth == 0 {
            start = xml_dom::find_tag_open(parser.src,before,token.name_start);
            if token.kind == xml::TOK_SELF_CLOSE { return parser.src[start..parser.pos]; }
        }
        if token.kind == xml::TOK_START_ELEM { depth++; }
    }
}

fn view_related_part(book: const opc::Book&, owner: const u8[:], suffix: const u8[:]) -> u8[>..] {
    let rels = opc::read(book,table_rel_part(owner)[..]);
    var cursor = view_cursor(rels);
    loop {
        let item = view_next(cursor);
        if item.len == 0 { return str(""); }
        if view_tag(item) != "Relationship" || !ends_with(element_attr(item,"Type")[..],suffix) ||
           element_attr(item,"TargetMode")[..] == "External" { continue; }
        return table_rel_target(owner,element_attr(item,"Target")[..]);
    }
}

fn view_leaf(src: const u8[:]) -> u8[>..] {
    var text: u8[>..] = [];
    var parser = view_cursor(src);
    loop {
        let token = xml::next_token(parser);
        if token.kind == xml::TOK_CDATA { text.append(src[token.data_start..token.data_start+token.data_len]); }
        else if token.kind == xml::TOK_TEXT {
            if !xml::unescape(src[token.data_start..token.data_start+token.data_len],text) { return str(""); }
        } else if token.kind != xml::TOK_COMMENT && token.kind != xml::TOK_PI { return text; }
    }
}
