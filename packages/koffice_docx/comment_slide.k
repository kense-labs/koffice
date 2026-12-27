namespace ooxml;
import std;
import text.unicode;
import encoding.xml;
import koffice_xml;
import koffice_opc;

fn slide_initials(author: const u8[:], out: u8[>..]&) {
    let multiple = contains(author,' ');
    var at = 0;
    var first = true;
    var count = 0;
    var cp: u32 = 0;
    var width = 0;
    while at < author.len && count < (if multiple { 3 } else { 2 }) {
        if !unicode::decode_rune(author,at,cp,width) { break; }
        at += width;
        if cp == 32 { first = true; continue; }
        if multiple && !first { continue; }
        if cp >= 'a' && cp <= 'z' { cp -= 32; }
        if cp < 128 && !(cp >= 'A' && cp <= 'Z') && !(cp >= '0' && cp <= '9') { continue; }
        if !unicode::encode_rune(cp,out) { break; }
        first = false;
        count++;
    }
    if out.len == 0 { out.push('?'); }
}

fn slide_comment_authors(book: opc::Book&, add: bool, part: u8[>..]&) -> const u8[:] {
    let owner = "ppt/presentation.xml";
    var rid: u8[>..] = [];
    if !annotation_part(book,owner,"commentAuthors",part,rid) { return ANNOTATION_LINK; }
    if part.len > 0 { return ""; }
    if !add { return "use.office.comment_author_part_missing"; }
    var tag: u8[>..] = [];
    var ns: u8[>..] = [];
    if !xml_dom::root_info(opc::read(book,owner),tag,ns) { return ANNOTATION_INVALID; }
    let body = str("<p:cmAuthorLst xmlns:p=\"",ns[..],"\"/>");
    return create_annotation_part(book,owner,"commentAuthors","ppt/commentAuthors",".xml",
        "presentationml.commentAuthors",body[..],part,rid);
}

fn presentation_author(book: opc::Book&, authors: const u8[:], author: const u8[:], initials: const u8[:],
                       old_id: const u8[:], attrs: ViewProperties&) -> const u8[:] {
    let src = opc::read(book,authors);
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"cmAuthor",2,spans) { return ANNOTATION_INVALID; }
    var id = -1;
    var next = 0;
    var selected = -1;
    var highest = 0;
    for sp,i in spans {
        let item = src[sp.start..sp.end];
        let n,ok = parse_int(view_attr(item,"id")[..]);
        if !ok || n < 0 || n > 4294967295 { return "use.office.comment_author_invalid"; }
        next = max(next,n+1);
        if view_attr(item,"name")[..] != author || view_attr(item,"initials")[..] != initials { continue; }
        id = n;
        selected = i;
        let last,valid = parse_int(view_attr(item,"lastIdx","0")[..]);
        if !valid || last < 0 { return "use.office.comment_author_invalid"; }
        highest = last;
    }
    if id < 0 { id = next; }
    if id > 4294967295 { return "use.office.comment_author_id_exhausted"; }
    let value = str(id);
    if value[..] == old_id { return ""; }
    // The author's comment index is shared by all slides, including files in
    // which the author list's lastIdx lags the actual comment records.
    var slides = SheetList { .. };
    if !list_slides(book,slides) { return ANNOTATION_INVALID; }
    for _,i in slides.items {
        let part = view_related_part(book,sheet_part(slides,i),"/comments");
        if part.len == 0 { continue; }
        let notes = opc::read(book,part[..]);
        var cursor = view_cursor(notes);
        loop {
            let entry = view_next(cursor);
            if entry.len == 0 { break; }
            if view_tag(entry) != "cm" || view_attr(entry,"authorId")[..] != value[..] { continue; }
            let index,ok = parse_int(view_attr(entry,"idx")[..]);
            if ok { highest = max(index,highest); }
        }
    }
    if highest >= 4294967295 { return "use.office.comment_index_exhausted"; }
    let idx = str(highest+1);
    view_property(attrs,"authorId",value[..]);
    view_property(attrs,"idx",idx[..]);
    var entry: u8[>..] = [];
    if selected >= 0 {
        var props = ViewProperties { .. };
        view_property(props,"lastIdx",idx[..]);
        comment_patch(src,spans[selected],props,"",entry);
        if !annotation_replace(book,authors,spans[selected],entry[..]) { return ANNOTATION_INVALID; }
    } else {
        let p = xml_dom::tag_prefix(view_first(src,"cmAuthorLst",1));
        format(entry,"<",p,"cmAuthor id=\"",id,"\" name=\"");
        xml::escape_attr(author,entry);
        entry.append("\" initials=\"");
        xml::escape_attr(initials,entry);
        format(entry,"\" lastIdx=\"",idx[..],"\" clrIdx=\"",id%8,"\"/>");
        if !annotation_append(book,authors,"cmAuthorLst",1,entry[..]) { return ANNOTATION_INVALID; }
    }
    return "";
}

