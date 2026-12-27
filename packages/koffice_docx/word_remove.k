// Removing a Word node can also shrink the table grid or release comments
// and hyperlink relationships. Publish these dependent changes together.
namespace word_arrange;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .comments;
import .word_edit;

fn remove(book: opc::Book&, source: const u8[:], target: Target, order: const xml_dom::Span[:]) -> const u8[:] {
    let doc = opc::read(book,word_edit::DOCUMENT);
    let kind = tag(doc,target.item);
    if kind == "p" && tag(doc,target.owner) == "tc" {
        var count = 0;
        for child in order { if tag(doc,child) == "p" { count++; } }
        if count <= 1 { return "use.office.word_last_cell_paragraph"; }
    }
    if kind == "tr" && order.len <= 1 { return "use.office.word_last_table_row"; }
    if kind == "tc" && order.len <= 1 { return "use.office.word_last_table_cell"; }
    var updated: u8[>..] = [];
    xml_dom::replace_span(doc,target.item,"",updated);
    if kind == "tr" || kind == "tc" {
        let parent = source[..rfind(source,"/")];
        let table = if kind == "tr" { parent } else { parent[..rfind(parent,"/")] };
        if !prune_grid(updated,table) { return word_edit::XML_ERROR; }
    }
    var staged = opc::Book { .. };
    opc::clone_book(book,staged);
    if !xml_dom::validate(updated[..]) || !opc::set_part(staged,word_edit::DOCUMENT,updated[..]) { return word_edit::XML_ERROR; }
    let issue = release_owned(staged,doc,target);
    if issue.len > 0 { return issue; }
    opc::clone_book(staged,book);
    return "";
}

fn has_span(table: const u8[:]) -> bool {
    var parser = xml::parser_new(table);
    loop {
        let token = xml::next_token(parser);
        if token.kind == xml::TOK_EOF || token.kind == xml::TOK_ERR { return false; }
        if token.kind != xml::TOK_START_ELEM && token.kind != xml::TOK_SELF_CLOSE { continue; }
        if xml_dom::local_name(table[token.name_start..token.name_start+token.name_len]) != "gridSpan" { continue; }
        let at = xml_dom::find_tag_open(table,0,token.name_start);
        let value,ok = parse_int(ooxml::view_attr(table[at..parser.pos],"val")[..]);
        if ok && value > 1 { return true; }
    }
}

fn prune_grid(doc: u8[>..]&, table: const u8[:]) -> bool {
    var attrs: u8[>..] = [];
    var span = xml_dom::Span { .. };
    if word_edit::lookup(doc[..],table,span,attrs).len > 0 { return false; }
    let tbl = doc[span.start..span.end];
    var items: xml_dom::Span[>..] = [];
    if !ooxml::word_children(tbl,attrs[..],"tblGrid",items) || items.len > 1 { return false; }
    if items.len == 0 || has_span(tbl) { return true; }
    let grid = items[0];
    if !ooxml::word_children(tbl,attrs[..],"tr",items) { return false; }
    var keep = 1;
    var cells: xml_dom::Span[>..] = [];
    for row in items {
        let tr = tbl[row.start..row.end];
        let prefix = ooxml::inherit_word_attrs(attrs,tr);
        if !ooxml::word_children(tr,attrs[..],"tc",cells) { return false; }
        ooxml::restore_word_attrs(attrs,prefix);
        keep = max(keep,cells.len);
    }
    let grid_xml = tbl[grid.start..grid.end];
    let _ = ooxml::inherit_word_attrs(attrs,grid_xml);
    if !ooxml::word_children(grid_xml,attrs[..],"gridCol",items) { return false; }
    if keep >= items.len { return true; }
    var out: u8[>..] = [];
    let offset = span.start+grid.start;
    var copied = 0;
    for column in items[keep..] {
        out.append(doc[copied..offset+column.start]);
        copied = offset+column.end;
    }
    out.append(doc[copied..]);
    doc.clear();
    doc.append(out[..]);
    return true;
}

fn release_owned(book: opc::Book&, doc: const u8[:], target: Target) -> const u8[:] {
    let src = doc[target.item.start..target.item.end];
    var ids: u8[>..] = [];
    var parser = xml::parser_new(src);
    loop {
        let before = parser.pos;
        let token = xml::next_token(parser);
        if token.kind == xml::TOK_ERR { return word_edit::XML_ERROR; }
        if token.kind == xml::TOK_EOF { break; }
        if token.kind != xml::TOK_START_ELEM && token.kind != xml::TOK_SELF_CLOSE { continue; }
        let kind = xml_dom::local_name(src[token.name_start..token.name_start+token.name_len]);
        if kind != "hyperlink" && kind != "commentReference" && kind != "commentRangeStart" && kind != "commentRangeEnd" { continue; }
        let at = xml_dom::find_tag_open(src,before,token.name_start);
        let id = ooxml::view_attr(src[at..parser.pos],"id");
        if id.len == 0 { continue; }
        if kind == "hyperlink" {
            let error = ooxml::remove_hyperlink_rel(book,word_edit::DOCUMENT,id[..]);
            if error.len > 0 { return error; }
        } else { ids.append(id[..]); ids.push(0); }
    }
    if tag(doc,target.item) == "r" && !adjacent_comments(doc,target,ids) { return word_edit::XML_ERROR; }
    if ids.len == 0 { return ""; }
    var key: u8[>..] = [];
    var rid: u8[>..] = [];
    if !ooxml::annotation_part(book,word_edit::DOCUMENT,"comments",key,rid) { return ooxml::ANNOTATION_LINK; }
    if key.len == 0 { return ""; }
    let comments = str(opc::read(book,key[..]));
    var items: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(comments[..],"comment",2,items) { return ooxml::ANNOTATION_INVALID; }
    var i = items.len;
    while i > 0 {
        i--;
        let id = ooxml::view_attr(comments[items[i].start..items[i].end],"id");
        for owned in split(ids[..],0) {
            if owned.len == 0 || owned != id[..] { continue; }
            var path: u8[>..] = [];
            let edit = ooxml::CommentEdit { .. };
            let error = ooxml::edit_comment(book,"remove",str("/comments/comment[",i+1,"]")[..],edit,path);
            if error.len > 0 { return error; }
            break;
        }
    }
    return "";
}

// A run can be bracketed by range markers stored as its siblings.
fn adjacent_comments(doc: const u8[:], target: Target, ids: u8[>..]&) -> bool {
    let p = doc[target.owner.start..target.owner.end];
    var children: xml_dom::Span[>..] = [];
    if !ooxml::view_children(p,children) { return false; }
    var starts: u8[>..] = [];
    for child in children {
        let element = p[child.start..child.end];
        let kind = ooxml::view_tag(element);
        if target.owner.start+child.start < target.item.start {
            if kind != "commentRangeStart" { starts.clear(); continue; }
            starts.append(ooxml::view_attr(element,"id")[..]);
            starts.push(0);
        } else if target.owner.start+child.start >= target.item.end {
            if kind == "r" && ooxml::comment_reference_only(element) { continue; }
            if kind != "commentRangeEnd" { break; }
            let id = ooxml::view_attr(element,"id");
            for start in split(starts[..],0) {
                if start == id[..] && start.len > 0 { ids.append(start); ids.push(0); break; }
            }
        }
    }
    return true;
}
