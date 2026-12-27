// Paragraph and run writes preserve formatting and annotation boundaries.
// Mixed-content paragraphs must be edited through a narrower target.
namespace ooxml_edit;
import std;
import koffice_opc;
import koffice_xml;
import .word_edit;
import .word_tables;
import .replace_runs;
import .replace_word;
import .splice;
import .semantic;

// The desktop appends an actual paragraph even when the document starts
// with a blank one. Group consecutive writes without re-reading the package.
root struct WordParagraphs {
    body: xml_dom::Span = xml_dom::Span { .. },
    attrs: u8[>..] = [],
    declaration: u8[>..] = [],
    entries: u8[>..] = [],
}

fn queue_paragraph(book: const opc::Book&, pending: WordParagraphs&, text: const u8[:]) -> bool {
    if pending.entries.len == 0 {
        let src = opc::read(book,word_edit::DOCUMENT);
        pending.attrs.clear();
        if word_edit::lookup(src,"/body",pending.body,pending.attrs).len > 0 { return false; }
        let body = src[pending.body.start..pending.body.end];
        pending.declaration.clear();
        pending.declaration.append(ooxml_rich::word_declaration(body,pending.attrs[..])[..]);
    }
    format(pending.entries,"<w:p",pending.declaration[..],"><w:r>");
    word_edit::text_element("w:",text,pending.entries,false);
    pending.entries.append("</w:r></w:p>");
    return true;
}

fn flush_paragraphs(book: opc::Book&, pending: WordParagraphs&) -> bool {
    if pending.entries.len == 0 { return true; }
    let src = opc::read(book,word_edit::DOCUMENT);
    var out: u8[>..] = [];
    if !word_edit::insert_block(src,pending.body,pending.attrs[..],pending.entries[..],out) ||
       !opc::set_part(book,word_edit::DOCUMENT,out[..]) { return false; }
    pending.entries.clear();
    return true;
}

fn insert_paragraph(book: opc::Book&, parent: const u8[:], text: const u8[:],
                    path: u8[>..]&, node: u8[>..]&, portable_xml: bool = false) -> const u8[:] {
    if opc::detect_kind(book) != opc::KIND_WORD { return word_edit::TYPE; }
    if parent != "/" && parent != "/body" { return word_edit::PATH; }
    if !docx_search::valid_text(text) { return "use.cli.invalid_usage"; }
    let src = opc::read(book,word_edit::DOCUMENT);
    var body = xml_dom::Span { .. };
    var attrs: u8[>..] = [];
    let err = word_edit::lookup(src,"/body",body,attrs);
    if err.len > 0 { return err; }
    let fragment = src[body.start..body.end];
    var children: xml_dom::Span[>..] = [];
    if !ooxml::view_children(fragment,children) { return word_edit::XML_ERROR; }
    let native = native_template::matches(book) || (portable_xml && portable_paragraphs(fragment,attrs[..],children[..]));
    var placeholder = true;
    var count = 0;
    var first = xml_dom::Span { .. };
    for child in children {
        let entry = fragment[child.start..child.end];
        let tag = ooxml::view_tag(entry);
        if !ooxml::word_fragment(entry,attrs[..]) { placeholder = false; continue; }
        if tag == "p" { first = child; count++; }
        else if tag != "sectPr" { placeholder = false; }
    }
    var updated: u8[>..] = [];
    var entry: u8[>..] = [];
    if placeholder && count == 1 && first.end == first.inner_end {
        word_edit::new_run(xml_dom::tag_prefix(fragment[first.start..first.end]),text,entry,native);
        updated.append(src[..body.start]);
        ooxml::insert_word_child(fragment,first,entry[..],updated);
        updated.append(src[body.end..]);
    } else {
        plain_paragraph(xml_dom::tag_prefix(fragment),text,entry,native);
        if !word_edit::insert_block(src,body,attrs[..],entry[..],updated) { return word_edit::XML_ERROR; }
        count++;
    }
    path.clear();
    format(path,"/body/p[",count,"]");
    return word_edit::store(book,updated[..],path[..],node,1);
}

