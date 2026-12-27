// Literal search over each uninterrupted sequence of visible Word text.
// Keep an index from decoded UTF-8 to the original XML so only matching text
// is rewritten. Paragraphs, run properties and range markers stay in place.
namespace docx_search;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;

struct Fragment {
    first: i64,
    last: i64,
    start: i64,
    end: i64,
    attrs: i64,
    attrs_end: i64,
}

root struct Sequence {
    text: u8[>..] = [],
    parts: Fragment[>..] = [],
}

fn valid_text(value: const u8[:]) -> bool {
    return xml_dom::valid_text(value);
}

// Keep the original character allocation in every run except the last
// affected one, which receives any additional replacement characters.
fn portion(source: const u8[:], replacement: const u8[:], from: i64) -> i64 {
    var at = from;
    for ch in source {
        if (ch & 192) == 128 { continue; }
        if at >= replacement.len { break; }
        at++;
        while at < replacement.len && (replacement[at] & 192) == 128 { at++; }
    }
    return at;
}

// Leading or trailing whitespace is invisible in Word without xml:space.
fn preserve_spaces(src: const u8[:], f: Fragment, out: u8[>..]&, copied: i64&) -> bool {
    if copied > f.attrs { return true; }
    let attrs = src[f.attrs..f.attrs_end];
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    var pos = 0;
    loop {
        let before = pos;
        if !xml::next_attr(attrs, pos, key, value) {
            if pos != attrs.len { return false; }
            out.append(src[copied..f.attrs_end]);
            copied = f.attrs_end;
            break;
        }
        if key[..] == "xml:space" {
            if value[..] == "preserve" { return true; }
            out.append(src[copied..f.attrs + before]);
            copied = f.attrs + pos;
            break;
        }
    }
    out.append(" xml:space=\"preserve\"");
    return true;
}

fn flush(seq: Sequence&, src: const u8[:], needle: const u8[:], replacement: const u8[:],
    out: u8[>..]&, copied: i64&) -> i64 {
    var hit = find(seq.text[..], needle);
    var count = 0;
    var used = 0;
    var changed: u8[>..] = [];
    for f in seq.parts {
        if hit < 0 { break; }
        if hit >= f.last { continue; }
        changed.clear();
        var cursor = f.first;
        while hit >= 0 && hit < f.last {
            if hit > cursor { changed.append(seq.text[cursor..hit]); }
            let finish = hit + needle.len;
            cursor = min(finish, f.last);
            let stop = if cursor == finish { replacement.len }
                else { portion(seq.text[max(hit, f.first)..cursor], replacement, used) };
            if changed.len + stop - used + out.len > opc::MAX_INFLATED { return -1; }
            changed.append(replacement[used..stop]);
            if cursor < finish { used = stop; break; }
            count++;
            used = 0;
            let next = find(seq.text[finish..], needle);
            hit = if next < 0 { -1 } else { finish + next };
        }
        changed.append(seq.text[cursor..f.last]);
        if changed[..] == seq.text[f.first..f.last] { continue; }
        if changed.len > 0 && (xml::is_ws(changed[0]) || xml::is_ws(changed[changed.len-1])) {
            if !preserve_spaces(src, f, out, copied) { return -1; }
        }
        out.append(src[copied..f.start]);
        xml::escape_text(changed[..], out);
        if out.len > opc::MAX_INFLATED { return -1; }
        copied = f.end;
    }
    seq.parts.clear();
    seq.text.clear();
    return count;
}

fn separates(tag: const u8[:]) -> bool {
    return tag == "p" || tag == "tab" || tag == "br" || tag == "cr" || tag == "ptab" ||
        tag == "drawing" || tag == "pict" || tag == "object" || tag == "sym" ||
        tag == "del" || tag == "moveFrom" || tag == "fldChar" || tag == "fldSimple" ||
        tag == "instrText" || tag == "delText" || tag == "footnoteReference" ||
        tag == "endnoteReference" || tag == "noBreakHyphen" || tag == "softHyphen";
}

// Return the number of non-overlapping replacements. Fail before modifying
// the source package if its XML is malformed or the resulting part is too big.
fn replace_all(book: opc::Book&, needle: const u8[:], replacement: const u8[:]) -> i64 {
    if needle.len == 0 || !valid_text(needle) || !valid_text(replacement) { return -1; }
    let src = opc::read(book, "word/document.xml");
    if src.len == 0 { return -1; }
    var out: u8[>..] = [];
    var copied = 0;
    var count = 0;
    let ok = visible_sequences(src,0,src.len) { seq =>
        let n = flush(seq,src,needle,replacement,out,copied);
        if n < 0 { return -1; }
        count += n;
    };
    if !ok { return -1; }
    if count == 0 || needle == replacement { return count; }
    out.append(src[copied..]);
    if !xml_dom::validate(out[..]) || !opc::set_part(book, "word/document.xml", out[..]) { return -1; }
    return count;
}

fn visible_sequences<F>(src: const u8[:], from: i64, to: i64) -> bool {
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var seq = Sequence { .. };
    var paragraphs = 0;
    var hidden = 0;
    var in_text = false;
    var open = xml::Token { .. };
    var word_elements: bool[..128] = [];
    loop {
        let start = parser.pos;
        let tok = xml::next_token(parser);
        if !xml_dom::step_nest(nest, src, tok) { return false; }
        if tok.kind == xml::TOK_EOF { break; }
        if tok.kind == xml::TOK_TEXT || tok.kind == xml::TOK_CDATA {
            if !in_text { continue; }
            let raw = src[tok.data_start..tok.data_start + tok.data_len];
            let first = seq.text.len;
            if tok.kind == xml::TOK_CDATA { seq.text.append(raw); }
            else if !xml::unescape(raw, seq.text) { return false; }
            if seq.text.len > first {
                seq.parts.push(Fragment { first: first, last: seq.text.len, start: start, end: parser.pos,
                    attrs: open.data_start, attrs_end: open.data_start + open.data_len });
            }
            continue;
        }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE && tok.kind != xml::TOK_END_ELEM { continue; }
        let full = src[tok.name_start..tok.name_start + tok.name_len];
        let tag = xml_dom::local_name(full);
        // Namespace declarations are scoped. Remember the opening tag's
        // resolution because the parser has already popped it at the close.
        var word = false;
        if tok.kind == xml::TOK_END_ELEM {
            word = word_elements[word_elements.len-1];
            word_elements.pop();
        } else {
            let opening = tok.kind == xml::TOK_START_ELEM;
            let parents = nest.names.len-(if opening { 1 } else { 0 });
            if parents == 0 && tag != "document" && tag != "hdr" && tag != "ftr" && tag != "footnotes" &&
               tag != "endnotes" && tag != "comments" { return false; }
            if tag == "t" || separates(tag) {
                word = ooxml::word_element(src,tok,nest.names[..parents],"");
            }
            if opening { word_elements.push(word); }
        }
        if !word { continue; }
        if separates(tag) && seq.parts.len > 0 {
            F(seq);
            seq.parts.clear();
            seq.text.clear();
        }
        if tok.kind == xml::TOK_SELF_CLOSE { continue; }
        let opening = tok.kind == xml::TOK_START_ELEM;
        let delta = if opening { 1 } else { -1 };
        if tag == "p" { paragraphs += delta; }
        if tag == "del" || tag == "moveFrom" { hidden += delta; }
        if tag == "t" {
            in_text = opening && paragraphs > 0 && hidden == 0 && start >= from && start < to;
            if in_text { open = tok; }
        }
    }
    return true;
}
