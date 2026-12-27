// Lossless span-preserving XML scanner and surgical editor for OOXML parts.
// Preserves all unedited XML formatting, namespaces, attributes, and unknown tags byte-for-byte.
namespace xml_dom;
import std;
import encoding.xml;
import text.unicode;

struct Span {
    start: i64 = 0,
    end: i64 = 0,
    inner_start: i64 = 0,
    inner_end: i64 = 0,
    depth: i64 = 0,
}

struct Nest {
    names: xml::Token[..128] = [],
    root_seen: bool = false,
}

fn local_name(name: const u8[:]) -> const u8[:] {
    let i = find(name, ":");
    return if i < 0 { name } else { name[i + 1..] };
}

// Prefix with the colon for new children in the same XML namespace.
fn tag_prefix(fragment: const u8[:]) -> const u8[:] {
    var parser = xml::parser_new(fragment);
    let token = xml::next_token(parser);
    let tag = fragment[token.name_start..token.name_start+token.name_len];
    return tag[..find(tag,":")+1];
}

fn get_attr(attrs: const u8[:], key: const u8[:], fallback: const u8[:] = "") -> u8[>..] {
    var pos = 0;
    var field: u8[>..] = [];
    var decoded: u8[>..] = [];
    while xml::next_attr(attrs, pos, field, decoded) {
        if field[..] == key { return decoded; }
    }
    return str(fallback);
}

fn step_nest(st: Nest&, data: const u8[:], tok: xml::Token) -> bool {
    let k = tok.kind;
    if k == xml::TOK_ERR { return false; }
    if k == xml::TOK_START_ELEM || k == xml::TOK_SELF_CLOSE {
        if st.names.len == 0 {
            if st.root_seen { return false; }
            st.root_seen = true;
        }
        if st.names.len >= 128 || tok.name_len > 256 { return false; }
        if k == xml::TOK_START_ELEM { st.names.push(tok); }
    } else if k == xml::TOK_END_ELEM {
        if st.names.len == 0 { return false; }
        let last = st.names[st.names.len - 1];
        if data[last.name_start..last.name_start + last.name_len] != data[tok.name_start..tok.name_start + tok.name_len] {
            return false;
        }
        st.names.pop();
    } else if k == xml::TOK_EOF {
        return st.names.len == 0 && st.root_seen;
    } else if k == xml::TOK_TEXT && st.names.len == 0 && trim(data[tok.data_start..tok.data_start + tok.data_len]).len > 0 {
        return false;
    }
    return true;
}

// XML 1.0 Char applies both to literal text in a part and to decoded
// application strings. Escaping markup cannot make a forbidden code point valid.
fn valid_text(value: const u8[:]) -> bool {
    if !unicode::valid_utf8(value) { return false; }
    each_utf8(value) { cp =>
        if (cp < 32 && cp != 9 && cp != 10 && cp != 13) || cp == 65534 || cp == 65535 { return false; }
    }
    return true;
}

fn validate(data: const u8[:]) -> bool {
    if data.len == 0 || !valid_text(data) ||
        find(data, "<!DOCTYPE") >= 0 || find(data, "<!ENTITY") >= 0 {
        return false;
    }
    var parser = xml::parser_new(data);
    var st = Nest { .. };
    loop {
        let tok = xml::next_token(parser);
        if !step_nest(st, data, tok) { return false; }
        if tok.kind == xml::TOK_EOF { return true; }
    }
}

// Extract root element's local name and namespace URI (if declared via xmlns / xmlns:prefix).
fn root_info(data: const u8[:], out_local: u8[>..]&, out_ns: u8[>..]&) -> bool {
    out_local.clear();
    out_ns.clear();
    var parser = xml::parser_new(data);
    var st = Nest { .. };
    loop {
        let tok = xml::next_token(parser);
        if !step_nest(st, data, tok) { return false; }
        if tok.kind == xml::TOK_EOF { return false; }
        if tok.kind == xml::TOK_START_ELEM || tok.kind == xml::TOK_SELF_CLOSE {
            let full = data[tok.name_start..tok.name_start + tok.name_len];
            let colon = find(full, ":");
            let loc = local_name(full);
            out_local.append(loc);
            let attrs = data[tok.data_start..tok.data_start + tok.data_len];
            if colon >= 0 {
                let ns_key = str("xmlns:", full[..colon]);
                let ns_val = get_attr(attrs, ns_key[..]);
                out_ns.append(ns_val[..]);
            } else {
                let ns_val = get_attr(attrs, "xmlns");
                out_ns.append(ns_val[..]);
            }
            return true;
        }
    }
}

// Find byte spans [start, end) of direct child elements with matching local name at `target_depth`
// (root is depth 1, direct children of root are depth 2, children of <w:body> are depth 3).
fn find_spans_at_depth(data: const u8[:], target_local: const u8[:], target_depth: i64, out: Span[>..]&) -> bool {
    out.clear();
    var parser = xml::parser_new(data);
    var st = Nest { .. };
    var open_start: i64[..128] = [];
    var open_inner: i64[..128] = [];
    var open_match: bool[..128] = [];
    loop {
        let before_pos = parser.pos;
        let tok = xml::next_token(parser);
        if !step_nest(st, data, tok) { return false; }
        if tok.kind == xml::TOK_EOF { return true; }
        let full = data[tok.name_start..tok.name_start + tok.name_len];
        let loc = local_name(full);
        if tok.kind == xml::TOK_START_ELEM {
            let d = st.names.len; // already pushed
            let lt = find_tag_open(data, before_pos, tok.name_start);
            open_start.push(lt);
            open_inner.push(parser.pos);
            open_match.push(d == target_depth && loc == target_local);
        } else if tok.kind == xml::TOK_SELF_CLOSE {
            let d = st.names.len + 1;
            if d == target_depth && loc == target_local {
                let lt = find_tag_open(data, before_pos, tok.name_start);
                out.push(Span { start: lt, end: parser.pos, inner_start: parser.pos, inner_end: parser.pos, depth: d });
            }
        } else if tok.kind == xml::TOK_END_ELEM {
            let idx = open_start.len - 1;
            let s = open_start[idx];
            let ins = open_inner[idx];
            let matched = open_match[idx];
            open_start.pop();
            open_inner.pop();
            open_match.pop();
            if matched {
                let end_lt = find_tag_open(data, before_pos, tok.name_start);
                out.push(Span { start: s, end: parser.pos, inner_start: ins, inner_end: end_lt, depth: target_depth });
            }
        }
    }
}

