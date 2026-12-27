// Plain and formatted edits select the same paragraph/run in the Word
// body, including a paragraph inside a nested table cell.
namespace docx_format;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .semantic;
import .word_edit;
import .replace_word;
import .word_text;
import .format_runs;

fn format_target(book: opc::Book&, target: const u8[:], patch: const RunPatch&, align: const u8[:],
                 set_text: bool, text: const u8[:], portable_xml: bool = false) -> const u8[:] {
    if opc::detect_kind(book) != opc::KIND_WORD { return word_edit::TYPE; }
    if set_text && !docx_search::valid_text(text) { return "use.cli.invalid_usage"; }
    var node: u8[>..] = [];
    let character = has_style(patch);
    if set_text && !character && align.len == 0 { return ooxml_edit::set_word_text(book,target,text,node,portable_xml); }
    if !starts_with(target,"/body/") { return word_edit::TYPE; }
    let last = target[rfind(target,"/")+1..];
    let run = starts_with(last,"r[");
    if (run && align.len > 0) || (!run && (character || !starts_with(last,"p["))) { return word_edit::TYPE; }
    if !run {
        var valid = false;
        for choice in split(ALIGNMENTS,'|') { if align == choice { valid = true; } }
        if !valid { return "use.cli.invalid_usage"; }
    }
    let doc = opc::read(book,word_edit::DOCUMENT);
    var span = xml_dom::Span { .. };
    let err = ooxml_edit::word_text_scope(doc,"/body",target[6..],span);
    if err.len > 0 { return err; }
    if !ooxml::get_node_json(book,target,0,node) { return word_edit::MISSING; }
    if (run || set_text) && !docx_splice::outside_field(doc[..span.start]) { return word_edit::TYPE; }
    let source = doc[span.start..span.end];
    var styled: u8[>..] = [];
    if run {
        if !edit_run(source,patch,set_text,text,styled) { return word_edit::TYPE; }
    } else {
        if !align_paragraph(source,align,styled) { return word_edit::TYPE; }
        if set_text {
            var attrs: u8[>..] = [];
            if !ooxml::word_location_with_attrs(doc,"/body",target[6..],span,attrs) { return word_edit::MISSING; }
            var paragraphs: xml_dom::Span[>..] = [];
            var rewritten: u8[>..] = [];
            if !xml_dom::find_spans_at_depth(styled[..],"p",1,paragraphs) || paragraphs.len != 1 ||
               !word_edit::rewrite_word_paragraph(styled[..],paragraphs[0],attrs,text,rewritten,native_template::matches(book)) { return word_edit::TYPE; }
            styled.clear();
            styled.append(rewritten[..]);
        }
    }
    var updated: u8[>..] = [];
    xml_dom::replace_span(doc,span,styled[..],updated);
    return word_edit::store(book,updated[..],target,node,0);
}

fn align_paragraph(src: const u8[:], alignment: const u8[:], updated: u8[>..]&) -> bool {
    var parser = xml::parser_new(src);
    let root = xml::next_token(parser);
    let empty = root.kind == xml::TOK_SELF_CLOSE;
    var props: xml_dom::Span[>..] = [];
    if src[root.name_start..root.name_start+root.name_len] != "w:p" ||
       !xml_dom::find_spans_at_depth(src,"pPr",2,props) || props.len > 1 { return false; }
    let start = if props.len == 0 { parser.pos } else { props[0].start };
    let end = if props.len == 0 { parser.pos } else { props[0].end };
    if trim(src[parser.pos..start]).len != 0 || (props.len > 0 && !starts_with(src[start..],"<w:pPr")) { return false; }
    if empty { updated.append(src[..parser.pos-2]); updated.push('>'); }
    else { updated.append(src[..start]); }
    let value = if alignment == "justify" { "both" } else { alignment };
    if !put_property(src[start..end],"w:jc",value,false,updated) { return false; }
    if empty { updated.append("</w:p>"); }
    else { updated.append(src[end..]); }
    return true;
}
