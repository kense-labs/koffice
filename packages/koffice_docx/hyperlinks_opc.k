// Shared relationship edits for Word runs, spreadsheet cells and slide shapes.
// Remove a relationship only after its owner XML no longer refers to the ID.
namespace ooxml;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .tables_parts;
import .validation;

root struct HyperlinkRel {
    kind: u8[>..] = [],
    target: u8[>..] = [],
    external: bool = false,
}

const LINK_RELS_INVALID: const u8[:] = "use.office.relationships_invalid";

fn hyperlink_rel_ns(book: const opc::Book&) -> const u8[:] {
    let kind = opc::detect_kind(book);
    let part = if kind == opc::KIND_WORD { "word/document.xml" }
        else if kind == opc::KIND_PRESENTATION { "ppt/presentation.xml" } else { "xl/workbook.xml" };
    var local: u8[>..] = [];
    var ns: u8[>..] = [];
    if xml_dom::root_info(opc::read(book,part),local,ns) && starts_with(ns[..],"http://purl.oclc.org/ooxml/") {
        return "http://purl.oclc.org/ooxml/officeDocument/relationships";
    }
    return opc::R;
}

fn hyperlink_namespace(src: const u8[:], preferred: const u8[:], uri: const u8[:],
                       prefix: u8[>..]&, out: u8[>..]&) -> const u8[:] {
    var parser = xml::parser_new(src);
    var t = xml::next_token(parser);
    while t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE {
        if t.kind == xml::TOK_EOF || t.kind == xml::TOK_ERR { return "use.office.xml_invalid"; }
        t = xml::next_token(parser);
    }
    prefix.clear();
    out.clear();
    let attrs = src[t.data_start..t.data_start+t.data_len];
    var pos = 0;
    var name: u8[>..] = [];
    var value: u8[>..] = [];
    while xml::next_attr(attrs,pos,name,value) {
        if starts_with(name[..],"xmlns:") && value[..] == uri && name.len > 6 {
            prefix.append(name[6..]);
            out.append(src);
            return "";
        }
    }
    for i in 65 {
        let candidate = if i == 0 { str(preferred) } else { str(preferred,i) };
        let key = str("xmlns:",candidate[..]);
        if xml_dom::get_attr(attrs,key[..]).len != 0 { continue; }
        prefix.append(candidate[..]);
        let at = t.name_start+t.name_len;
        format(out,src[..at]," ",key[..],"=\"");
        xml::escape_attr(uri,out);
        format(out,"\"",src[at..]);
        return "";
    }
    return "use.office.hyperlink_namespace_exhausted";
}

fn hyperlink_rel_span(src: const u8[:], rid: const u8[:], rel: HyperlinkRel&, selected: xml_dom::Span&) -> bool {
    if rid.len == 0 { return false; }
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"Relationship",2,spans) { return false; }
    for sp in spans {
        let attrs = validation_attrs(src[sp.start..sp.end]);
        if xml_dom::get_attr(attrs,"Id")[..] != rid { continue; }
        if selected.end != 0 { return false; }
        if !decode_hyperlink_rel(attrs,rel) { return false; }
        selected = sp;
    }
    return selected.end > 0;
}

fn decode_hyperlink_rel(attrs: const u8[:], rel: HyperlinkRel&) -> bool {
    let kind = xml_dom::get_attr(attrs,"Type");
    let mode = xml_dom::get_attr(attrs,"TargetMode","Internal");
    if mode[..] != "Internal" && mode[..] != "External" { return false; }
    rel.kind.clear();
    rel.target.clear();
    rel.kind.append(kind[rfind(kind[..],"/")+1..]);
    rel.target.append(xml_dom::get_attr(attrs,"Target")[..]);
    rel.external = mode[..] == "External";
    return rel.target.len > 0 && rel.kind.len > 0;
}

fn read_hyperlink_rel(book: const opc::Book&, owner: const u8[:], rid: const u8[:], rel: HyperlinkRel&) -> bool {
    var selected = xml_dom::Span { .. };
    return hyperlink_rel_span(opc::read(book,table_rel_part(owner)[..]),rid,rel,selected);
}

