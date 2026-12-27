// Byte offsets refer to decoded paragraph text, never to serialized XML.
// Only the selected paragraph may change. Unsupported structures fail closed.
namespace docx_splice;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .replace_runs;
import .word_inline;
import .word_rewrite;

fn boundary(text: const u8[:], pos: i64) -> bool {
    return pos >= 0 && pos <= text.len && (pos == text.len || (text[pos] & 192) != 128);
}

// A field can start in one paragraph and end in another. Its result may
// consist entirely of ordinary runs, so inspecting the target alone is unsafe.
fn outside_field(before: const u8[:]) -> bool {
    var p = xml::parser_new(before);
    var depth = 0;
    loop {
        let t = xml::next_token(p);
        if t.kind == xml::TOK_ERR { return false; }
        if t.kind == xml::TOK_EOF { return depth == 0; }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        if xml_dom::local_name(before[t.name_start..t.name_start+t.name_len]) != "fldChar" { continue; }
        let kind = xml_dom::get_attr(before[t.data_start..t.data_start+t.data_len], "w:fldCharType");
        if kind[..] == "begin" { depth++; }
        else if kind[..] == "end" { depth--; }
        else if kind[..] != "separate" || depth == 0 { return false; }
        if depth < 0 { return false; }
    }
}

fn marker(tag: const u8[:]) -> bool {
    return tag == "bookmarkStart" || tag == "bookmarkEnd" ||
        tag == "commentRangeStart" || tag == "commentRangeEnd" ||
        tag == "proofErr" || tag == "permStart" || tag == "permEnd";
}

// Index plain Word runs while retaining all formatting and annotation markup.
// A self-closing text node has a raw span of "/>" and no decoded bytes.
fn collect(frag: const u8[:], seq: docx_search::Sequence&, empty_at: i64&, revisions: bool = false,
           bindings: const u8[:] = "") -> bool {
    var revision_at = -1;
    var revision_first = 0;
    var deleted = false;
    var parser = xml::parser_new(frag);
    var props = 0;
    var nest = xml_dom::Nest { .. };
    var run = false;
    var in_text = false;
    var part = docx_search::Fragment { first: 0, last: 0, start: 0, end: 0, attrs: 0, attrs_end: 0 };
    loop {
        let before = parser.pos;
        let t = xml::next_token(parser);
        let depth = nest.names.len;
        if !xml_dom::step_nest(nest,frag,t) { return false; }
        if t.kind == xml::TOK_EOF { return depth == 0 && !in_text; }
        let qname = frag[t.name_start..t.name_start + t.name_len];
        let tag = xml_dom::local_name(qname);
        if t.kind == xml::TOK_TEXT || t.kind == xml::TOK_CDATA {
            let raw = frag[t.data_start..t.data_start + t.data_len];
            if in_text {
                if t.kind == xml::TOK_CDATA { seq.text.append(raw); }
                else if !xml::unescape(raw, seq.text) { return false; }
            } else if props == 0 && trim(raw).len > 0 { return false; }
            continue;
        }
        if t.kind == xml::TOK_COMMENT || t.kind == xml::TOK_PI {
            if in_text { return false; }
            continue;
        }
        if t.kind == xml::TOK_END_ELEM {
            if props > 0 {
                props--;
            } else if tag == "t" {
                part.last = seq.text.len;
                part.end = before;
                if revision_at < 0 { seq.parts.push(part); }
                in_text = false;
            } else if depth == 2 && revision_at >= 0 {
                // Negative attribute offsets identify opaque revision ranges. Keep their
                // visible width for selection, but never edit their text or attributes.
                seq.parts.push(docx_search::Fragment { first: revision_first, last: seq.text.len,
                    start: revision_at, end: parser.pos, attrs: -1, attrs_end: -1 });
                revision_at = -1;
                deleted = false;
            } else if tag == "r" { run = false; }
            continue;
        }
        let opened = t.kind == xml::TOK_START_ELEM;
        if in_text { return false; }
        if props == 0 {
            // Formatting callers without inherited bindings still require canonical w: tags.
            if bindings.len == 0 && !starts_with(qname,"w:") { return false; }
            if !ooxml::word_element(frag,t,nest.names[..depth],bindings) { return false; }
        }
        if props > 0 {
            if ends_with(tag, "Change") || tag == "del" || tag == "ins" ||
                tag == "vanish" || tag == "moveFrom" || tag == "moveTo" { return false; }
            if opened { props++; }
        } else if depth == 0 {
            if tag != "p" { return false; }
        } else if (tag == "pPr" && depth == 1) || (tag == "rPr" && run) {
            if opened { props = 1; }
        } else if revisions && depth == 1 && opened && (tag == "ins" || tag == "del") {
            let attrs = frag[t.data_start..t.data_start+t.data_len];
            let prefix = qname[..qname.len-tag.len];
            if prefix.len == 0 || xml_dom::get_attr(attrs,str(prefix,"id")[..]).len == 0 ||
               xml_dom::get_attr(attrs,str(prefix,"author")[..]).len == 0 { return false; }
            revision_at = before;
            revision_first = seq.text.len;
            deleted = tag == "del";
        } else if tag == "delText" && run && deleted {
            if opened { props = 1; }
        } else if tag == "r" && !run {
            run = opened;
        } else if tag == "t" && run && !deleted {
            let attr_end = t.data_start + t.data_len;
            part = docx_search::Fragment { first: seq.text.len, last: seq.text.len,
                start: if opened { parser.pos } else { attr_end }, end: parser.pos,
                attrs: t.data_start, attrs_end: attr_end };
            if opened { in_text = true; }
            else if revision_at < 0 { seq.parts.push(part); }
        } else if marker(tag) && !run {
            if depth == 1 && (tag == "commentRangeEnd" || tag == "bookmarkEnd") && empty_at < 0 { empty_at = before; }
        } else if tag == "commentReference" && run {
            // The reference is a zero-width marker and must stay in its own run.
        } else if tag != "hyperlink" || depth != 1 {
            return false;
        }
    }
}

