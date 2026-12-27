// Paragraph addressing is shared by semantic reads and text selections.
// A hyperlink occupies one child slot and its runs retain paragraph ordinals.
namespace ooxml;
import std;
import encoding.xml;
import koffice_xml;
import koffice_opc;

struct WordInline {
    start: i64,
    end: i64 = 0,
    first: i64,
    last: i64 = 0,
    number: i64 = 0,
    link: i64 = 0,
    children: i64 = 0,
    scope_off: i64 = 0,
    scope_len: i64 = 0,
}

root struct WordInlines {
    text: u8[>..] = [],
    items: WordInline[>..] = [],
    scopes: xml_dom::Span[>..] = [],
    style: xml_dom::Span = xml_dom::Span { .. },
    alignment: xml_dom::Span = xml_dom::Span { .. },
    count: i64 = 0,
}

fn word_element(src: const u8[:], token: xml::Token, parents: const xml::Token[:], attrs: const u8[:]) -> bool {
    let uri = filter_namespace(src,token,parents,attrs);
    // Legacy fragments may use an unbound w: prefix. An explicit foreign
    // binding must never acquire Word semantics from the prefix alone.
    return uri[..] == markup::WORD_NS || uri[..] == PART_WORD_STRICT ||
           (uri.len == 0 && starts_with(src[token.name_start..token.name_start+token.name_len],"w:"));
}

fn word_fragment(src: const u8[:], attrs: const u8[:]) -> bool {
    var parser = xml::parser_new(src);
    let token = xml::next_token(parser);
    let parents: xml::Token[..1] = [];
    return word_element(src,token,parents[..],attrs);
}

fn word_children(src: const u8[:], attrs: const u8[:], name: const u8[:], spans: xml_dom::Span[>..]&) -> bool {
    if !xml_dom::find_spans_at_depth(src,name,2,spans) { return false; }
    var count = 0;
    for i in spans.len {
        let sp = spans[i];
        if !word_fragment(src[sp.start..sp.end],attrs) { continue; }
        spans[count] = sp;
        count++;
    }
    spans.resize(count,xml_dom::Span { .. });
    return true;
}

fn insert_word_child(src: const u8[:], span: xml_dom::Span, entry: const u8[:], out: u8[>..]&) {
    if span.end == span.inner_end {
        out.append(src[..span.end-2]);
        out.push('>');
        var parser = xml::parser_new(src[span.start..span.end]);
        let tag = xml::next_token(parser);
        let start = span.start+tag.name_start;
        format(out,entry,"</",src[start..start+tag.name_len],">",src[span.end..]);
    } else { format(out,src[..span.inner_end],entry,src[span.inner_end..]); }
}

fn word_body_spans(src: const u8[:], name: const u8[:], spans: xml_dom::Span[>..]&) -> bool {
    var bodies: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"body",2,bodies) || bodies.len != 1 { return false; }
    let body = bodies[0];
    let fragment = src[body.start..body.end];
    let attrs = word_story_attrs(src);
    if !word_fragment(fragment,attrs[..]) || !word_children(fragment,attrs[..],name,spans) { return false; }
    for i in spans.len {
        spans[i].start += body.start;
        spans[i].end += body.start;
        spans[i].inner_start += body.start;
        spans[i].inner_end += body.start;
    }
    return true;
}

// Paragraph fragments start below the document and body elements. Keep the
// nearest declarations first so local aliases shadow the document aliases.
fn word_story_attrs(src: const u8[:]) -> u8[>..] {
    var cursor = xml::parser_new(src);
    var root = src[..0];
    loop {
        let t = xml::next_token(cursor);
        if t.kind == xml::TOK_ERR || t.kind == xml::TOK_EOF { return str(root); }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let tag = xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
        let attrs = src[t.data_start..t.data_start+t.data_len];
        if tag == "document" { root = attrs; continue; }
        if tag == "body" { return str(attrs," ",root); }
        return str(if root.len > 0 { root } else { attrs });
    }
}

fn inherit_word_attrs(attrs: u8[>..]&, fragment: const u8[:]) -> i64 {
    let local = validation_attrs(fragment);
    if find(local,"xmlns") < 0 { return 0; }
    let outer = str(attrs[..]);
    attrs.clear();
    format(attrs,local," ",outer[..]);
    return local.len+1;
}

fn restore_word_attrs(attrs: u8[>..]&, prefix: i64) {
    if prefix == 0 { return; }
    let size = attrs.len-prefix;
    for i in size { attrs[i] = attrs[i+prefix]; }
    attrs.resize(size,0);
}