fn plain_paragraph(prefix: const u8[:], text: const u8[:], out: u8[>..]&, native: bool) {
    format(out,"<",prefix,"p>");
    word_edit::new_run(prefix,text,out,native);
    format(out,"</",prefix,"p>");
}

// Only switch writers when every existing body paragraph is byte-for-byte
// reproducible in the requested form. Preserve older or unknown encodings.
fn portable_paragraphs(body: const u8[:], attrs: const u8[:], children: const xml_dom::Span[:]) -> bool {
    var value: u8[>..] = [];
    var rendered: u8[>..] = [];
    for child in children {
        let item = body[child.start..child.end];
        if ooxml::view_tag(item) != "p" || !ooxml::word_fragment(item,attrs) { continue; }
        value.clear();
        rendered.clear();
        if !xml_dom::extract_t_text(item,value) { return false; }
        plain_paragraph(xml_dom::tag_prefix(item),value[..],rendered,true);
        if rendered[..] != item { return false; }
    }
    return true;
}

fn portable_body(src: const u8[:]) -> bool {
    var body = xml_dom::Span { .. };
    var attrs: u8[>..] = [];
    if word_edit::lookup(src,"/body",body,attrs).len > 0 { return false; }
    let fragment = src[body.start..body.end];
    var children: xml_dom::Span[>..] = [];
    return ooxml::view_children(fragment,children) && portable_paragraphs(fragment,attrs[..],children[..]);
}

fn set_word_text(book: opc::Book&, target: const u8[:], text: const u8[:], node: u8[>..]&,
                 portable_xml: bool = false) -> const u8[:] {
    if opc::detect_kind(book) != opc::KIND_WORD { return word_edit::TYPE; }
    if !docx_search::valid_text(text) { return "use.cli.invalid_usage"; }
    let src = opc::read(book,word_edit::DOCUMENT);
    let native = native_template::matches(book) ||
                 (portable_xml && starts_with(target,"/body/p[") && portable_body(src));
    let slash = rfind(target,"/");
    let run = slash > 0 && starts_with(target[slash..],"/r[");
    let parent = if run { target[..slash] } else { target };
    var span = xml_dom::Span { .. };
    var attrs: u8[>..] = [];
    let error = word_edit::lookup(src,parent,span,attrs);
    if error.len > 0 { return error; }
    let container = src[span.start..span.end];
    let tag = ooxml::view_tag(container);
    var updated: u8[>..] = [];
    if run {
        if ooxml::parse_one_based_index(target[slash..],"/r[") <= 0 { return word_edit::INVALID; }
        if tag != "p" && tag != "hyperlink" { return word_edit::MISSING; }
        let issue = word_text_scope(src,"/body",target[6..],span);
        if issue.len > 0 { return issue; }
        if !docx_splice::outside_field(src[..span.start]) { return word_edit::TYPE; }
        let paragraph = if tag == "hyperlink" { parent[..rfind(parent,"/")] } else { parent };
        var p = xml_dom::Span { .. };
        if !ooxml::word_location(src,"/body",paragraph[6..],p) { return word_edit::MISSING; }
        ooxml::inherit_word_attrs(attrs,src[p.start..p.end]);
        if tag == "hyperlink" { ooxml::inherit_word_attrs(attrs,container); }
        updated.append(src[..span.start]);
        if !word_edit::rewrite_word_run(src[span.start..span.end],attrs,text,updated,native) { return word_edit::TYPE; }
        updated.append(src[span.end..]);
    } else {
        if tag == "tc" {
            var paragraphs: xml_dom::Span[>..] = [];
            if !ooxml::word_children(container,attrs[..],"p",paragraphs) || paragraphs.len == 0 {
                return "use.office.word_table_cell_invalid";
            }
            let offset = span.start;
            span = paragraphs[0];
            span.start += offset;
            span.end += offset;
            span.inner_start += offset;
            span.inner_end += offset;
        } else if tag != "p" { return word_edit::TYPE; }
        if !docx_splice::outside_field(src[..span.start]) || !word_edit::rewrite_word_paragraph(src,span,attrs,text,updated,native) {
            return word_edit::TYPE;
        }
    }
    return word_edit::store(book,updated[..],target,node,0);
}
