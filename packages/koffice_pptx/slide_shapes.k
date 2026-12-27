// Keep target resolution and text edits local to the addressed shape.
namespace slide_shapes;
import std;
import encoding.xml;
import koffice_docx;
import koffice_opc;
import koffice_xml;
import .slide_save;

const INVALID: const u8[:] = "use.office.presentation_slide_invalid";
const MISSING: const u8[:] = "use.office.node_not_found";
const UNSUPPORTED: const u8[:] = "use.office.mutation_type_unsupported";

fn add(book: opc::Book&, parent: const u8[:], text: const u8[:], x: i64, y: i64, custom_y: bool,
       path: u8[>..]&, node: u8[>..]&) -> const u8[:] {
    if opc::detect_kind(book) != opc::KIND_PRESENTATION { return UNSUPPORTED; }
    if !starts_with(parent,"/") { return "use.office.path_invalid"; }
    let page = ooxml::slide_table_ordinal(parent,"/slide[");
    if page == 0 {
        var existing: u8[>..] = [];
        if ooxml::get_node_json(book,parent,0,existing) { return "use.office.mutation_path_unsupported"; }
        return MISSING;
    }
    let error = ooxml_rich::insert_slide_shape(book,page,text,x,y,custom_y,true,path);
    if error.len > 0 { return error; }
    if !ooxml::get_node_json(book,path[..],2,node) { return INVALID; }
    return "";
}

fn set_text(book: opc::Book&, path: const u8[:], value: const u8[:], node: u8[>..]&) -> const u8[:] {
    if !starts_with(path,"/") { return "use.office.path_invalid"; }
    if !docx_search::valid_text(value) { return "use.office.text_invalid"; }
    if ends_with(path,"/") || find(path,"//") >= 0 { return MISSING; }
    let para = find(path,"/paragraph[");
    let page,number = ooxml::slide_shape_indices(if para > 0 { path[..para] } else { path });
    if page < 1 || number < 1 { return MISSING; }
    var slides = ooxml::SheetList { .. };
    if !ooxml::list_slides(book,slides) || page > slides.items.len { return MISSING; }
    let part = ooxml::sheet_part(slides,page-1);
    let src = opc::read(book,part);
    var scope = xml_dom::Span { .. };
    let failure = ooxml_edit::slide_text_scope(src,path,scope);
    if failure.len > 0 { return failure; }
    let target = src[scope.start..scope.end];
    var edited: u8[>..] = [];
    let issue = text_fragment(target,value,edited);
    if issue.len > 0 { return issue; }
    var updated: u8[>..] = [];
    xml_dom::replace_span(src,scope,edited[..],updated);
    if !xml_dom::validate(updated[..]) || !opc::set_part(book,part,updated[..]) { return INVALID; }
    if !ooxml::get_node_json(book,path,0,node) { return MISSING; }
    return "";
}

fn text_fragment(target: const u8[:], value: const u8[:], edited: u8[>..]&) -> const u8[:] {
    let tag = ooxml::view_tag(target);
    let depth = if tag == "sp" { 5 } else if tag == "p" { 3 } else { 2 };
    var texts: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(target,"t",depth,texts) { return INVALID; }
    if texts.len == 0 {
        if tag == "sp" { return UNSUPPORTED; }
        if !insert_text(target,tag,value,edited) { return INVALID; }
    } else {
        // Keep styles and other XML in each run. Only the first run receives
        // replacement text, and subsequent text elements remain empty.
        var copied = 0;
        for span,i in texts {
            let t = target[span.start..span.end];
            if i == 0 && ooxml_rich::space_attr(value).len > 0 {
                var parser = xml::parser_new(t);
                let token = xml::next_token(parser);
                let at = span.start+token.data_start;
                let f = docx_search::Fragment { attrs:at,attrs_end:at+token.data_len,.. };
                if !docx_search::preserve_spaces(target,f,edited,copied) { return INVALID; }
            }
            if span.inner_end == span.end {
                format(edited,target[copied..span.end-2],">");
                if i == 0 { xml::escape_text(value,edited); }
                format(edited,"</",xml_dom::tag_prefix(t),"t>");
                copied = span.end;
            } else {
                edited.append(target[copied..span.inner_start]);
                if i == 0 { xml::escape_text(value,edited); }
                copied = span.inner_end;
            }
        }
        edited.append(target[copied..]);
    }
    return "";
}

fn insert_text(target: const u8[:], tag: const u8[:], value: const u8[:], out: u8[>..]&) -> bool {
    let a = xml_dom::tag_prefix(target);
    let t = str("<",a,"t",ooxml_rich::space_attr(value),">",markup::escaped(value)[..],"</",a,"t>");
    if tag == "r" || tag == "fld" { return slide_save::insert_child(target,tag,1,t[..],out); }
    if tag != "p" { return false; }
    let run = str("<",a,"r><",a,"rPr lang=\"en-US\"/>",t[..],"</",a,"r>");
    var ends: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(target,"endParaRPr",2,ends) { return false; }
    if ends.len == 0 { return slide_save::insert_child(target,"p",1,run[..],out); }
    format(out,target[..ends[0].start],run[..],target[ends[0].start..]);
    return true;
}
