// Allocate independent part names and owner-local relationship IDs. Existing
// parts, child order and unknown attributes stay byte-for-byte intact.
namespace ooxml;
import std;
import encoding.xml;
import koffice_xml;
import koffice_opc;
import .tables_parts;

const PART_INVALID: const u8[:] = "use.office.package_invalid";
const PART_RELS_INVALID: const u8[:] = "use.office.relationships_invalid";
const PART_R_STRICT: const u8[:] = "http://purl.oclc.org/ooxml/officeDocument/relationships";

fn free_part_number(used: const bool[:]) -> i64 {
    for taken,i in used {
        if i > 0 && !taken { return i; }
    }
    return 0;
}

fn mark_part_number(raw: const u8[:], used: bool[>..]&) {
    if raw.len == 0 || raw[0] == '0' || !named_digits(raw) { return; }
    let n,ok = parse_int(raw);
    if ok && n > 0 && n < used.len { used[n] = true; }
}

fn allocate_part_key(book: const opc::Book&, directory: const u8[:], stem: const u8[:]) -> u8[>..] {
    let prefix = str(directory,"/",stem);
    var used: bool[>..] = [];
    used.resize(book.parts.len+2,false);
    for record,i in book.parts {
        if record.deleted { continue; }
        let key = opc::name(book,i);
        if key.len > prefix.len+4 && starts_with(key,prefix[..]) && ends_with(key,".xml") {
            mark_part_number(key[prefix.len..key.len-4],used);
        }
    }
    return str(prefix[..],free_part_number(used[..]),".xml");
}

fn part_relative_target(owner: const u8[:], target: const u8[:]) -> u8[>..] {
    let dir_end = rfind(owner,"/")+1;
    var shared = 0;
    for i in min(dir_end,target.len) {
        if owner[i] != target[i] { break; }
        if owner[i] == '/' { shared = i+1; }
    }
    var relative: u8[>..] = [];
    for ch in owner[shared..dir_end] { if ch == '/' { relative.append("../"); } }
    relative.append(target[shared..]);
    return relative;
}

fn part_insert(src: const u8[:], root: const u8[:], fragment: const u8[:], at: i64, out: u8[>..]&) -> bool {
    var roots: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,root,1,roots) || roots.len != 1 { return false; }
    let span = roots[0];
    var parser = xml::parser_new(src[span.start..span.end]);
    let tag = xml::next_token(parser);
    let start = span.start+tag.name_start;
    let qname = src[start..start+tag.name_len];
    let prefix = qname[..qname.len-root.len];
    let empty = tag.kind == xml::TOK_SELF_CLOSE;
    let position = if empty { span.end-2 } else if at >= 0 { at } else { span.inner_end };
    if position < span.start || position >= span.end { return false; }
    out.append(src[..position]);
    if empty { out.push('>'); }
    format(out,"<",prefix,fragment);
    if empty { format(out,"</",qname,">",src[span.end..]); }
    else { out.append(src[position..]); }
    return xml_dom::validate(out[..]);
}

fn add_content_override(book: opc::Book&, key: const u8[:], content: const u8[:]) -> const u8[:] {
    let src = opc::read(book,"[Content_Types].xml");
    let path = str("/",key);
    var mime: u8[>..] = [];
    if find(content,"/") >= 0 { mime.append(content); }
    else { format(mime,"application/vnd.openxmlformats-officedocument.",content,"+xml"); }
    var overrides: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"Override",2,overrides) { return PART_INVALID; }
    for item in overrides {
        let attrs = validation_attrs(src[item.start..item.end]);
        if !sheet_equal(xml_dom::get_attr(attrs,"PartName")[..],path[..]) { continue; }
        if xml_dom::get_attr(attrs,"ContentType")[..] != mime[..] { return "use.office.content_type_conflict"; }
        return "";
    }
    let fragment = str("Override PartName=\"",path[..],"\" ContentType=\"",mime[..],"\"/>");
    var edited: u8[>..] = [];
    if !part_insert(src,"Types",fragment[..],-1,edited) || !opc::set_part(book,"[Content_Types].xml",edited[..]) {
        return PART_INVALID;
    }
    return "";
}

fn add_owned_part(book: opc::Book&, owner: const u8[:], key: const u8[:], stem: const u8[:], content: const u8[:],
                  data: const u8[:], strict: bool, id: u8[>..]&, position: i64&) -> const u8[:] {
    let rels = table_rel_part(owner);
    let empty = opc::relations("");
    let src = if opc::index(book,rels[..]) < 0 { empty[..] } else { opc::read(book,rels[..]) };
    var links: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"Relationship",2,links) { return PART_RELS_INVALID; }
    let suffix = str("/",stem);
    var used: bool[>..] = [];
    used.resize(min(links.len,opc::MAX_PARTS)+2,false);
    position = 1;
    for link in links {
        let attrs = validation_attrs(src[link.start..link.end]);
        if ends_with(xml_dom::get_attr(attrs,"Type")[..],suffix[..]) { position++; }
        let name = xml_dom::get_attr(attrs,"Id");
        if starts_with(name[..],"rId") { mark_part_number(name[3..],used); }
    }
    let n = free_part_number(used[..]);
    if n == 0 { return "use.office.relationship_id_exhausted"; }
    format(id,"rId",n);
    let base = if strict { PART_R_STRICT } else { opc::R };
    let target = part_relative_target(owner,key);
    let fragment = str("Relationship Id=\"",id[..],"\" Type=\"",base,suffix[..],"\" Target=\"",target[..],"\"/>");
    var edited: u8[>..] = [];
    if !part_insert(src,"Relationships",fragment[..],-1,edited) { return PART_RELS_INVALID; }
    let error = add_content_override(book,key,content);
    if error.len > 0 { return error; }
    if !opc::set_part(book,key,data) || !opc::set_part(book,rels[..],edited[..]) { return PART_INVALID; }
    return "";
}