fn find_tag_open(data: const u8[:], from_pos: i64, name_start: i64) -> i64 {
    var p = name_start;
    while p > from_pos && data[p] != '<' { p--; }
    return p;
}

// Extract concatenated plain text from all <*:t> elements (plus <*:tab/> and <*:br/>) inside a fragment.
fn extract_t_text(fragment: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var parser = xml::parser_new(fragment);
    var in_t = false;
    loop {
        let tok = xml::next_token(parser);
        if tok.kind == xml::TOK_ERR { return false; }
        if tok.kind == xml::TOK_EOF { return true; }
        let loc = local_name(fragment[tok.name_start..tok.name_start + tok.name_len]);
        if tok.kind == xml::TOK_START_ELEM {
            if loc == "t" { in_t = true; }
        } else if tok.kind == xml::TOK_END_ELEM {
            if loc == "t" { in_t = false; }
        } else if tok.kind == xml::TOK_SELF_CLOSE {
            if loc == "tab" { out.push('\t'); }
            else if loc == "br" || loc == "cr" { out.push('\n'); }
        } else if in_t {
            let val = fragment[tok.data_start..tok.data_start + tok.data_len];
            if tok.kind == xml::TOK_TEXT {
                if !xml::unescape(val, out) { return false; }
            } else if tok.kind == xml::TOK_CDATA {
                out.append(val);
            }
        }
    }
}

// Find and optionally replace literal occurrences strictly inside <*:t> text elements,
// keeping all surrounding XML tags, runs, attributes, and formatting lossless.
// If `occurrence == 0`, replaces all occurrences; if `occurrence > 0`, replaces only that 1-based hit.
// If `do_replace == false`, only counts matches without modifying XML.
fn scan_or_replace_t_text(
    src: const u8[:],
    needle: const u8[:],
    replacement: const u8[:],
    occurrence: i64,
    do_replace: bool,
    out_xml: u8[>..]&,
    match_count: i64&
) -> bool {
    out_xml.clear();
    match_count = 0;
    if needle.len == 0 { return false; }
    var parser = xml::parser_new(src);
    var st = Nest { .. };
    var in_t = false;
    var copied = 0;
    loop {
        let tok = xml::next_token(parser);
        if !step_nest(st, src, tok) { return false; }
        if tok.kind == xml::TOK_EOF {
            if do_replace { out_xml.append(src[copied..]); }
            return true;
        }
        let loc = local_name(src[tok.name_start..tok.name_start + tok.name_len]);
        if tok.kind == xml::TOK_START_ELEM {
            if loc == "t" { in_t = true; }
        } else if tok.kind == xml::TOK_END_ELEM {
            if loc == "t" { in_t = false; }
        } else if in_t && tok.kind == xml::TOK_TEXT {
            let raw_val = src[tok.data_start..tok.data_start + tok.data_len];
            var decoded: u8[>..] = [];
            if !xml::unescape(raw_val, decoded) { return false; }
            var rebuilt: u8[>..] = [];
            var pos = 0;
            var local_changed = false;
            while pos <= decoded.len - needle.len {
                let hit = find(decoded[pos..], needle);
                if hit < 0 { break; }
                match_count++;
                let abs_hit = pos + hit;
                if do_replace && (occurrence == 0 || match_count == occurrence) {
                    rebuilt.append(decoded[pos..abs_hit]);
                    rebuilt.append(replacement);
                    local_changed = true;
                } else if do_replace {
                    rebuilt.append(decoded[pos..abs_hit + needle.len]);
                }
                pos = abs_hit + needle.len;
            }
            if local_changed {
                rebuilt.append(decoded[pos..]);
                out_xml.append(src[copied..tok.data_start]);
                xml::escape_text(rebuilt[..], out_xml);
                copied = tok.data_start + tok.data_len;
            }
        }
    }
}

fn replace_span(src: const u8[:], sp: Span, replacement: const u8[:], out: u8[>..]&) {
    out.clear();
    out.append(src[..sp.start]);
    out.append(replacement);
    out.append(src[sp.end..]);
}

fn swap_spans(src: const u8[:], a: Span, b: Span, out: u8[>..]&) -> bool {
    var first = a;
    var second = b;
    if second.start < first.start {
        first = b;
        second = a;
    }
    if first.end > second.start { return false; }
    out.clear();
    out.append(src[..first.start]);
    out.append(src[second.start..second.end]);
    out.append(src[first.end..second.start]);
    out.append(src[first.start..first.end]);
    out.append(src[second.end..]);
    return true;
}

fn parse_rgb(value: const u8[:], out: u8[..6]&) -> bool {
    let rgb = if starts_with(value,"#") { value[1..] } else { value };
    if rgb.len != 6 { return false; }
    for ch in rgb {
        if !ascii::is_digit(ch) && !(ch >= 'a' && ch <= 'f') && !(ch >= 'A' && ch <= 'F') { return false; }
    }
    out.clear();
    for ch in rgb { out.push(if ch >= 'a' { ch-32 } else { ch }); }
    return true;
}
