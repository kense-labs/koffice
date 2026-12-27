// Local Word paragraph breaks operate on the original story XML. Only
// fragments cut by a boundary need new markup. Anchors and protected
// structures cannot be distributed or duplicated safely.
namespace docx_breaks;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .splice;
import .hyperlinks_opc;
import .validation;
import .format_runs;
import .word_inline;
import .replace_runs;

struct Paragraph {
    start: i64 = 0,
    body: i64 = 0,
    end: i64 = 0,
    empty: bool = false,
}

fn inspect(book: const opc::Book&, src: const u8[:], bindings: const u8[:], p: Paragraph&,
           lines: ooxml::WordInlines&) -> bool {
    var seq = docx_search::Sequence { .. };
    var marker = -1;
    if !docx_splice::collect(src,seq,marker,false,bindings) ||
       !ooxml::word_inlines(src,bindings,lines) || seq.text[..] != lines.text[..] { return false; }
    for item in lines.items {
        if item.number == 0 && item.first == item.last { return false; }
    }
    var scope = str(bindings);
    ooxml::inherit_word_attrs(scope,src);
    var parser = xml::parser_new(src);
    let root = xml::next_token(parser);
    p.start = parser.pos;
    p.body = parser.pos;
    p.empty = root.kind == xml::TOK_SELF_CLOSE;
    p.end = if p.empty { parser.pos } else { rfind(src,"</") };
    var props: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"pPr",2,props) || props.len > 1 { return false; }
    if props.len == 1 {
        if trim(src[p.start..props[0].start]).len > 0 { return false; }
        p.body = props[0].end;
    }
    if p.body > p.end { return false; }
    var token = root;
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    loop {
        if token.kind == xml::TOK_ERR || token.kind == xml::TOK_CDATA ||
           token.kind == xml::TOK_COMMENT || token.kind == xml::TOK_PI { return false; }
        if token.kind == xml::TOK_EOF { return true; }
        if token.kind == xml::TOK_START_ELEM || token.kind == xml::TOK_SELF_CLOSE {
            let name = xml_dom::local_name(src[token.name_start..token.name_start+token.name_len]);
            if name == "sectPr" || name == "commentReference" || docx_splice::marker(name) { return false; }
            let attrs = src[token.data_start..token.data_start+token.data_len];
            var pos = 0;
            while xml::next_attr(attrs,pos,key,value) {
                let k = xml_dom::local_name(key[..]);
                if k == "paraId" || k == "textId" || k == "durableId" || k == "editId" { return false; }
                if k == "id" && !starts_with(key[..],"xmlns:") {
                    let colon = find(key[..],":");
                    if name != "hyperlink" || colon < 1 { return false; }
                    let ns = str("xmlns:",key[..colon]);
                    let inherited = xml_dom::get_attr(scope[..],ns[..]);
                    var rel = ooxml::HyperlinkRel { .. };
                    if xml_dom::get_attr(attrs,ns[..],inherited[..])[..] != ooxml::hyperlink_rel_ns(book) ||
                       !ooxml::read_hyperlink_rel(book,"word/document.xml",value[..],rel) ||
                       rel.kind[..] != "hyperlink" || !rel.external { return false; }
                }
            }
        }
        token = xml::next_token(parser);
    }
}

// Duplicate run properties on both sides while retaining the original
// XML spelling of entities and preserving newly exposed outer spaces.
fn run_piece(run: const u8[:], cut: i64, left: bool, out: u8[>..]&) -> bool {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(run,"t",2,spans) || spans.len == 0 { return false; }
    out.append(run[..spans[0].start]);
    var offset = 0;
    var previous = spans[0].start;
    var text: u8[>..] = [];
    for t in spans {
        out.append(run[previous..t.start]);
        text.clear();
        if !xml::unescape(run[t.inner_start..t.inner_end],text) { return false; }
        let pos = clamp(cut-offset,0,text.len);
        let lo = if left { 0 } else { pos };
        let hi = if left { pos } else { text.len };
        if hi > lo && !docx_format::text_piece(run,t,text[..],lo,hi,out) { return false; }
        offset += text.len;
        previous = t.end;
    }
    out.append(run[previous..]);
    return cut > 0 && cut < offset;
}

