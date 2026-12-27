// The shape part writer is shared by the presentation command and the
// original free-standing text shape API. Only the former is a placeholder.
namespace ooxml_rich;
import std;
import koffice_xml;
import koffice_opc;
import .semantic;
import .images;
import koffice_policy;

const SHAPE_COORDINATE: const u8[:] = "use.office.presentation_shape_coordinate_invalid";

fn insert_slide_shape(book: opc::Book&, page: i64, text: const u8[:], x: i64, y: i64, custom_y: bool,
                      placeholder: bool, path: u8[>..]&) -> const u8[:] {
    let INVALID = "use.office.presentation_slide_invalid";
    let MISSING = "use.office.node_not_found";
    if page < 1 { return MISSING; }
    if !policy::emu_coord_bounded(x) || !policy::emu_coord_bounded(y) { return SHAPE_COORDINATE; }
    if !docx_search::valid_text(text) { return "use.office.text_invalid"; }
    var slides = ooxml::SheetList { .. };
    if !ooxml::list_slides(book,slides) || page > slides.items.len { return MISSING; }
    let part = ooxml::sheet_part(slides,page-1);
    let src = opc::read(book,part);
    var shapes: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,"sp",4,shapes) { return INVALID; }
    // Paths count direct shapes, but IDs are shared with pictures and tables.
    let next = ooxml::image_id(src,"cNvPr");
    if next < 0 { return "use.office.presentation_shape_limit"; }
    let id = max(next,2);
    var strict = false;
    if !ooxml::part_dialect(book,opc::KIND_PRESENTATION,strict) { return INVALID; }
    let ppt = if strict { "http://purl.oclc.org/ooxml/presentationml/main" } else { markup::PPT_NS };
    let draw = if strict { "http://purl.oclc.org/ooxml/drawingml/main" } else { markup::DRAW_NS };
    let top = if custom_y { y } else { 1828800 + (shapes.len%4)*1143000 };
    let root = ooxml::view_first(src,"sld",1);
    let inherited = native_template::matches(book) && ooxml::element_attr(root,"xmlns:p")[..] == ppt &&
                    ooxml::element_attr(root,"xmlns:a")[..] == draw;
    let shape = slide_text_shape(ppt,draw,id,shapes.len,text,x,top,placeholder,false,inherited);
    if !ooxml::annotation_append(book,part,"spTree",3,shape[..]) { return INVALID; }
    format(path,"/slide[",page,"]/shape[",shapes.len+1,"]");
    return "";
}

fn slide_text_shape(ppt: const u8[:], draw: const u8[:], id: i64, index: i64, text: const u8[:],
                    x: i64, y: i64, placeholder: bool, title: bool, inherited: bool = false) -> u8[>..] {
    let label = if title { str("Title 1") } else if placeholder { str("Content Placeholder ",id) } else { str("Shape") };
    let ph = if title { str("<p:nvPr><p:ph type=\"title\"/></p:nvPr>") }
             else if placeholder { str("<p:nvPr><p:ph type=\"body\" idx=\"",index,"\"/></p:nvPr>") } else { str("<p:nvPr/>") };
    let width = if placeholder { 10363200 } else { 2743200 };
    let height = if title { 1143000 } else { 914400 };
    let size = if title { 3200 } else { 2000 };
    let decl = if inherited { str("") } else { str(" xmlns:p=\"",ppt,"\" xmlns:a=\"",draw,"\"") };
    return str("<p:sp",decl[..],"><p:nvSpPr><p:cNvPr id=\"",id,
        "\" name=\"",label[..],"\"/><p:cNvSpPr/>",ph[..],"</p:nvSpPr><p:spPr><a:xfrm><a:off x=\"",x,"\" y=\"",y,
        "\"/><a:ext cx=\"",width,"\" cy=\"",height,"\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/>",
        "</a:prstGeom><a:noFill/><a:ln><a:noFill/></a:ln></p:spPr><p:txBody><a:bodyPr/><a:lstStyle/>",
        "<a:p><a:r><a:rPr lang=\"en-US\" sz=\"",size,"\"/><a:t",space_attr(text),">",markup::escaped(text)[..],
        "</a:t></a:r><a:endParaRPr lang=\"en-US\"/></a:p></p:txBody></p:sp>");
}

fn space_attr(text: const u8[:]) -> const u8[:] {
    return if trim(text).len == text.len { "" } else { " xml:space=\"preserve\"" };
}

// The original canvas and KOffice v1 replay writer use a text box for a title.
fn slide_text_box(id: i64, title: bool, text: const u8[:]) -> u8[>..] {
    let y = if title { 90 } else { 260 };
    return str("<p:sp xmlns:p=\"", markup::PPT_NS, "\" xmlns:a=\"", markup::DRAW_NS,
        "\"><p:nvSpPr><p:cNvPr id=\"", id, "\" name=\"Text ", id,
        "\"/><p:cNvSpPr txBox=\"1\"/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x=\"", 80 * 9525,
        "\" y=\"", y * 9525, "\"/><a:ext cx=\"", 640 * 9525, "\" cy=\"", 60 * 9525,
        "\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr>",
        "<p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>", markup::escaped(text)[..],
        "</a:t></a:r></a:p></p:txBody></p:sp>");
}
