// Presentation replacements are paragraph-local, but the requested
// occurrence is counted across every selected part in package-name order.
namespace ooxml_edit;
import std;
import json;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .replace_slide_scope;
import .replace_runs;
import .text_edits;

const SLIDE_TEXT_LIMIT: const u8[:] = "use.office.text_replacement_limit";
const SLIDE_TEXT_INVALID: const u8[:] = "use.office.text_scope_invalid";

fn replace_slide_text(book: opc::Book&, path: const u8[:], needle: const u8[:], replacement: const u8[:],
                      occurrence: i64, matches: i64&, changed_parts: u8[>..]&, all_parts: bool = true) -> const u8[:] {
    matches = 0;
    changed_parts.clear();
    if !starts_with(path,"/") || path.len > 4096 || find(path,"\\") >= 0 { return "use.office.path_invalid"; }
    for ch in path { if ch < 32 || ch == 127 { return "use.office.path_invalid"; } }
    for segment in split(path,'/') {
        if segment == "." || segment == ".." { return "use.office.path_invalid"; }
    }
    var changes = office_text::Changes { occurrence:occurrence,.. };
    var m,error = office_text::prepare(changes,needle,replacement,false);
    if error.len > 0 { return error; }
    let issue = transform_slides(book,path,m,changes,changed_parts,all_parts);
    matches = if occurrence > 0 && issue.len == 0 { 1 } else { changes.found };
    return issue;
}

fn transform_slides(book: opc::Book&, path: const u8[:], m: office_text::Matcher&, changes: office_text::Changes&,
                    changed_parts: u8[>..]&, all_parts: bool = true) -> const u8[:] {
    changed_parts.clear();
    var parts: i64[>..] = [];
    let error = slide_text_parts(book,path,parts);
    if error.len > 0 { return error; }
    var staged = opc::Book { .. };
    if changes.limit == 0 { opc::clone_book(book,staged); }
    var changed: u8[>..] = [];
    for index in parts {
        let key = opc::name(book,index);
        let part = book.parts[index];
        let src = book.buffer[part.offset..part.offset+part.size];
        var scope = xml_dom::Span { .. };
        let failure = slide_text_scope(src,path,scope);
        if failure.len > 0 { return failure; }
        var updated: u8[>..] = [];
        let issue = replace_slide_part(src,scope,key,m,changes,updated);
        if issue.len > 0 { return issue; }
        if changes.limit > 0 || updated.len == 0 { continue; }
        if !opc::set_part(staged,key,updated[..]) { return SLIDE_TEXT_LIMIT; }
        if all_parts {
            if changed.len > 0 { changed.push(','); }
            json::format_string(changed,str("/",key)[..]);
        } else if changed.len == 0 { format(changed,"/",key); }
    }
    if changes.occurrence > changes.found { return "use.office.text_occurrence_missing"; }
    if changed.len > 0 {
        opc::clone_book(staged,book);
        changed_parts.append(changed[..]);
    }
    return "";
}

// Work on the whole XML stream so inherited namespace declarations remain
// available even for a run selected deep inside a frame.
fn replace_slide_part(src: const u8[:], scope: xml_dom::Span, part: const u8[:], m: office_text::Matcher&,
                      changes: office_text::Changes&, out: u8[>..]&) -> const u8[:] {
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var seq = docx_search::Sequence { .. };
    var paragraph = 0;
    var text = 0;
    var copied = 0;
    loop {
        let start = parser.pos;
        let token = xml::next_token(parser);
        if !xml_dom::step_nest(nest,src,token) { return SLIDE_TEXT_INVALID; }
        if token.kind == xml::TOK_EOF { break; }
        let depth = nest.names.len;
        if token.kind == xml::TOK_START_ELEM {
            let tag = xml_dom::local_name(src[token.name_start..token.name_start+token.name_len]);
            if tag != "p" && tag != "t" { continue; }
            let ns = ooxml::filter_namespace(src,token,nest.names[..depth-1],"");
            if ns[..] != markup::DRAW_NS && ns[..] != "http://purl.oclc.org/ooxml/drawingml/main" { continue; }
            if tag == "p" {
                if paragraph > 0 { return SLIDE_TEXT_INVALID; }
                paragraph = depth;
            } else if paragraph > 0 && token.name_start > scope.start && token.name_start < scope.end {
                text = depth;
            }
        } else if token.kind == xml::TOK_END_ELEM {
            if text == depth+1 { text = 0; }
            if paragraph == depth+1 {
                if seq.parts.len > 0 {
                    let issue = office_text::apply_runs(m,changes,part,src,seq,copied,out);
                    if issue.len > 0 { return issue; }
                }
                seq.text.clear();
                seq.parts.clear();
                paragraph = 0;
            }
        } else if text > 0 && depth == text && (token.kind == xml::TOK_TEXT || token.kind == xml::TOK_CDATA) {
            let first = seq.text.len;
            let raw = src[token.data_start..token.data_start+token.data_len];
            if token.kind == xml::TOK_CDATA { seq.text.append(raw); }
            else if !xml::unescape(raw,seq.text) { return SLIDE_TEXT_INVALID; }
            if seq.text.len > first {
                seq.parts.push(docx_search::Fragment { first:first,last:seq.text.len,start:start,end:parser.pos,attrs:0,attrs_end:0 });
            }
        }
    }
    if copied > 0 { out.append(src[copied..]); }
    return "";
}