fn comment_reference_only(run: const u8[:]) -> bool {
    var cursor = view_cursor(run);
    var found = false;
    loop {
        let item = view_next(cursor);
        if item.len == 0 { return found; }
        let tag = view_tag(item);
        if tag == "rPr" { continue; }
        if tag != "commentReference" || found { return false; }
        found = true;
    }
}

fn word_inlines(src: const u8[:], attrs: const u8[:], result: WordInlines&, cell_text: bool = false) -> bool {
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var paragraphs = 0;
    var runs = 0;
    var links = 0;
    var link = -1;
    var nested = 0;
    var run_depth = 0;
    var run = WordInline { start:0,first:0,.. };
    var text_depth = 0;
    var reference = false;
    var properties = false;
    loop {
        let before = parser.pos;
        let t = xml::next_token(parser);
        if !xml_dom::step_nest(nest,src,t) { return false; }
        if t.kind == xml::TOK_EOF { return true; }
        let depth = nest.names.len;
        if t.kind == xml::TOK_TEXT || t.kind == xml::TOK_CDATA {
            if text_depth == 0 || depth != text_depth { continue; }
            let raw = src[t.data_start..t.data_start+t.data_len];
            if t.kind == xml::TOK_CDATA { result.text.append(raw); }
            else if !xml::unescape(raw,result.text) { return false; }
            continue;
        }
        let closing = t.kind == xml::TOK_END_ELEM;
        if !closing && t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let level = depth + (if t.kind == xml::TOK_START_ELEM { 0 } else { 1 });
        if nested > 0 {
            if closing && level == nested { nested = 0; }
            continue;
        }
        if !closing {
            let tag = xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
            if level == 1 { continue; }
            if !cell_text && tag == "p" {
                if t.kind == xml::TOK_START_ELEM { nested = level; }
                continue;
            }
            if level == 2 { properties = false; }
            if !word_element(src,t,nest.names[..level-1],attrs) { continue; }
            if !cell_text && level == 2 && tag == "pPr" {
                properties = true;
            } else if properties && level == 3 && (tag == "pStyle" || tag == "jc") {
                let token = xml_dom::Span { start:xml_dom::find_tag_open(src,before,t.name_start),end:parser.pos,.. };
                if tag == "pStyle" && result.style.end == 0 { result.style = token; }
                if tag == "jc" && result.alignment.end == 0 { result.alignment = token; }
            } else if cell_text && tag == "p" {
                if paragraphs > 0 { result.text.push('\n'); }
                paragraphs++;
            } else if level == 2 && tag == "hyperlink" {
                links++;
                link = result.items.len;
                result.items.push(WordInline { start:xml_dom::find_tag_open(src,before,t.name_start),first:result.text.len,link:links,.. });
                result.count++;
            } else if tag == "r" && run_depth == 0 {
                run_depth = level;
                reference = false;
                run = WordInline { start:xml_dom::find_tag_open(src,before,t.name_start),first:result.text.len,
                                   link:if link < 0 { 0 } else { links },.. };
            } else if run_depth > 0 {
                // Retain references to namespace declarations outside the run.
                // The enclosing paragraph and inline wrappers can rebind prefixes.
                if tag == "rPr" && level == run_depth+1 && run.scope_len == 0 && !cell_text {
                    run.scope_off = result.scopes.len;
                    var position = run_depth-1;
                    while position > 0 {
                        position--;
                        let parent = nest.names[position];
                        let start = parent.data_start;
                        let end = start+parent.data_len;
                        if find(src[start..end],"xmlns") < 0 { continue; }
                        result.scopes.push(xml_dom::Span { start:start,end:end,.. });
                        run.scope_len++;
                    }
                }
                if tag == "commentReference" { reference = true; }
                if tag == "t" || tag == "delText" || tag == "instrText" { text_depth = level; }
                else if tag == "tab" { result.text.push('\t'); }
                else if tag == "br" || tag == "cr" { result.text.push('\n'); }
                else if tag == "noBreakHyphen" { result.text.append("‑"); }
                else if tag == "softHyphen" { result.text.append("\xc2\xad"); }
            }
            if t.kind == xml::TOK_START_ELEM { continue; }
        }
        if level == text_depth { text_depth = 0; }
        if level == run_depth {
            run_depth = 0;
            if cell_text { continue; }
            if reference && comment_reference_only(src[run.start..parser.pos]) { continue; }
            runs++;
            run.number = runs;
            run.end = parser.pos;
            run.last = result.text.len;
            result.items.push(run);
            if link < 0 { result.count++; }
            else { result.items[link].children++; }
        }
        if level == 2 && link >= 0 {
            result.items[link].end = parser.pos;
            result.items[link].last = result.text.len;
            link = -1;
        }
    }
}
