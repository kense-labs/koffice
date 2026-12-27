// Replay a workspace edit against the source package. Slide order belongs
// to presentation.xml, not to the numeric suffixes of slide part names.
namespace slide_save;
import std;
import encoding.xml;
import koffice_docx;
import koffice_opc;
import koffice_xml;

const PRES: const u8[:] = "ppt/presentation.xml";
const RELS: const u8[:] = "ppt/_rels/presentation.xml.rels";
const TYPES: const u8[:] = "[Content_Types].xml";

fn next_id(src: const u8[:], tag: const u8[:], floor: i64) -> i64 {
    var parser = xml::parser_new(src);
    var result = floor;
    loop {
        let tok = xml::next_token(parser);
        if tok.kind == xml::TOK_ERR { return -1; }
        if tok.kind == xml::TOK_EOF { return result; }
        if tok.kind != xml::TOK_START_ELEM && tok.kind != xml::TOK_SELF_CLOSE { continue; }
        if xml_dom::local_name(src[tok.name_start..tok.name_start + tok.name_len]) != tag { continue; }
        let attrs = src[tok.data_start..tok.data_start + tok.data_len];
        let rel = tag == "Relationship";
        let key = if rel { "Id" } else { "id" };
        let val = xml_dom::get_attr(attrs, key);
        if rel && !starts_with(val[..], "rId") { continue; }
        let start = if rel { 3 } else { 0 };
        let n, ok = parse_int(val[start..]);
        if !ok { continue; }
        if n >= 4294967295 { return -1; }
        if n >= result { result = n + 1; }
    }
}

// Edit only the parent span, keeping extensions last and allowing <.../>.
fn insert_child(src: const u8[:], parent: const u8[:], depth: i64, child: const u8[:], out: u8[>..]&) -> bool {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src, parent, depth, spans) || spans.len != 1 { return false; }
    let sp = spans[0];
    if sp.inner_end == sp.end {
        let tag = src[sp.start..sp.end];
        var parser = xml::parser_new(tag);
        let tok = xml::next_token(parser);
        if tok.kind != xml::TOK_SELF_CLOSE { return false; }
        format(out, src[..sp.end - 2], ">", child, "</", tag[tok.name_start..tok.name_start + tok.name_len], ">", src[sp.end..]);
    } else {
        var at = sp.inner_end;
        if parent == "spTree" {
            var ext: xml_dom::Span[>..] = [];
            if !xml_dom::find_spans_at_depth(src[sp.start..sp.end], "extLst", 2, ext) { return false; }
            if ext.len > 0 { at = sp.start + ext[0].start; }
        }
        format(out, src[..at], child, src[at..]);
    }
    return xml_dom::validate(out[..]);
}

fn text_shape(id: i64, title: bool, text: const u8[:], semantic_title: bool = false, inherited: bool = false) -> u8[>..] {
    if text.len == 0 { return []; }
    if title && semantic_title {
        return ooxml_rich::slide_text_shape(markup::PPT_NS,markup::DRAW_NS,id,0,text,914400,457200,true,true,inherited);
    }
    return ooxml_rich::slide_text_box(id,title,text);
}

fn layout_target(book: const opc::Book&) -> u8[>..] {
    var fallback: u8[>..] = [];
    for part, i in book.parts {
        let key = opc::name(book, i);
        if part.deleted || !starts_with(key, "ppt/slideLayouts/slideLayout") || !ends_with(key, ".xml") { continue; }
        let target = str("../", markup::escaped(key[4..], true)[..]);
        if find(opc::read(book, key), "type=\"blank\"") >= 0 { return target; }
        if fallback.len == 0 { fallback.append(target[..]); }
    }
    return fallback;
}