fn ensure_hyperlink_rel(book: opc::Book&, owner: const u8[:], old_rid: const u8[:], kind: const u8[:],
                        target: const u8[:], external: bool, rid: u8[>..]&) -> const u8[:] {
    if external {
        if kind != "hyperlink" || !hyperlink_uri(target) { return HYPERLINK_URI_INVALID; }
    } else if kind != "slide" || table_rel_target(owner,target).len == 0 { return LINK_RELS_INVALID; }
    rid.clear();
    var old = HyperlinkRel { .. };
    if old_rid.len > 0 && read_hyperlink_rel(book,owner,old_rid,old) &&
       old.kind[..] == kind && old.external == external && old.target[..] == target {
        rid.append(old_rid);
        return "";
    }
    let key = table_rel_part(owner);
    let original = opc::read(book,key[..]);
    let empty = opc::relations("");
    let src = if original.len == 0 { empty[..] } else { original };
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"Relationships",1,spans) || spans.len != 1 { return LINK_RELS_INVALID; }
    let root = spans[0];
    var parser = xml::parser_new(src[root.start..root.end]);
    let token = xml::next_token(parser);
    let tag = src[root.start+token.name_start..root.start+token.name_start+token.name_len];
    let p = tag[..find(tag,":")+1];
    if !xml_dom::find_spans_at_depth(src,"Relationship",2,spans) { return LINK_RELS_INVALID; }
    var used: bool[>..] = [];
    used.resize(min(spans.len,opc::MAX_PARTS)+2,false);
    for sp in spans {
        let id = xml_dom::get_attr(validation_attrs(src[sp.start..sp.end]),"Id");
        if !starts_with(id[..],"rId") { continue; }
        let n,ok = parse_int(id[3..]);
        if ok && n > 0 && n < used.len && id[..] == str("rId",n)[..] { used[n] = true; }
    }
    var n = 1;
    while n < used.len && used[n] { n++; }
    if n == used.len { return "use.office.relationship_id_exhausted"; }
    format(rid,"rId",n);
    var out: u8[>..] = [];
    if root.inner_end == root.end { format(out,src[..root.end-2],">"); }
    else { out.append(src[..root.inner_end]); }
    format(out,"<",p,"Relationship Id=\"",rid[..],"\" Type=\"",hyperlink_rel_ns(book),"/",kind,"\" Target=\"");
    xml::escape_attr(target,out);
    out.append(if external { "\" TargetMode=\"External\"/>" } else { "\"/>" });
    if root.inner_end == root.end { format(out,"</",tag,">",src[root.end..]); }
    else { out.append(src[root.inner_end..]); }
    if !opc::set_part(book,key[..],out[..]) { return LINK_RELS_INVALID; }
    return "";
}

fn remove_hyperlink_rel(book: opc::Book&, owner: const u8[:], rid: const u8[:]) -> const u8[:] {
    if rid.len == 0 { return ""; }
    let key = table_rel_part(owner);
    let links = opc::read(book,key[..]);
    var rel = HyperlinkRel { .. };
    var span = xml_dom::Span { .. };
    if !hyperlink_rel_span(links,rid,rel,span) || (rel.kind[..] != "hyperlink" && rel.kind[..] != "slide") { return ""; }
    let src = opc::read(book,owner);
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var name: u8[>..] = [];
    var value: u8[>..] = [];
    loop {
        let t = xml::next_token(parser);
        if !xml_dom::step_nest(nest,src,t) { return LINK_RELS_INVALID; }
        if t.kind == xml::TOK_EOF { break; }
        if t.kind != xml::TOK_START_ELEM && t.kind != xml::TOK_SELF_CLOSE { continue; }
        let attrs = src[t.data_start..t.data_start+t.data_len];
        var pos = 0;
        while xml::next_attr(attrs,pos,name,value) {
            if value[..] == rid && (ends_with(name[..],":id") || ends_with(name[..],":embed") || ends_with(name[..],":link")) {
                return "";
            }
        }
    }
    var out: u8[>..] = [];
    xml_dom::replace_span(links,span,"",out);
    if !opc::set_part(book,key[..],out[..]) { return LINK_RELS_INVALID; }
    return "";
}