fn insert_run(frag: const u8[:], insert: const u8[:], changed: u8[>..]&) {
    let prefix = xml_dom::tag_prefix(frag);
    format(changed,"<",prefix,"r>");
    word_edit::text_element(prefix,insert,changed,false);
    format(changed,"</",prefix,"r>");
}

fn edit_runs(frag: const u8[:], seq: const docx_search::Sequence&, first: i64, finish: i64,
    insert: const u8[:], changed: u8[>..]&) -> bool {
    var copied = 0;
    var used = 0;
    for f in seq.parts {
        if f.attrs < 0 {
            if first < f.last && finish > f.first { return false; }
            if first == finish && (first == f.last || first == f.first) {
                let at = if first == f.last { f.end } else { f.start };
                changed.append(frag[..at]);
                insert_run(frag,insert,changed);
                changed.append(frag[at..]);
                return true;
            }
            continue;
        }
        if first == finish {
            // At a style boundary, typing extends the run on the left.
            if f.last < first || (seq.text.len > 0 && f.last == f.first) { continue; }
        } else if f.last <= first || f.first >= finish || f.last == f.first { continue; }
        let lo = max(first, f.first);
        let hi = min(finish, f.last);
        let stop = if hi == finish { insert.len }
            else { docx_search::portion(seq.text[lo..hi], insert, used) };
        let updated = str(seq.text[f.first..lo], insert[used..stop], seq.text[hi..f.last]);
        used = stop;
        if updated[..] != seq.text[f.first..f.last] {
            if updated.len > 0 && (xml::is_ws(updated[0]) || xml::is_ws(updated[updated.len - 1])) {
                if !docx_search::preserve_spaces(frag, f, changed, copied) { return false; }
            }
            changed.append(frag[copied..f.start]);
            let closed = f.start == f.attrs_end;
            if closed { changed.push('>'); }
            xml::escape_text(updated[..], changed);
            if closed {
                let start = rfind(frag[..f.attrs],"<");
                if start < 0 { return false; }
                format(changed,"</",xml_dom::tag_prefix(frag[start..]),"t>");
            }
            copied = f.end;
        }
        if hi == finish { break; }
    }
    changed.append(frag[copied..]);
    return used == insert.len;
}

fn tracking_disabled(book: const opc::Book&) -> bool {
    let settings = opc::read(book,"word/settings.xml");
    var local: u8[>..] = [];
    var ns: u8[>..] = [];
    var nodes: xml_dom::Span[>..] = [];
    if !xml_dom::root_info(settings,local,ns) || local[..] != "settings" || ns[..] != markup::WORD_NS ||
       !xml_dom::find_spans_at_depth(settings,"trackRevisions",2,nodes) || nodes.len != 1 { return false; }
    let span = nodes[0];
    var parser = xml::parser_new(settings[span.start..span.end]);
    let token = xml::next_token(parser);
    let attrs = settings[span.start+token.data_start..span.start+token.data_start+token.data_len];
    let value = xml_dom::get_attr(attrs,"w:val");
    return value[..] == "false" || value[..] == "0" || value[..] == "off";
}

fn apply(book: opc::Book&, paragraph: i64, first: i64, count: i64, insert: const u8[:], local_edit: bool = false) -> bool {
    if paragraph <= 0 || first < 0 || count < 0 || insert.len > opc::MAX_FILE || !docx_search::valid_text(insert) { return false; }
    let src = opc::read(book, "word/document.xml");
    var paragraphs: xml_dom::Span[>..] = [];
    if !ooxml::word_body_spans(src, "p", paragraphs) || paragraph > paragraphs.len { return false; }
    let p = paragraphs[paragraph - 1];
    if !outside_field(src[..p.start]) { return false; }
    let frag = src[p.start..p.end];
    var seq = docx_search::Sequence { .. };
    var empty_at = -1;
    let bindings = ooxml::word_story_attrs(src);
    if !collect(frag, seq, empty_at, local_edit, bindings[..]) || !boundary(seq.text[..], first) || count > seq.text.len - first { return false; }
    for part in seq.parts {
        if part.attrs < 0 {
            if !tracking_disabled(book) { return false; }
            break;
        }
    }
    let finish = first + count;
    if !boundary(seq.text[..], finish) { return false; }
    if seq.text[first..finish] == insert { return true; }
    var changed: u8[>..] = [];
    if seq.parts.len == 0 {
        var run: u8[>..] = [];
        insert_run(frag,insert,run);
        if empty_at >= 0 {
            format(changed,frag[..empty_at],run[..],frag[empty_at..]);
        } else {
            let span = xml_dom::Span { start: 0, end: frag.len, inner_end: p.inner_end-p.start, .. };
            ooxml::insert_word_child(frag,span,run[..],changed);
        }
    } else if !edit_runs(frag, seq, first, finish, insert, changed) { return false; }
    var actual: u8[>..] = [];
    if !xml_dom::validate(changed[..]) || !xml_dom::extract_t_text(changed[..], actual) { return false; }
    let expected = str(seq.text[..first], insert, seq.text[finish..]);
    if actual[..] != expected[..] { return false; }
    let out = str(src[..p.start], changed[..], src[p.end..]);
    return opc::set_part(book, "word/document.xml", out[..]);
}
