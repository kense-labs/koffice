namespace ooxml;
import std;
import encoding.xml;
import koffice_xml;
import koffice_opc;
import koffice_formula;

struct WordAnchor {
    start: i64,
    path: i64,
    end: i64,
}

fn inspect_anchor(report: Inspection&, src: const u8[:], path: const u8[:]) {
    if find(src,"commentRangeStart") < 0 && find(src,"commentReference") < 0 { return; }
    var parser = xml::parser_new(src);
    loop {
        let t = xml::next_token(parser);
        if t.kind == xml::TOK_EOF || t.kind == xml::TOK_ERR { return; }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let tag = xml_dom::local_name(src[t.name_start..t.name_start+t.name_len]);
        if tag != "commentRangeStart" && tag != "commentReference" { continue; }
        let id = view_attr(src[t.name_start-1..parser.pos],"id");
        if id.len == 0 { continue; }
        let start = report.at.len;
        report.at.append(id[..]);
        report.at.append(path);
        report.anchors.push(WordAnchor { start: start, path: start+id.len, end: report.at.len });
    }
}

fn inspect_word_comments(book: const opc::Book&, report: Inspection&) -> bool {
    let part = view_related_part(book,"word/document.xml","/comments");
    if part.len == 0 { return true; }
    let comments = opc::read(book,part[..]);
    var items: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(comments,"comment",2,items) { return false; }
    for item,i in items {
        if report.count >= report.limit { report.count += items.len-i; break; }
        let comment = comments[item.start..item.end];
        var props = ViewProperties { .. };
        var text: u8[>..] = [];
        let authors: xml_dom::Span[..1] = [];
        if !comment_properties(opc::KIND_WORD,comment,props,text,"",authors[..]) { return false; }
        word_comment_anchor(report,props);
        inspect_entry(book,report,str("/comments/comment[",i+1,"]")[..],"Comment",0,text[..],props);
    }
    return true;
}

fn inspect_slide_comments(book: const opc::Book&, report: Inspection&, owner: const u8[:], path: const u8[:]) -> bool {
    let part = view_related_part(book,owner,"/comments");
    if part.len == 0 { return true; }
    let authors_part = view_related_part(book,"ppt/presentation.xml","/commentAuthors");
    let authors = opc::read(book,authors_part[..]);
    var author_spans: xml_dom::Span[>..] = [];
    if authors.len > 0 && !xml_dom::find_spans_at_depth(authors,"cmAuthor",2,author_spans) { return false; }
    let comments = opc::read(book,part[..]);
    var items: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(comments,"cm",2,items) { return false; }
    for item,i in items {
        if report.count >= report.limit { report.count += items.len-i; break; }
        let comment = comments[item.start..item.end];
        var props = ViewProperties { .. };
        var text: u8[>..] = [];
        if !comment_properties(opc::KIND_PRESENTATION,comment,props,text,authors,author_spans[..]) { return false; }
        inspect_entry(book,report,str(path,"/comment[",i+1,"]")[..],"Comment",1,text[..],props);
    }
    return true;
}

fn inspect_sheet_comment(book: const opc::Book&, report: Inspection&, src: const u8[:], sheet: const u8[:],
                         notes: const SheetNotes&, item: SheetComment, level: i64) -> bool {
    if report.count >= report.limit { report.count++; return true; }
    let comment = src[item.span.start..item.span.end];
    var props = ViewProperties { .. };
    var text: u8[>..] = [];
    if !comment_properties(opc::KIND_SPREADSHEET,comment,props,text,src,notes.authors[..]) { return false; }
    let address = view_value(props,"ref");
    inspect_entry(book,report,str("/",sheet,"/",address[..],"/comment")[..],"Comment",level,text[..],props);
    return true;
}

fn inspect_cell_comments(book: const opc::Book&, report: Inspection&, src: const u8[:], sheet: const u8[:],
                         notes: SheetNotes&, key: i64) -> bool {
    var start = sheet_note_start(notes,key);
    while start < notes.order.len {
        let index = notes.order[start];
        let item = notes.comments[index];
        if item.key != key { break; }
        if !item.emitted && !inspect_sheet_comment(book,report,src,sheet,notes,item,2) { return false; }
        notes.comments[index].emitted = true;
        start++;
    }
    return true;
}