fn half(src: const u8[:], p: Paragraph, lines: const ooxml::WordInlines&, cut: i64, left: bool,
        out: u8[>..]&) -> bool {
    if p.empty || (left && cut == lines.text.len) || (!left && cut == 0) { out.append(src); return true; }
    out.append(src[..p.body]);
    if !((left && cut == 0) || (!left && cut == lines.text.len)) {
        var link = -1;
        var found = false;
        for item,i in lines.items {
            if item.number == 0 { link = i; continue; }
            if item.first == item.last || item.first > cut || item.last < cut ||
               (left && item.first == cut) || (!left && item.last == cut) { continue; }
            var close = src[..0];
            if item.link > 0 {
                if link < 0 { return false; }
                let wrapper = lines.items[link];
                let raw = src[wrapper.start..wrapper.end];
                var parser = xml::parser_new(raw);
                let _ = xml::next_token(parser);
                let end = rfind(raw,"</");
                if end < parser.pos { return false; }
                if !left { out.append(raw[..parser.pos]); }
                close = raw[end..];
            }
            if left { out.append(src[p.body..item.start]); }
            let run = src[item.start..item.end];
            if cut == item.first || cut == item.last { out.append(run); }
            else if !run_piece(run,cut-item.first,left,out) { return false; }
            if left { out.append(close); }
            else { out.append(src[item.end..p.end]); }
            found = true;
            break;
        }
        if !found { return false; }
    }
    out.append(src[p.end..]);
    return true;
}

fn paragraph_edit(book: opc::Book&, row: i64, first: i64, count: i64, split: bool) -> bool {
    let src = opc::read(book,"word/document.xml");
    var spans: xml_dom::Span[>..] = [];
    if row < 1 || !ooxml::word_body_spans(src,"p",spans) || row > spans.len { return false; }
    let span = spans[row-1];
    if !docx_splice::outside_field(src[..span.start]) { return false; }
    let current = src[span.start..span.end];
    let scope = ooxml::word_story_attrs(src);
    var p = Paragraph { .. };
    var lines = ooxml::WordInlines { .. };
    if !inspect(book,current,scope[..],p,lines) { return false; }
    var changed: u8[>..] = [];
    var end = span.end;
    var expected: u8[>..] = [];
    if split {
        if !docx_splice::boundary(lines.text[..],first) || count < 0 || count > lines.text.len-first ||
           !docx_splice::boundary(lines.text[..],first+count) { return false; }
        if !half(current,p,lines,first,true,changed) ||
           !half(current,p,lines,first+count,false,changed) { return false; }
        format(expected,lines.text[..first],lines.text[first+count..]);
    } else {
        if row == spans.len || trim(src[span.end..spans[row].start]).len > 0 { return false; }
        end = spans[row].end;
        let next = src[spans[row].start..end];
        var q = Paragraph { .. };
        var right = ooxml::WordInlines { .. };
        if !inspect(book,next,scope[..],q,right) { return false; }
        // The disappearing wrapper may also carry inherited attributes
        // (e.g. xml:lang). Do not silently change the meaning of a moved run.
        if trim(ooxml::validation_attrs(current)) != trim(ooxml::validation_attrs(next)) { return false; }
        let left_props = current[p.start..p.body];
        let right_props = next[q.start..q.body];
        if right_props.len > 0 && left_props != right_props {
            if left_props.len > 0 || trim(current[p.body..p.end]).len > 0 { return false; }
            changed.append(next);
        } else if p.empty { changed.append(next); }
        else { format(changed,current[..p.end],next[q.body..q.end],current[p.end..]); }
        format(expected,lines.text[..],right.text[..]);
    }
    var actual: u8[>..] = [];
    if !xml_dom::extract_t_text(changed[..],actual) || actual[..] != expected[..] { return false; }
    let updated = str(src[..span.start],changed[..],src[end..]);
    return xml_dom::validate(updated[..]) && opc::set_part(book,"word/document.xml",updated[..]);
}
