// XML text rewrites used by plain and formatted Word mutations.
namespace word_edit;
import std;
import encoding.xml;
import koffice_xml;
import .word_inline;
import koffice_grapheme;

// Native Word templates emit only necessary xml:space attributes and
// escape both quotation marks. Preserve the established K serialization
// for packages authored with the workspace template.
fn text_element(prefix: const u8[:], value: const u8[:], out: u8[>..]&, native: bool) {
    var preserve = !native || contains(value,'\t');
    if !preserve {
        var first = -1;
        var last = -1;
        each_utf8(value) { cp =>
            if first < 0 { first = cp; }
            last = cp;
        }
        preserve = first >= 0 && ((grapheme::traits(first) | grapheme::traits(last)) & 128) != 0;
    }
    format(out,"<",prefix,"t",if preserve { " xml:space=\"preserve\"" } else { "" },">");
    if native { ooxml_rich::escape_xml(value,out,true); }
    else { xml::escape_text(value,out); }
    format(out,"</",prefix,"t>");
}

fn text_elements(prefix: const u8[:], value: const u8[:], out: u8[>..]&, native: bool = false) {
    var first = 0;
    var pos = 0;
    while pos <= value.len {
        if pos < value.len && value[pos] != '\r' && value[pos] != '\n' { pos++; continue; }
        if first > 0 { format(out,"<",prefix,"br/>"); }
        text_element(prefix,value[first..pos],out,native);
        if pos+1 < value.len && value[pos] == '\r' && value[pos+1] == '\n' { pos++; }
        pos++;
        first = pos;
    }
}

fn new_run(prefix: const u8[:], text: const u8[:], out: u8[>..]&, native: bool = false) {
    format(out,"<",prefix,"r>");
    text_elements(prefix,text,out,native);
    format(out,"</",prefix,"r>");
}

fn word_text_child(tag: const u8[:]) -> bool {
    return tag == "t" || tag == "tab" || tag == "br" || tag == "cr" ||
           tag == "noBreakHyphen" || tag == "softHyphen";
}

// A discarded run must not take an inline object, field or extension with it.
fn plain_text_run(src: const u8[:], attrs: const u8[:]) -> bool {
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    loop {
        let tok = xml::next_token(parser);
        let depth = nest.names.len;
        if !xml_dom::step_nest(nest,src,tok) { return false; }
        if tok.kind == xml::TOK_EOF { return true; }
        if depth == 0 || (tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE) { continue; }
        if !ooxml::word_element(src,tok,nest.names[..depth],attrs) { return false; }
        let tag = xml_dom::local_name(src[tok.name_start..tok.name_start+tok.name_len]);
        if depth == 1 {
            if tag != "rPr" && !word_text_child(tag) { return false; }
        } else {
            let owner = nest.names[1];
            if xml_dom::local_name(src[owner.name_start..owner.name_start+owner.name_len]) != "rPr" ||
               tag == "rPrChange" { return false; }
        }
    }
}

fn rewrite_word_run(run: const u8[:], attrs: u8[>..]&, value: const u8[:], out: u8[>..]&, native: bool = false) -> bool {
    let prefix = xml_dom::tag_prefix(run);
    var reader = xml::parser_new(run);
    let root = xml::next_token(reader);
    if root.kind == xml::TOK_SELF_CLOSE {
        format(out,run[..run.len-2],">");
        text_elements(prefix,value,out,native);
        format(out,"</",prefix,"r>");
        return true;
    }
    let marker = ooxml::inherit_word_attrs(attrs,run);
    var spans: xml_dom::Span[>..] = [];
    if !ooxml::view_children(run,spans) { return false; }
    var copied = 0;
    var written = false;
    for span in spans {
        let fragment = run[span.start..span.end];
        let tag = ooxml::view_tag(fragment);
        if !ooxml::word_fragment(fragment,attrs[..]) { continue; }
        if tag == "rPr" { continue; }
        if !word_text_child(tag) { return false; }
        out.append(run[copied..span.start]);
        if !written { text_elements(prefix,value,out,native); written = true; }
        copied = span.end;
    }
    if !written {
        let close = rfind(run,"</");
        if close < 0 { return false; }
        out.append(run[..close]);
        text_elements(prefix,value,out,native);
        copied = close;
    }
    out.append(run[copied..]);
    ooxml::restore_word_attrs(attrs,marker);
    return true;
}

fn rewrite_word_paragraph(src: const u8[:], span: xml_dom::Span, attrs: u8[>..]&, value: const u8[:],
                          out: u8[>..]&, native: bool = false) -> bool {
    let paragraph = src[span.start..span.end];
    ooxml::inherit_word_attrs(attrs,paragraph);
    var children: xml_dom::Span[>..] = [];
    if !ooxml::view_children(paragraph,children) { return false; }
    // Retain range boundaries and reference-only runs at their original
    // positions. Only actual text runs participate in the replacement.
    var count = 0;
    var marked = false;
    for i in children.len {
        let child = children[i];
        let entry = paragraph[child.start..child.end];
        if !ooxml::word_fragment(entry,attrs[..]) { marked = true; continue; }
        let tag = ooxml::view_tag(entry);
        if tag == "pPr" { continue; }
        if tag == "bookmarkStart" || tag == "bookmarkEnd" || tag == "commentRangeStart" ||
           tag == "commentRangeEnd" || tag == "proofErr" || tag == "permStart" || tag == "permEnd" ||
           (tag == "r" && ooxml::comment_reference_only(entry)) { marked = true; continue; }
        if tag != "r" { return false; }
        children[count] = child;
        count++;
    }
    let prefix = xml_dom::tag_prefix(paragraph);
    if count == 0 {
        var entry: u8[>..] = [];
        new_run(prefix,value,entry,native);
        ooxml::insert_word_child(src,span,entry[..],out);
        return true;
    }
    var copied = 0;
    for child,i in children[..count] {
        let entry = paragraph[child.start..child.end];
        out.append(src[copied..span.start+child.start]);
        if i == 0 && (marked || count == 1) {
            if !rewrite_word_run(entry,attrs,value,out,native) { return false; }
        } else {
            if !plain_text_run(entry,attrs[..]) { return false; }
            // Empty trailing runs are still selectable via r[N]. Remove them
            // so a later batch cannot edit a stale paragraph child.
            if i == 0 { new_run(prefix,value,out,native); }
        }
        copied = span.start+child.end;
    }
    out.append(src[copied..]);
    return true;
}
