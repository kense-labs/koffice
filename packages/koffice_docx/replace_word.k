// A Word selection is a span in one story. Root searches walk stories in
// package-name order, counting occurrences across the selected paragraphs.
namespace ooxml_edit;
import std;
import json;
import koffice_xml;
import koffice_opc;
import .semantic;
import .replace_runs;
import .text_edits;

const WORD_SCOPE_MISSING: const u8[:] = "use.office.node_not_found";
const WORD_SCOPE_INVALID: const u8[:] = "use.office.text_scope_invalid";

fn transform_word(book: opc::Book&, path: const u8[:], m: office_text::Matcher&, changes: office_text::Changes&,
                  parts: u8[>..]&, all_parts: bool) -> const u8[:] {
    var entries: i64[>..] = [];
    var selection = xml_dom::Span { .. };
    if path == "/" {
        for entry,i in book.parts {
            if entry.deleted { continue; }
            let key = opc::name(book,i);
            if key == "word/document.xml" || key == "word/footnotes.xml" || key == "word/endnotes.xml" || key == "word/comments.xml" ||
               (ends_with(key,".xml") && (starts_with(key,"word/header") || starts_with(key,"word/footer"))) { entries.push(i); }
        }
        sort(entries[..]) { a,b => compare(opc::name(book,a),opc::name(book,b)) < 0 }
    } else {
        if ends_with(path,"/") || find(path,"//") >= 0 { return WORD_SCOPE_MISSING; }
        let split_at = find(path[1..],"/")+1;
        let story = if split_at > 0 { path[..split_at] } else { path };
        let key = if story == "/comments" { ooxml::view_related_part(book,"word/document.xml","/comments") }
                  else { ooxml::word_story_part(book,story) };
        let index = opc::index(book,key[..]);
        if index < 0 { return WORD_SCOPE_MISSING; }
        let rest = if split_at > 0 { path[split_at+1..] } else { "" };
        let err = word_text_scope(opc::read(book,key[..]),story,rest,selection);
        if err.len > 0 { return err; }
        entries.push(index);
    }
    var staged = opc::Book { .. };
    if changes.limit == 0 { opc::clone_book(book,staged); }
    var changed: u8[>..] = [];
    for i in entries {
        let key = opc::name(book,i);
        let src = opc::read(book,key);
        if path == "/" { selection = xml_dom::Span { end:src.len, .. }; }
        var copied = 0;
        var out: u8[>..] = [];
        let ok = docx_search::visible_sequences(src,selection.start,selection.end) { seq =>
            let issue = office_text::apply_runs(m,changes,key,src,seq,copied,out,true);
            if issue.len > 0 { return issue; }
        };
        if !ok { return WORD_SCOPE_INVALID; }
        if copied == 0 { continue; }
        out.append(src[copied..]);
        if !xml_dom::validate(out[..]) { return WORD_SCOPE_INVALID; }
        if !opc::set_part(staged,key,out[..]) { return office_text::LIMIT; }
        if all_parts {
            if changed.len > 0 { changed.push(','); }
            json::format_string(changed,str("/",key)[..]);
        } else if changed.len == 0 { format(changed,"/",key); }
    }
    if changes.occurrence > changes.found { return "use.office.text_occurrence_missing"; }
    if changed.len > 0 {
        opc::clone_book(staged,book);
        parts.append(changed[..]);
    }
    return "";
}

fn word_text_scope(src: const u8[:], story: const u8[:], rest: const u8[:], span: xml_dom::Span&) -> const u8[:] {
    if story == "/comments" {
        if rest.len == 0 { return "use.office.text_scope_unsupported"; }
        let index = ooxml::parse_one_based_index(rest,"comment[");
        var comments: xml_dom::Span[>..] = [];
        if index < 1 || rest != str("comment[",index,"]")[..] ||
           !xml_dom::find_spans_at_depth(src,"comment",2,comments) || index > comments.len { return WORD_SCOPE_MISSING; }
        span = comments[index-1];
        return "";
    }
    let segment = rest[rfind(rest,"/")+1..];
    let run = starts_with(segment,"r[") || starts_with(segment,"run[");
    let path = if run && rest.len > segment.len { rest[..rest.len-segment.len-1] } else { rest };
    var attrs: u8[>..] = [];
    if !ooxml::word_location_with_attrs(src,story,path,span,attrs,run) { return WORD_SCOPE_MISSING; }
    if !run { return ""; }
    let name = if starts_with(segment,"run[") { "run[" } else { "r[" };
    let index = ooxml::parse_one_based_index(segment,name);
    if index < 1 || segment != str(name,index,"]")[..] { return WORD_SCOPE_MISSING; }
    let owner = span;
    let link = rfind(path,"/hyperlink[");
    if link >= 0 && !ooxml::word_location(src,story,path[..link],span) { return WORD_SCOPE_MISSING; }
    let paragraph = src[span.start..span.end];
    if ooxml::view_tag(paragraph) != "p" { return WORD_SCOPE_MISSING; }
    var content = ooxml::WordInlines { .. };
    if !ooxml::word_inlines(paragraph,attrs[..],content) { return WORD_SCOPE_INVALID; }
    for item in content.items {
        if item.number != index { continue; }
        let start = span.start;
        if start+item.start < owner.start || start+item.end > owner.end { return WORD_SCOPE_MISSING; }
        span.start = start+item.start;
        span.end = start+item.end;
        return "";
    }
    return WORD_SCOPE_MISSING;
}
