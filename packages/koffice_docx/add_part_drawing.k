// Spreadsheet charts are owned by the worksheet's drawing, never directly by
// the worksheet. Reuse the resolved drawing without modifying its contents.
namespace ooxml;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .add_part_opc;

const PART_BAD_DRAWING: const u8[:] = "use.office.spreadsheet_drawing_invalid";

fn drawing_namespace(strict: bool) -> const u8[:] {
    return if strict { "http://purl.oclc.org/ooxml/drawingml/spreadsheetDrawing" }
           else { "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing" };
}

fn find_chart_drawing(book: const opc::Book&, sheet: const u8[:], strict: bool, owner: u8[>..]&) -> bool {
    let src = opc::read(book,sheet);
    var drawings: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"drawing",2,drawings) || drawings.len > 1 { return false; }
    let rel_key = table_rel_part(sheet);
    if opc::index(book,rel_key[..]) < 0 { return drawings.len == 0; }
    let rels = opc::read(book,rel_key[..]);
    var links: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(rels,"Relationship",2,links) { return false; }
    var id: u8[>..] = [];
    if drawings.len > 0 {
        var parser = xml::parser_new(src);
        var root = xml::next_token(parser);
        while root.kind != xml::TOK_START_ELEM {
            if root.kind == xml::TOK_EOF || root.kind == xml::TOK_ERR { return false; }
            root = xml::next_token(parser);
        }
        let parents: xml::Token[1] = [root];
        let d = drawings[0];
        let fragment = src[d.start..d.end];
        var child = xml::parser_new(fragment);
        let ns = validation_namespace(src,root);
        if validation_namespace(fragment,xml::next_token(child),src[root.data_start..root.data_start+root.data_len])[..] != ns[..] {
            return false;
        }
        id.append(sheet_relationship_id(src,parents[..],validation_attrs(fragment))[..]);
        if id.len == 0 { return false; }
    }
    for link in links {
        let attrs = validation_attrs(rels[link.start..link.end]);
        if !ends_with(xml_dom::get_attr(attrs,"Type")[..],"/drawing") { continue; }
        if id.len == 0 { return false; }
        if xml_dom::get_attr(attrs,"Id")[..] != id[..] { continue; }
        if owner.len > 0 || xml_dom::get_attr(attrs,"TargetMode","Internal")[..] != "Internal" { return false; }
        owner.append(table_rel_target(sheet,xml_dom::get_attr(attrs,"Target")[..])[..]);
        var name: u8[>..] = [];
        var ns: u8[>..] = [];
        let drawing = opc::read(book,owner[..]);
        if !xml_dom::validate(drawing) || !xml_dom::root_info(drawing,name,ns) ||
           name[..] != "wsDr" || ns[..] != drawing_namespace(strict) { return false; }
    }
    return id.len == 0 || owner.len > 0;
}

fn prepare_chart_drawing(book: opc::Book&, sheet: const u8[:], strict: bool, owner: u8[>..]&) -> const u8[:] {
    if !find_chart_drawing(book,sheet,strict,owner) { return PART_BAD_DRAWING; }
    if owner.len > 0 { return ""; }
    owner.append(allocate_part_key(book,"xl/drawings","drawing")[..]);
    let drawing = str(opc::XML,"<xdr:wsDr xmlns:xdr=\"",drawing_namespace(strict),"\"/>");
    var id: u8[>..] = [];
    var position = 0;
    let error = add_owned_part(book,sheet,owner[..],"drawing","drawing",drawing[..],strict,id,position);
    if error.len > 0 { return error; }
    let src = opc::read(book,sheet);
    let later: const u8[:][8] = ["legacyDrawing","legacyDrawingHF","picture","oleObjects","controls",
                                  "webPublishItems","tableParts","extLst"];
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    var at = -1;
    while at < 0 {
        let tag = xml::next_token(parser);
        if !xml_dom::step_nest(nest,src,tag) { return PART_BAD_DRAWING; }
        if tag.kind == xml::TOK_EOF { break; }
        if tag.kind != xml::TOK_START_ELEM && tag.kind != xml::TOK_SELF_CLOSE { continue; }
        let depth = nest.names.len - (if tag.kind == xml::TOK_START_ELEM { 1 } else { 0 });
        if depth != 1 { continue; }
        let key = xml_dom::local_name(src[tag.name_start..tag.name_start+tag.name_len]);
        for name in later { if name == key { at = tag.name_start-1; break; } }
    }
    let base = if strict { PART_R_STRICT } else { opc::R };
    let fragment = str("drawing xmlns:r=\"",base,"\" r:id=\"",id[..],"\"/>");
    var edited: u8[>..] = [];
    if !part_insert(src,"worksheet",fragment[..],at,edited) || !opc::set_part(book,sheet,edited[..]) { return PART_BAD_DRAWING; }
    return "";
}
