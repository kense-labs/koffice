// DrawingML paragraph and run edits share scope resolution with get and
// replace. Build the whole replacement fragment before publishing any bytes.
namespace slide_format;
import std;
import encoding.xml;
import koffice_docx;
import koffice_opc;
import koffice_xml;
import .slide_shapes;
import .slide_properties;

const TYPE: const u8[:] = "use.office.mutation_type_unsupported";
const MISSING: const u8[:] = "use.office.node_not_found";
const INVALID: const u8[:] = "use.office.presentation_run_property_invalid";

fn format_target(book: opc::Book&, target: const u8[:], patch: const docx_format::RunPatch&,
                 align: const u8[:], centipoints: i64, set_text: bool, text: const u8[:]) -> const u8[:] {
    if opc::detect_kind(book) != opc::KIND_PRESENTATION { return TYPE; }
    if patch.strike >= 0 { return "use.office.presentation_strikethrough_unsupported"; }
    if patch.double_strike >= 0 { return "use.office.presentation_double_strikethrough_unsupported"; }
    if centipoints != 0 && (centipoints < 100 || centipoints > 40000) { return "use.office.font_size_invalid"; }
    if set_text && !docx_search::valid_text(text) { return "use.office.text_invalid"; }
    let character = docx_format::has_style(patch) || centipoints > 0;
    if !character && align.len == 0 && !set_text { return "use.cli.invalid_usage"; }
    if !starts_with(target,"/slide[") || find(target,"/paragraph[") < 0 { return TYPE; }
    var node: u8[>..] = [];
    if !ooxml::get_node_json(book,target,0,node) { return MISSING; }
    let page = ooxml::slide_table_ordinal(target[..find(target[1..],"/")+1],"/slide[");
    var slides = ooxml::SheetList { .. };
    if !ooxml::list_slides(book,slides) || page < 1 || page > slides.items.len { return MISSING; }
    let part = ooxml::sheet_part(slides,page-1);
    let doc = opc::read(book,part);
    var scope = xml_dom::Span { .. };
    let err = ooxml_edit::slide_text_scope(doc,target,scope);
    if err.len > 0 { return err; }
    let src = doc[scope.start..scope.end];
    let paragraph = ooxml::view_tag(src) == "p";
    if (paragraph && character) || (!paragraph && align.len > 0) { return TYPE; }
    var current: u8[>..] = [];
    if set_text {
        let issue = slide_shapes::text_fragment(src,text,current);
        if issue.len > 0 { return issue; }
    } else { current.append(src); }
    var edited: u8[>..] = [];
    if character || align.len > 0 {
        if !style_fragment(current[..],patch,align,centipoints,edited) { return INVALID; }
    } else { edited.append(current[..]); }
    var updated: u8[>..] = [];
    xml_dom::replace_span(doc,scope,edited[..],updated);
    if !xml_dom::validate(updated[..]) || !opc::set_part(book,part,updated[..]) { return slide_shapes::INVALID; }
    return "";
}

fn style_fragment(src: const u8[:], patch: const docx_format::RunPatch&, align: const u8[:],
                  centipoints: i64, out: u8[>..]&) -> bool {
    let property = if align.len > 0 { "pPr" } else { "rPr" };
    let prefix = xml_dom::tag_prefix(src);
    var spans: xml_dom::Span[>..] = [];
    if !xml_dom::find_spans_at_depth(src,property,2,spans) || spans.len > 1 { return false; }
    var props: u8[>..] = [];
    if spans.len == 0 { format(props,"<",prefix,property,"/>"); }
    else { props.append(src[spans[0].start..spans[0].end]); }
    if align.len > 0 {
        let value = if align == "left" { "l" } else if align == "center" { "ctr" }
                    else if align == "right" { "r" } else if align == "justify" { "just" } else { "" };
        if value.len == 0 || !set_attribute(props,"algn",value) { return false; }
    } else if !style_run(props,patch,centipoints) { return false; }
    if spans.len > 0 { xml_dom::replace_span(src,spans[0],props[..],out); }
    else {
        var parser = xml::parser_new(src);
        let root = xml::next_token(parser);
        if root.kind == xml::TOK_SELF_CLOSE {
            format(out,src[..parser.pos-2],">",props[..],"</",src[root.name_start..root.name_start+root.name_len],">");
        } else { format(out,src[..parser.pos],props[..],src[parser.pos..]); }
    }
    return true;
}

fn style_run(props: u8[>..]&, patch: const docx_format::RunPatch&, size: i64) -> bool {
    if patch.bold >= 0 && !set_attribute(props,"b",str(patch.bold)[..]) { return false; }
    if patch.italic >= 0 && !set_attribute(props,"i",str(patch.italic)[..]) { return false; }
    if patch.underline >= 0 {
        let value = if patch.underline == 2 { "dbl" } else if patch.underline == 1 { "sng" } else { "none" };
        if !set_attribute(props,"u",value) { return false; }
    }
    if patch.script.len > 0 {
        let value = if patch.script[..] == "superscript" { "30000" } else if patch.script[..] == "subscript" { "-25000" } else { "0" };
        if !set_attribute(props,"baseline",value) { return false; }
    }
    if patch.text_case >= 0 {
        let value = if patch.text_case == 2 { "all" } else if patch.text_case == 1 { "small" } else { "none" };
        if !set_attribute(props,"cap",value) { return false; }
    }
    if patch.language.len > 0 && !set_attribute(props,"lang",patch.language[..]) { return false; }
    if size > 0 && !set_attribute(props,"sz",str(size)[..]) { return false; }
    if patch.family.len > 0 {
        for slot in split("latin ea cs",' ') {
            if !set_child(props,slot,patch.family[..]) { return false; }
        }
    }
    if patch.color.len > 0 && !set_child(props,"solidFill",patch.color[..]) { return false; }
    if patch.highlight.len > 0 {
        let rgb = ooxml::drawing_highlight(patch.highlight[..],true);
        if rgb.len == 0 && patch.highlight[..] != "none" { return false; }
        if !set_child(props,"highlight",rgb[..]) { return false; }
    }
    return true;
}