fn write_slide_comment(book: opc::Book&, key: const u8[:], index: i64, add: bool,
                       edit: const CommentEdit&) -> const u8[:] {
    var items: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(opc::read(book,key),"cm",2,items) { return ANNOTATION_INVALID; }
    var attrs = ViewProperties { .. };
    if add || edit.author.len > 0 || edit.initials.len > 0 {
        var authors: u8[>..] = [];
        let error = slide_comment_authors(book,add,authors);
        if error.len > 0 { return error; }
        var author = str(edit.author[..]);
        var initials = str(edit.initials[..]);
        var old: u8[>..] = [];
        if !add {
            let span = items[index];
            old.append(view_attr(opc::read(book,key)[span.start..span.end],"authorId")[..]);
            var cursor = view_cursor(opc::read(book,authors[..]));
            loop {
                let entry = view_next(cursor);
                if entry.len == 0 { break; }
                if view_attr(entry,"id")[..] != old[..] { continue; }
                if author.len == 0 { author.append(view_attr(entry,"name")[..]); }
                if initials.len == 0 { initials.append(view_attr(entry,"initials")[..]); }
                break;
            }
        }
        if author.len == 0 { return "use.office.comment_author_invalid"; }
        if initials.len == 0 { slide_initials(author[..],initials); }
        let issue = presentation_author(book,authors[..],author[..],initials[..],old[..],attrs);
        if issue.len > 0 { return issue; }
    }
    let src = opc::read(book,key);
    let p = xml_dom::tag_prefix(view_first(src,"cmLst",1));
    var entry: u8[>..] = [];
    if add {
        format(entry,"<",p,"cm authorId=\"",view_value(attrs,"authorId"),"\" idx=\"",view_value(attrs,"idx"),
            "\"><",p,"pos x=\"",edit.x,"\" y=\"",edit.y,"\"/><",p,"text>");
        xml::escape_text(edit.text[..],entry);
        format(entry,"</",p,"text></",p,"cm>");
        if !annotation_append(book,key,"cmLst",1,entry[..]) { return ANNOTATION_INVALID; }
    } else {
        let span = items[index];
        let item = src[span.start..span.end];
        var children: xml_dom::Span[>..] = [];
        if !view_children(item,children) { return ANNOTATION_INVALID; }
        var pos = false;
        var text = false;
        var body: u8[>..] = [];
        var cursor = span.inner_start-span.start;
        for child in children {
            let element = item[child.start..child.end];
            let tag = view_tag(element);
            body.append(item[cursor..child.start]);
            if tag == "pos" && edit.positioned {
                var coords = ViewProperties { .. };
                view_property(coords,"x",str(edit.x)[..]);
                view_property(coords,"y",str(edit.y)[..]);
                comment_patch(item,child,coords,"",body);
                pos = true;
            } else if tag == "text" && edit.text.len > 0 {
                var escaped: u8[>..] = [];
                xml::escape_text(edit.text[..],escaped);
                var empty = ViewProperties { .. };
                comment_patch(item,child,empty,escaped[..],body);
                text = true;
            } else { body.append(element); }
            cursor = child.end;
        }
        if edit.positioned && !pos { return "use.office.comment_position_missing"; }
        if edit.text.len > 0 && !text { return ANNOTATION_INVALID; }
        body.append(item[cursor..span.inner_end-span.start]);
        comment_patch(src,span,attrs,body[..],entry);
        if !annotation_replace(book,key,span,entry[..]) { return ANNOTATION_INVALID; }
    }
    return "";
}