fn append_page(book: opc::Book&, start: i64, title: bool, text: const u8[:], semantic_title: bool = false) -> bool {
    let pres = opc::read(book, PRES);
    let rels = opc::read(book, RELS);
    let types = opc::read(book, TYPES);
    let id = next_id(pres, "sldId", 256);
    let rid = next_id(rels, "Relationship", 1);
    if id < 256 || id > 2147483647 || rid < 1 { return false; }
    var n = start;
    loop {
        let part = str("ppt/slides/slide", n, ".xml");
        let link = str("ppt/slides/_rels/slide", n, ".xml.rels");
        if opc::index(book, part[..]) < 0 && opc::index(book, link[..]) < 0 && find(types, part[..]) < 0 { break; }
        n++;
        if n > start + opc::MAX_PARTS { return false; }
    }
    let key = str("ppt/slides/slide", n, ".xml");
    let relkey = str("ppt/slides/_rels/slide", n, ".xml.rels");
    let native = semantic_title && native_template::matches(book);
    var ref = str("<p:sldId");
    let root = ooxml::view_first(pres,"presentation",1);
    if !native || xml_dom::get_attr(ooxml::validation_attrs(root),"xmlns:p")[..] != markup::PPT_NS {
        format(ref," xmlns:p=\"",markup::PPT_NS,"\"");
    }
    format(ref," xmlns:r=\"",opc::R,"\" id=\"",id,"\" r:id=\"rId",rid,"\"/>");
    let rel = opc::relation(rid, "slide", key[4..]);
    let ct = opc::override(key[..], "presentationml.slide");
    var p: u8[>..] = [];
    var r: u8[>..] = [];
    var c: u8[>..] = [];
    if !insert_child(pres, "sldIdLst", 2, ref[..], p) ||
        !insert_child(rels, "Relationships", 1, rel[..], r) ||
        !insert_child(types, "Types", 1, ct[..], c) { return false; }
    var slide = str(opc::XML,"<p:sld");
    if native {
        format(slide," xmlns:a=\"",markup::DRAW_NS,"\" xmlns:r=\"",opc::R,"\" xmlns:p=\"",markup::PPT_NS,"\"");
    } else { format(slide," xmlns:p=\"",markup::PPT_NS,"\" xmlns:a=\"",markup::DRAW_NS,"\""); }
    slide.append("><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>");
    if native {
        slide.append("<p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/>");
        slide.append("<a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"0\" cy=\"0\"/></a:xfrm></p:grpSpPr>");
    } else { slide.append("<p:grpSpPr/>"); }
    slide.append(text_shape(2,title,text,semantic_title,native)[..]);
    slide.append("</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>");
    let layout = layout_target(book);
    let links = opc::relations(opc::relation(1, "slideLayout", layout[..]));
    if !xml_dom::validate(slide[..]) || book.parts.len + 1 + (if layout.len > 0 { 1 } else { 0 }) > opc::MAX_PARTS ||
        book.buffer.len + p.len + r.len + c.len + slide.len + links.len > opc::MAX_INFLATED { return false; }
    return opc::set_part(book, key[..], slide[..]) &&
        (layout.len == 0 || opc::set_part(book, relkey[..], links[..])) &&
        opc::set_part(book, PRES, p[..]) && opc::set_part(book, RELS, r[..]) && opc::set_part(book, TYPES, c[..]);
}

fn apply(book: opc::Book&, append_slide: bool, page: i64, text: const u8[:], semantic_title: bool = false) -> bool {
    var sl = ooxml::SheetList { .. };
    if !ooxml::list_slides(book, sl) { return false; }
    if append_slide || sl.items.len == 0 { return append_page(book, sl.items.len + 1, append_slide, text, semantic_title); }
    if page < 0 || page >= sl.items.len { return false; }
    if text.len == 0 { return true; }
    let key = ooxml::sheet_part(sl, page);
    let src = opc::read(book, key);
    let id = next_id(src, "cNvPr", 2);
    if id < 2 { return false; }
    let shape = text_shape(id, false, text);
    var updated: u8[>..] = [];
    return insert_child(src, "spTree", 3, shape[..], updated) && opc::set_part(book, key, updated[..]);
}
