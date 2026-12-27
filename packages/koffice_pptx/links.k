// Edit only the click action of one existing slide shape.
namespace slide_links;
import std;
import encoding.xml;
import koffice_docx;
import koffice_opc;
import koffice_xml;

const MISSING: const u8[:] = "use.office.node_not_found";
const INVALID: const u8[:] = "use.office.hyperlink_owner_unsupported";
const LOCATION: const u8[:] = "use.office.hyperlink_location_invalid";

fn write(book: opc::Book&, target: const u8[:], link: const ooxml::Hyperlink&, remove: bool,
         path: u8[>..]&) -> const u8[:] {
    let page,number = ooxml::slide_shape_indices(target);
    if page == 0 { return INVALID; }
    if !remove {
        let error = ooxml::validate_hyperlink(link);
        if error.len > 0 { return error; }
        if link.has_display { return "use.office.hyperlink_display_unsupported"; }
    }
    var slides = ooxml::SheetList { .. };
    if !ooxml::list_slides(book,slides) || page > slides.items.len { return MISSING; }
    let owner = ooxml::sheet_part(slides,page-1);
    var destination: u8[>..] = [];
    if !remove && !link.external {
        let raw = link.target[..];
        let segment = if starts_with(raw,"/") { raw[1..] } else { raw };
        let index = ooxml::parse_one_based_index(segment,"slide[");
        if index < 1 || index > slides.items.len || segment != str("slide[",index,"]")[..] { return LOCATION; }
        let part = ooxml::sheet_part(slides,index-1);
        let parent = owner[..rfind(owner,"/")+1];
        if starts_with(part,parent) { destination.append(part[parent.len..]); }
        else { format(destination,"/",part); }
    } else { destination.append(link.target[..]); }

    var source: u8[>..] = [];
    var rid_ns: u8[>..] = [];
    var drawing: u8[>..] = [];
    let original = opc::read(book,owner);
    if remove { source.append(original); }
    else {
        var declared: u8[>..] = [];
        let ns = ooxml::hyperlink_rel_ns(book);
        let added = ooxml::hyperlink_namespace(original,"r",ns,rid_ns,declared);
        if added.len > 0 { return added; }
        let uri = if ns == opc::R { markup::DRAW_NS } else { "http://purl.oclc.org/ooxml/drawingml/main" };
        let error = ooxml::hyperlink_namespace(declared[..],"a",uri,drawing,source);
        if error.len > 0 { return error; }
    }
    var shapes: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(source[..],"sp",4,shapes) || number > shapes.len { return MISSING; }
    let shape = shapes[number-1];
    var item = ooxml::SlideClick { .. };
    if !ooxml::click_spans(source[shape.start..shape.end],item) { return INVALID; }
    let props = shape.start+item.props.start;
    let old = item.click;
    if old.end > 0 {
        if !ooxml::click_relationship(source[..],shape.start,item) { return INVALID; }
        let data = source[props+old.start..props+old.end];
        if !editable_click(data,old.inner_end == old.inner_start) { return INVALID; }
    } else if remove || ends_with(target,"/hyperlink") { return MISSING; }

    var replacement: u8[>..] = [];
    var rid: u8[>..] = [];
    if !remove {
        let kind = if link.external { "hyperlink" } else { "slide" };
        let err = ooxml::ensure_hyperlink_rel(book,owner,item.rid[..],kind,destination[..],link.external,rid);
        if err.len > 0 { return err; }
        format(replacement,"<",drawing[..],":hlinkClick ",rid_ns[..],":id=\"",rid[..],"\"");
        if !link.external { format(replacement," action=\"",ooxml::SLIDE_JUMP,"\""); }
        if link.has_tooltip {
            replacement.append(" tooltip=\"");
            xml::escape_attr(link.tooltip[..],replacement);
            replacement.push('"');
        }
        replacement.append("/>");
    }
    var updated: u8[>..] = [];
    if old.end > 0 {
        format(updated,source[..props+old.start],replacement[..],source[props+old.end..]);
    } else if item.props.inner_start == item.props.end {
        let end = shape.start+item.props.end;
        var parser = xml::parser_new(source[props..end]);
        let element = xml::next_token(parser);
        let name = source[props+element.name_start..props+element.name_start+element.name_len];
        format(updated,source[..end-2],">",replacement[..],"</",name,">",source[end..]);
    } else {
        let offset = shape.start+item.props.inner_start;
        format(updated,source[..offset],replacement[..],source[offset..]);
    }
    if !xml_dom::validate(updated[..]) || !opc::set_part(book,owner,updated[..]) { return INVALID; }
    if item.rid.len > 0 && item.rid[..] != rid[..] {
        let err = ooxml::remove_hyperlink_rel(book,owner,item.rid[..]);
        if err.len > 0 { return err; }
    }
    format(path,"/slide[",page,"]/shape[",number,"]/hyperlink");
    return "";
}

fn editable_click(data: const u8[:], empty: bool) -> bool {
    if !empty { return false; }
    let attrs = ooxml::validation_attrs(data);
    var key: u8[>..] = [];
    var value: u8[>..] = [];
    var pos = 0;
    while xml::next_attr(attrs,pos,key,value) {
        if ends_with(key[..],":id") || key[..] == "tooltip" || starts_with(key[..],"xmlns:") { continue; }
        if key[..] != "action" || value[..] != ooxml::SLIDE_JUMP { return false; }
    }
    return true;
}
