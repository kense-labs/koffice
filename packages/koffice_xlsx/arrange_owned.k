// The graph of worksheet attachments is acyclic. Count all inbound links
// before releasing an owner, so shared drawings retain their entire subtree.
namespace xlsx_arrange;
import std;
import encoding.xml;
import koffice_docx;
import koffice_opc;
import koffice_xml;
import .arrange;
import .sheet_copy_graph;
import .sheet_copy_formulas;

const ATTACHMENT: const u8[:] = "use.office.spreadsheet_worksheet_relationship_unsupported";
const BOOK_RELS: const u8[:] = "xl/_rels/workbook.xml.rels";

fn inbound(book: const opc::Book&, key: const u8[:], counts: i64[>..]&, change: i64) -> bool {
    let src = opc::read(book,key);
    var links: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"Relationship",2,links) { return false; }
    let split = rfind(key,"/_rels/")+1;
    for span in links {
        let attrs = ooxml::validation_attrs(src[span.start..span.end]);
        if xml_dom::get_attr(attrs,"TargetMode")[..] == "External" { continue; }
        let target = xml_dom::get_attr(attrs,"Target");
        let mark = find(target[..],"#");
        let uri = if mark < 0 { target[..] } else { target[..mark] };
        if uri.len == 0 { continue; }
        let path = ooxml::table_rel_target(key[..split],uri);
        if path.len == 0 { return false; }
        let pos = opc::index(book,path[..]);
        if pos >= 0 { counts[pos] += change; }
    }
    return true;
}

fn forget_table(src: const u8[:], refs: xlsx_ops::SheetReferences&) -> bool {
    let root = ooxml_edit::sheet_xml_root(src);
    let attrs = src[root.data_start..root.data_start+root.data_len];
    let name = xml_dom::get_attr(attrs,"name");
    let display = xml_dom::get_attr(attrs,"displayName");
    if display.len == 0 { return false; }
    let start = refs.pool.len;
    refs.pool.append(name[..]);
    let mid = refs.pool.len;
    refs.pool.append(display[..]);
    let end = refs.pool.len;
    // A surviving structured reference needs schema-aware invalidation.
    // Remember its token so the rewrite can reject it before publishing.
    refs.tables.push(xlsx_ops::CopiedTable { slot: -1, id: 0, start:start, display:mid, replacement:end, end:end });
    return true;
}

fn release_parts(book: const opc::Book&, stage: opc::Book&, key: const u8[:], rid: const u8[:],
                 refs: xlsx_ops::SheetReferences&) -> const u8[:] {
    let root = opc::index(book,key);
    if root < 0 { return INVALID; }
    var graph = xlsx_ops::SheetGraph { .. };
    graph.slots.resize(book.parts.len,-1);
    xlsx_ops::register_copy(graph,root,xlsx_ops::COPY_SHEET,key);
    var cursor = 0;
    while cursor < graph.parts.len {
        if xlsx_ops::copy_part_links(book,stage,graph,cursor,true).len > 0 { return ATTACHMENT; }
        cursor++;
    }
    var counts: i64[>..] = [];
    counts.resize(book.parts.len,0);
    for item,i in book.parts {
        if !item.deleted && ends_with(opc::name(book,i),".rels") && !inbound(book,opc::name(book,i),counts,1) {
            return ATTACHMENT;
        }
    }
    if counts[root] != 1 { return ATTACHMENT; }
    let links = opc::read(book,BOOK_RELS);
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(links,"Relationship",2,spans) { return INVALID; }
    for span in spans {
        let attrs = ooxml::validation_attrs(links[span.start..span.end]);
        if xml_dom::get_attr(attrs,"Id")[..] != rid { continue; }
        if counts[root] != 1 || !ends_with(xml_dom::get_attr(attrs,"Type")[..],"/worksheet") ||
           ooxml::table_rel_target(BOOK,xml_dom::get_attr(attrs,"Target")[..])[..] != key ||
           !ooxml::annotation_replace(stage,BOOK_RELS,span,"") { return INVALID; }
        counts[root] = 0;
    }
    if counts[root] != 0 { return INVALID; }
    var removed: bool[>..] = [];
    removed.resize(book.parts.len,false);
    // One media part can be reached directly and via a drawing. Release it
    // only after removing the last inbound relationship.
    var progress = true;
    while progress {
        progress = false;
        for owner in graph.parts {
            let i = owner.source;
            if removed[i] || counts[i] != 0 { continue; }
            let path = opc::name(book,i);
            if owner.kind == xlsx_ops::COPY_TABLE && !forget_table(opc::read(book,path),refs) { return INVALID; }
            let rel = ooxml::table_rel_part(path);
            let pos = opc::index(book,rel[..]);
            if pos >= 0 {
                if !inbound(book,rel[..],counts,-1) || !opc::delete_part(stage,rel[..]) { return ATTACHMENT; }
                removed[pos] = true;
            }
            if !opc::delete_part(stage,path) { return INVALID; }
            removed[i] = true;
            progress = true;
        }
    }
    let types = "[Content_Types].xml";
    let ct = opc::read(book,types);
    if !xml_dom::find_spans_at_depth(ct,"Override",2,spans) { return INVALID; }
    var last = 0;
    var out: u8[>..] = [];
    for span in spans {
        let part = ooxml::element_attr(ct[span.start..span.end],"PartName");
        if !starts_with(part[..],"/") { continue; }
        let i = opc::index(book,part[1..]);
        if i < 0 || !removed[i] { continue; }
        out.append(ct[last..span.start]);
        last = span.end;
    }
    out.append(ct[last..]);
    if !opc::set_part(stage,types,out[..]) { return INVALID; }
    return "";
}
