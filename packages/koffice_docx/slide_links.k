// Presentation click actions live on the non-visual properties of the shape.
// An internal action refers to a slide part, whose ordinal can change.
namespace ooxml;
import std;
import encoding.xml;
import koffice_opc;
import koffice_xml;
import .hyperlinks;

const SLIDE_JUMP: const u8[:] = "ppaction://hlinksldjump";

root struct SlideClick {
    props: xml_dom::Span = xml_dom::Span { .. },
    click: xml_dom::Span = xml_dom::Span { .. },
    rid: u8[>..] = [],
    target: u8[>..] = [],
    tooltip: u8[>..] = [],
    action: u8[>..] = [],
    external: bool = false,
}

fn slide_shape_indices(path: const u8[:]) -> i64, i64 {
    let split_at = find(path,"/shape[");
    if split_at < 0 { return 0,0; }
    let owner = if ends_with(path,"/hyperlink") { path[..path.len-10] } else { path };
    let slide = parse_one_based_index(owner[..split_at],"/slide[");
    let shape = parse_one_based_index(owner[split_at..],"/shape[");
    if slide < 1 || shape < 1 || owner != str("/slide[",slide,"]/shape[",shape,"]")[..] { return 0,0; }
    return slide,shape;
}

fn click_spans(shape: const u8[:], item: SlideClick&) -> bool {
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(shape,"cNvPr",3,spans) || spans.len != 1 { return false; }
    item.props = spans[0];
    let props = shape[item.props.start..item.props.end];
    if !xml_dom::find_spans_at_depth(props,"hlinkClick",2,spans) || spans.len > 1 { return false; }
    if spans.len == 0 { return true; }
    item.click = spans[0];
    let attrs = validation_attrs(props[item.click.start..item.click.end]);
    item.tooltip.append(xml_dom::get_attr(attrs,"tooltip")[..]);
    item.action.append(xml_dom::get_attr(attrs,"action")[..]);
    return true;
}

fn click_relationship(src: const u8[:], shape_start: i64, item: SlideClick&) -> bool {
    let start = shape_start+item.props.start+item.click.start;
    var parser = xml::parser_new(src);
    var nest = xml_dom::Nest { .. };
    loop {
        let token = xml::next_token(parser);
        if token.kind == xml::TOK_EOF || token.kind == xml::TOK_ERR { return false; }
        if token.name_start == start+1 {
            let attrs = src[token.data_start..token.data_start+token.data_len];
            item.rid.append(sheet_relationship_id(src,nest.names[..],attrs)[..]);
            return item.rid.len > 0;
        }
        if !xml_dom::step_nest(nest,src,token) { return false; }
    }
}

fn load_slide_link(book: const opc::Book&, slides: const SheetList&, page: i64, shape: xml_dom::Span,
                   item: SlideClick&) -> bool {
    let part = sheet_part(slides,page);
    let src = opc::read(book,part);
    if !click_spans(src[shape.start..shape.end],item) { return false; }
    if item.click.end == 0 { return true; }
    var rel = HyperlinkRel { .. };
    if !click_relationship(src,shape.start,item) || !read_hyperlink_rel(book,part,item.rid[..],rel) { return false; }
    if rel.kind[..] == "hyperlink" && rel.external {
        item.external = true;
        item.target.append(rel.target[..]);
        return true;
    }
    if rel.kind[..] != "slide" || rel.external { return false; }
    let dest = table_rel_target(part,rel.target[..]);
    for i in slides.items.len {
        if sheet_part(slides,i) == dest[..] {
            format(item.target,"/slide[",i+1,"]");
            return true;
        }
    }
    return false;
}

fn slide_link_node(path: const u8[:], item: const SlideClick&, out: u8[>..]&) {
    var fields: u8[>..] = [];
    format_property(fields,"relationshipId",item.rid[..]);
    format_property(fields,"target",item.target[..]);
    format_property(fields,"targetKind",if item.external { "external" } else { "internal" });
    format_property(fields,"action",item.action[..]);
    format_property(fields,"tooltip",item.tooltip[..]);
    fields.push('}');
    append_node_json(out,str(path,"/hyperlink"),"hyperlink","hyperlink","",0,"",fields[..]);
}

fn slide_link_selector(selector: const u8[:]) -> i64 {
    var start = 0;
    var split_at = selector_separator(selector,0,'>');
    if split_at < 0 { return -1; }
    if split_at < selector.len && sheet_equal(trim(selector[..split_at]),"slide") {
        start = split_at+1;
        split_at = selector_separator(selector,start,'>');
        if split_at <= start || split_at == selector.len { return -1; }
    }
    if split_at < selector.len {
        if !sheet_equal(trim(selector[start..split_at]),"shape") { return -1; }
        start = split_at+1;
    }
    while start < selector.len && (selector[start] == ' ' || selector[start] == '\t') { start++; }
    let end = start+9;
    if end > selector.len || !sheet_equal(selector[start..end],"hyperlink") { return -1; }
    if end != selector.len && selector[end] != '[' && selector[end] != ':' { return -1; }
    return end;
}

fn query_slide_links(book: const opc::Book&, slides: const SheetList&, filters: const u8[:],
                     limit: i64, out: u8[>..]&, total: i64&) -> bool {
    for i in slides.items.len {
        let src = opc::read(book,sheet_part(slides,i));
        var shapes: xml_dom::Span[>..] = [];
        if !xml_dom::find_spans_at_depth(src,"sp",4,shapes) { return false; }
        for shape,j in shapes {
            var item = SlideClick { .. };
            if !load_slide_link(book,slides,i,shape,item) { return false; }
            if item.click.end == 0 { continue; }
            let owner = str("/slide[",i+1,"]/shape[",j+1,"]");
            var link = Hyperlink { external:item.external, .. };
            link.target.append(item.target[..]);
            link.tooltip.append(item.tooltip[..]);
            let kind = if item.external { "external" } else { "internal" };
            if !hyperlink_matches(str(owner[..],"/hyperlink"),"","",link,kind,item.rid[..],filters,0,item.action[..]) {
                continue;
            }
            total++;
            if total > limit { continue; }
            if out.len > 0 { out.push(','); }
            slide_link_node(owner[..],item,out);
        }
    }
    return true;
}
