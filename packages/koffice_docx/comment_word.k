namespace ooxml;
import std;
import encoding.xml;
import koffice_xml;
import koffice_opc;

fn anchor_word_comment(book: opc::Book&, target: const u8[:], id: i64) -> const u8[:] {
    let part = "word/document.xml";
    let doc = opc::read(book,part);
    if !starts_with(target,"/body/") { return ANNOTATION_PARENT; }
    let segment = target[rfind(target,"/")+1..];
    let run = parse_one_based_index(segment,"r[");
    let para = if run > 0 { target[..rfind(target,"/")] } else { target };
    if !starts_with(para,"/body/") || parse_one_based_index(para[rfind(para,"/")+1..],"p[") <= 0 { return ANNOTATION_PARENT; }
    var span = xml_dom::Span { .. };
    if !word_location(doc,"/body",para[6..],span) { return ANNOTATION_MISSING; }
    let src = doc[span.start..span.end];
    let prefix = xml_dom::tag_prefix(src);
    let start = str("<",prefix,"commentRangeStart ",prefix,"id=\"",id,"\"/>");
    let end = str("<",prefix,"commentRangeEnd ",prefix,"id=\"",id,"\"/><",prefix,
                  "r><",prefix,"commentReference ",prefix,"id=\"",id,"\"/></",prefix,"r>");
    var out: u8[>..] = [];
    if run <= 0 && span.end == span.inner_end {
        insert_word_link(doc,span,str(start[..],end[..])[..],out);
    } else {
        var begin = span.inner_start;
        var finish = span.inner_end;
        var children: xml_dom::Span[>..] = [];
        if !view_children(src,children) { return ANNOTATION_INVALID; }
        var n = 0;
        for child in children {
            let element = src[child.start..child.end];
            let tag = view_tag(element);
            if run <= 0 && tag == "pPr" { begin = span.start+child.end; break; }
            if run <= 0 { continue; }
            if tag == "r" {
                if view_first(element,"commentReference").len > 0 { continue; }
                n++;
                if n == run { begin = span.start+child.start; finish = span.start+child.end; break; }
            } else if tag == "hyperlink" {
                var runs: xml_dom::Span[>..] = [];
                if !xml_dom::find_spans_at_depth(element,"r",2,runs) { return ANNOTATION_INVALID; }
                if run <= n+runs.len {
                    let item = runs[run-n-1];
                    begin = span.start+child.start+item.start;
                    finish = span.start+child.start+item.end;
                    n = run;
                    break;
                }
                n += runs.len;
            }
        }
        if run > 0 && run != n { return ANNOTATION_MISSING; }
        format(out,doc[..begin],start[..],doc[begin..finish],end[..],doc[finish..]);
    }
    if !xml_dom::validate(out[..]) || !opc::set_part(book,part,out[..]) { return ANNOTATION_INVALID; }
    return "";
}

fn remove_word_anchors(book: opc::Book&, id: const u8[:]) -> bool {
    let part = "word/document.xml";
    let src = opc::read(book,part);
    var parser = xml::parser_new(src);
    var out: u8[>..] = [];
    var copy = 0;
    var run = -1;
    var inner = -1;
    loop {
        let before = parser.pos;
        let token = xml::next_token(parser);
        if token.kind == xml::TOK_ERR { return false; }
        if token.kind == xml::TOK_EOF { break; }
        if token.kind != xml::TOK_START_ELEM && token.kind != xml::TOK_SELF_CLOSE { continue; }
        let name = xml_dom::local_name(src[token.name_start..token.name_start+token.name_len]);
        let at = xml_dom::find_tag_open(src,before,token.name_start);
        if name == "r" { run = at; inner = parser.pos; continue; }
        if name != "commentReference" && name != "commentRangeStart" && name != "commentRangeEnd" { continue; }
        if view_attr(src[at..parser.pos],"id")[..] != id { continue; }
        var begin = at;
        if token.kind == xml::TOK_START_ELEM {
            let close = xml::next_token(parser);
            if close.kind != xml::TOK_END_ELEM { return false; }
        }
        if name == "commentReference" && inner == at && run >= copy {
            var look = xml::parser_new(src[parser.pos..]);
            let close = xml::next_token(look);
            if close.kind == xml::TOK_END_ELEM {
                begin = run;
                let _ = xml::next_token(parser);
            }
        }
        out.append(src[copy..begin]);
        copy = parser.pos;
    }
    if copy == 0 { return true; }
    out.append(src[copy..]);
    return xml_dom::validate(out[..]) && opc::set_part(book,part,out[..]);
}

fn write_word_comment(book: opc::Book&, key: const u8[:], target: const u8[:], items: const xml_dom::Span[:],
                      index: i64, edit: const CommentEdit&) -> const u8[:] {
    let src = opc::read(book,key);
    let root = view_first(src,"comments",1);
    if root.len == 0 { return ANNOTATION_INVALID; }
    var entry: u8[>..] = [];
    if index < items.len {
        let span = items[index];
        let p = xml_dom::tag_prefix(src[span.start..span.end]);
        var attrs = ViewProperties { .. };
        view_property(attrs,str(p,"author")[..],edit.author[..]);
        view_property(attrs,str(p,"initials")[..],edit.initials[..]);
        return update_note_text(book,key,span,attrs,edit.text[..]);
    }
    var id = 0;
    for item in items {
        let n,ok = parse_int(view_attr(src[item.start..item.end],"id")[..]);
        if ok && n >= 4294967295 { return "use.office.comment_id_exhausted"; }
        if ok && n >= id { id = n+1; }
    }
    let p = xml_dom::tag_prefix(root);
    format(entry,"<",p,"comment ",p,"id=\"",id,"\" ",p,"author=\"");
    xml::escape_attr(edit.author[..],entry);
    if edit.initials.len > 0 {
        format(entry,"\" ",p,"initials=\"");
        xml::escape_attr(edit.initials[..],entry);
    }
    format(entry,"\"><",p,"p><",p,"r><",p,"t>");
    xml::escape_text(edit.text[..],entry);
    format(entry,"</",p,"t></",p,"r></",p,"p></",p,"comment>");
    if !annotation_append(book,key,"comments",1,entry[..]) { return ANNOTATION_INVALID; }
    return anchor_word_comment(book,target,id);
}
