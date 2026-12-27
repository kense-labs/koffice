// Resolve annotation ownership through OPC relationships. Multiple sheets may
// own parts with the same logical role, so names alone never select a part.
namespace ooxml;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .add_part;
import .annotated;

const ANNOTATION_INVALID: const u8[:] = "use.office.comment_part_invalid";
const ANNOTATION_LINK: const u8[:] = "use.office.comment_relationship_invalid";
const ANNOTATION_PARENT: const u8[:] = "use.office.comment_parent_unsupported";
const ANNOTATION_MISSING: const u8[:] = "use.office.node_not_found";

fn annotation_owners(book: const opc::Book&, owners: SheetList&) -> bool {
    let kind = opc::detect_kind(book);
    if kind == opc::KIND_SPREADSHEET { return list_sheets(book,owners); }
    if kind == opc::KIND_PRESENTATION { return list_slides(book,owners); }
    if kind != opc::KIND_WORD { return false; }
    let part = "word/document.xml";
    owners.pool.append(part);
    owners.items.push(SheetRef { name_off: 0, name_len: 0, part_off: 0, part_len: part.len, id_off: 0, id_len: 0 });
    return true;
}

fn annotation_part(book: const opc::Book&, owner: const u8[:], role: const u8[:],
                   key: u8[>..]&, rid: u8[>..]&) -> bool {
    let links = opc::read(book,table_rel_part(owner)[..]);
    if links.len == 0 { return true; }
    var items: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(links,"Relationship",2,items) { return false; }
    let suffix = str("/",role);
    for sp in items {
        let link = links[sp.start..sp.end];
        if !ends_with(element_attr(link,"Type")[..],suffix[..]) { continue; }
        if key.len > 0 || element_attr(link,"TargetMode")[..] == "External" { return false; }
        rid.append(element_attr(link,"Id")[..]);
        key.append(table_rel_target(owner,element_attr(link,"Target")[..])[..]);
        if rid.len == 0 || key.len == 0 || opc::index(book,key[..]) < 0 { return false; }
    }
    return true;
}

fn create_annotation_part(book: opc::Book&, owner: const u8[:], role: const u8[:],
                          base: const u8[:], ext: const u8[:], content: const u8[:], data: const u8[:],
                          key: u8[>..]&, rid: u8[>..]&, numbered: bool = false) -> const u8[:] {
    var strict = false;
    if !part_dialect(book,opc::detect_kind(book),strict) { return PART_DIALECT; }
    var position = 0;
    for i in (book.parts.len+2) {
        if numbered && i == 0 { continue; }
        key.clear();
        key.append(base);
        if i > 0 { format(key,i); }
        key.append(ext);
        if opc::index(book,key[..]) < 0 {
            return add_owned_part(book,owner,key[..],role,content,data,strict,rid,position);
        }
    }
    return "use.office.comment_part_name_exhausted";
}

fn annotation_replace(book: opc::Book&, key: const u8[:], span: xml_dom::Span, fragment: const u8[:]) -> bool {
    var out: u8[>..] = [];
    xml_dom::replace_span(opc::read(book,key),span,fragment,out);
    return xml_dom::validate(out[..]) && opc::set_part(book,key,out[..]);
}

fn annotation_append(book: opc::Book&, key: const u8[:], container: const u8[:], depth: i64, fragment: const u8[:]) -> bool {
    let src = opc::read(book,key);
    var items: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,container,depth,items) || items.len != 1 { return false; }
    var span = items[0];
    if container == "spTree" {
        if !xml_dom::find_spans_at_depth(src[span.start..span.end],"extLst",2,items) { return false; }
        if items.len > 0 { span.inner_end = span.start+items[0].start; }
    }
    var out: u8[>..] = [];
    insert_word_link(src,span,fragment,out);
    return xml_dom::validate(out[..]) && opc::set_part(book,key,out[..]);
}

fn annotation_unlink(book: opc::Book&, owner: const u8[:], rid: const u8[:], part: const u8[:]) -> bool {
    let rel = table_rel_part(owner);
    let links = opc::read(book,rel[..]);
    var items: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(links,"Relationship",2,items) { return false; }
    var found = false;
    for sp in items {
        let link = links[sp.start..sp.end];
        if element_attr(link,"Id")[..] == rid {
            found = annotation_replace(book,rel[..],sp,"");
            break;
        }
    }
    if !found { return false; }
    // Keep media referenced by another relationship, even in a different part.
    for record,i in book.parts {
        if record.deleted { continue; }
        let name = opc::name(book,i);
        if !ends_with(name,".rels") { continue; }
        let src = opc::read(book,name);
        if !xml_dom::find_spans_at_depth(src,"Relationship",2,items) { return false; }
        let at = rfind(name,"/_rels/");
        let base = if at >= 0 { name[..at+1] } else { "" };
        for sp in items {
            let link = src[sp.start..sp.end];
            if element_attr(link,"TargetMode")[..] == "External" { continue; }
            if table_rel_target(base,element_attr(link,"Target")[..])[..] == part { return true; }
        }
    }
    let types = "[Content_Types].xml";
    let ct = opc::read(book,types);
    if !xml_dom::find_spans_at_depth(ct,"Override",2,items) { return false; }
    for sp in items {
        if sheet_equal(element_attr(ct[sp.start..sp.end],"PartName")[..],str("/",part)[..]) {
            if !annotation_replace(book,types,sp,"") { return false; }
            break;
        }
    }
    let child = table_rel_part(part);
    if opc::index(book,child[..]) >= 0 && !opc::delete_part(book,child[..]) { return false; }
    return opc::delete_part(book,part);
}
